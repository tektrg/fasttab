import Foundation

/// Reads and drives Ardia's tabs through its bundled `ardia` command.
///
/// Why not the usual paths (checked on Ardia 0.2.51):
/// - AppleScript: windows come back as blank items, so tabs can't be read.
/// - Companion extension: only sees tabs loaded since launch (ardia-browser/ardia#3764), so its
///   list looks complete but isn't. It must never be trusted as Ardia's full list.
///
/// Needs Ardia's own control switch (Settings › Plugins › Command Line). When that is off every
/// call returns nil and `ChromiumBackend` falls back to AppleScript.
struct ArdiaControl: Sendable {
    static let bundleIdentifier = "com.ardia.browser"

    /// Runs `ardia <arguments>`; nil when it is missing, fails or times out.
    let run: @Sendable ([String]) -> String?

    init(run: @escaping @Sendable ([String]) -> String? = { Self.runCommand($0) }) {
        self.run = run
    }

    private static func runCommand(_ arguments: [String]) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            "Library/Application Support/Ardia/ProgramsV3/cli/current/bin/ardia",
            ".local/bin/ardia",
        ].map { home.appendingPathComponent($0).path }
        guard let path = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        return runProcess(launchPath: path, arguments: arguments)
    }

    func layout() -> ArdiaTabLayout? {
        run(["tabs", "--json"]).flatMap { ArdiaTabLayout(json: Data($0.utf8)) }
    }

    /// Shows the tab, in a window already on its profile when there is one, and brings that window
    /// forward inside Ardia. The caller activates the app.
    func activate(_ result: BrowserSearchResult) -> Bool {
        guard let layout = layout(), var tab = layout.tabToActivate(for: result) else { return false }
        if tab.window != 1, !focus(tab.windowID) {
            // That window can't be raised: the front window's copy is at least visible.
            tab = layout.copies.first {
                $0.window == 1 && $0.url == tab.url && $0.profileName == tab.profileName
            } ?? tab
        }
        return run(["tabs", "activate", tab.id]) != nil
    }

    /// Opens the row's address in a window already showing its profile. False when there is none, so
    /// the caller launches Ardia with the profile folder, which switches a window's profile.
    ///
    /// `folderProfileName` names the row's Chromium folder. Profiles can share one folder (Ardia's
    /// "shares data with"), and then only the first has it: a tab row of another one has none, and a
    /// bookmark or history row of the folder belongs to all of them.
    func open(_ result: BrowserSearchResult, folderProfileName: String?) -> Bool {
        // Ardia 0.2.51 rejects a "--" separator, so an address that reads as an option is left out.
        guard !result.url.hasPrefix("-"), let layout = layout(),
              let profile = layout.profile(named: result.profileName) ?? layout.profile(named: folderProfileName)
        else { return false }

        var windowID = layout.window(showing: [profile.id])
        if windowID == nil, result.type != .tab {
            windowID = layout.window(showing: profilesSharingData(with: profile.id))
        }
        // No folder to launch with: switch the front window here, or the page lands on any profile.
        if windowID == nil, folderProfileName == nil { windowID = layout.windows.first?.id }
        guard let windowID else { return false }
        let shown = layout.windows.first { $0.id == windowID }?.shownProfileID
        let target = folderProfileName == nil ? profile.id : shown ?? profile.id

        if run(["tabs", "open", "--window", windowID, "--profile", target, "--activate", result.url]) == nil {
            // Refused, or opened but answered too late: opening it again would leave two.
            let before = Set(layout.copies.map(\.id))
            guard let now = self.layout(), now.copies.contains(where: { !before.contains($0.id) && $0.url == result.url })
            else { return false }
        }
        _ = focus(windowID)
        return true
    }

    private func profilesSharingData(with id: String) -> [String] {
        struct Profile: Decodable { let id: String; let sharesDataWith: [String]? }
        guard let json = run(["call", "profiles.list", "--json"]),
              let all = try? JSONDecoder().decode([Profile].self, from: Data(json.utf8)) else { return [] }
        return all.first { $0.id == id }?.sharesDataWith ?? []
    }

    private func focus(_ windowID: String) -> Bool {
        run(["call", "windows.focus", "-p", "window=\(windowID)"]) != nil
    }

    /// Nil when Ardia could not be asked at all.
    func close(_ result: BrowserSearchResult, allowPositionalFallback: Bool) -> TabCloseResult? {
        guard let layout = layout() else { return nil }
        switch layout.tabToClose(for: result, allowPositionalFallback: allowPositionalFallback) {
        case .notFound:
            return .notFound
        case .ambiguous:
            return .refused("Ambiguous tab URL: multiple tabs open with identical URL")
        case .tab(let id):
            guard run(["tabs", "close", id]) != nil else { return .refused("Ardia did not close the tab") }
            // Ardia keeps a pinned tab in its list and only unloads it.
            let isPinned = layout.copies.contains { $0.id == id && $0.isPinned }
            return isPinned ? .refused("Pinned in Ardia: put to sleep, not closed") : .closed
        }
    }

    /// The AppleScript fallback finds nothing on an Ardia it can't read, which is not proof that
    /// the tab is gone.
    static func trusted(appleScriptClose result: TabCloseResult) -> TabCloseResult {
        result == .notFound ? .refused("Ardia could not be reached") : result
    }
}

/// `ardia tabs --json`, flattened. Pure, so the mirroring rules are unit-tested.
///
/// Ardia mirrors a profile's tabs into every window, each copy with its own id. `tabs` lists each
/// real tab once; `copies` keeps them all, for picking which copy to act on.
struct ArdiaTabLayout: Equatable, Sendable {
    struct Tab: Equatable, Sendable {
        let id: String
        let url: String
        let title: String
        let profileName: String
        /// 1 = the window Ardia last had focused.
        let window: Int
        let windowID: String
        /// Its window is on this tab's profile now, so showing it switches no profile.
        let isProfileShown: Bool
        let index: Int
        let isActive: Bool
        let isPinned: Bool
        /// The same in every window's copy of this tab. Pins go by position: each copy of one can be on
        /// a different page.
        let mirrorKey: String
        var windowTitle: String
    }

    enum CloseTarget: Equatable { case tab(String), notFound, ambiguous }

    struct OpenWindow: Equatable, Sendable { let id: String; let shownProfileID: String? }
    struct Profile: Equatable, Sendable { let id: String; let name: String }

    let tabs: [Tab]
    let copies: [Tab]
    /// Last focused window first.
    let windows: [OpenWindow]
    let profiles: [Profile]

    init?(json: Data) {
        guard let file = try? JSONDecoder().decode(File.self, from: json) else { return nil }
        let windows = file.windows.filter(\.focused) + file.windows.filter { !$0.focused }
        self.windows = windows.map { OpenWindow(id: $0.id, shownProfileID: $0.spaces.first(where: \.shown)?.profile) }
        var profiles: [Profile] = []
        for space in windows.flatMap(\.spaces) where !profiles.contains(where: { $0.id == space.profile }) {
            profiles.append(Profile(id: space.profile, name: space.profileName))
        }
        self.profiles = profiles

        var spaces: [(profile: String, shown: Bool, tabs: [Tab])] = []
        for (offset, window) in windows.enumerated() {
            var index = 0
            var windowSpaces: [(profile: String, shown: Bool, tabs: [Tab])] = []
            for space in window.spaces {
                var found: [Tab] = []
                let topApps = space.topApps.flatMap(\.leaves), pinned = space.pinned.flatMap(\.leaves)
                let pins = topApps.indices.map { "top \($0)" } + pinned.indices.map { "pin \($0)" }
                for (position, item) in (topApps + pinned + space.tabs.flatMap(\.leaves)).enumerated() {
                    index += 1
                    guard let id = item.id, let url = item.url, !url.isEmpty else { continue }
                    found.append(Tab(
                        id: id, url: url, title: item.title ?? "", profileName: space.profileName,
                        window: offset + 1, windowID: window.id, isProfileShown: space.shown, index: index,
                        isActive: space.shown && id == space.activeTab,
                        isPinned: position < pins.count,
                        mirrorKey: position < pins.count ? pins[position] : url, windowTitle: ""))
                }
                windowSpaces.append((space.profile, space.shown, found))
            }
            let title = windowSpaces.flatMap(\.tabs).first(where: \.isActive)?.title ?? ""
            for var space in windowSpaces {
                for i in space.tabs.indices { space.tabs[i].windowTitle = title }
                spaces.append(space)
            }
        }
        copies = spaces.flatMap(\.tabs)

        // Per profile: every tab of the window showing it, then only what other windows have extra.
        var merged: [Tab] = []
        var counts: [String: [String: Int]] = [:]
        for space in spaces.filter(\.shown) + spaces.filter({ !$0.shown }) {
            var seenHere: [String: Int] = [:]
            for tab in space.tabs {
                seenHere[tab.mirrorKey, default: 0] += 1
                // A second window showing the same profile still has its own active tab, but that
                // tab is already listed once.
                if seenHere[tab.mirrorKey]! > counts[space.profile]?[tab.mirrorKey] ?? 0 { merged.append(tab) }
            }
            counts[space.profile, default: [:]].merge(seenHere, uniquingKeysWith: max)
        }
        tabs = merged.sorted { ($0.window, $0.index) < ($1.window, $1.index) }
    }

    /// A copy in a window already on the tab's profile, so no window has to switch; else the front
    /// window's copy.
    func tabToActivate(for result: BrowserSearchResult) -> Tab? {
        var matches = matches(for: result)
        let exact = exactMatch(for: result, in: matches)
        if let exact { matches = matches.filter { $0.profileName == exact.profileName } }
        let shown = matches.filter(\.isProfileShown)
        let candidates = shown.isEmpty ? matches : shown
        guard let window = candidates.map(\.window).min() else { return nil }
        if let exact, exact.window == window { return exact }
        return candidates.first { $0.window == window }
    }

    func profile(named name: String?) -> Profile? {
        guard let wanted = ProfileNames.key(name) else { return nil }
        return profiles.first { ProfileNames.key($0.name) == wanted }
    }

    func window(showing profileIDs: [String]) -> String? {
        windows.first { $0.shownProfileID.map(profileIDs.contains) ?? false }?.id
    }

    /// Closing one copy closes its mirrors too, so mirrors are not an ambiguity; two tabs with
    /// the same address inside one window are.
    func tabToClose(for result: BrowserSearchResult, allowPositionalFallback: Bool) -> CloseTarget {
        let matches = matches(for: result)
        guard let first = matches.first else { return .notFound }
        if let exact = exactMatch(for: result, in: matches) { return .tab(exact.id) }
        let profiles = Set(matches.map(\.profileName)).count
        let mostInOneWindow = Dictionary(grouping: matches, by: \.window).values.map(\.count).max() ?? 0
        if !allowPositionalFallback, profiles > 1 || mostInOneWindow > 1 { return .ambiguous }
        return .tab(first.id)
    }

    /// Same address, and same profile when the row names one Ardia has.
    private func matches(for result: BrowserSearchResult) -> [Tab] {
        let sameURL = copies.filter { $0.url == result.url }
        guard let wanted = ProfileNames.key(result.profileName),
              copies.contains(where: { ProfileNames.key($0.profileName) == wanted }) else { return sameURL }
        return sameURL.filter { ProfileNames.key($0.profileName) == wanted }
    }

    private func exactMatch(for result: BrowserSearchResult, in matches: [Tab]) -> Tab? {
        matches.first { $0.window == result.windowIndex && $0.index == result.tabIndex }
    }

    // MARK: - JSON

    private struct File: Decodable { let windows: [Window] }
    private struct Window: Decodable { let id: String; let focused: Bool; let spaces: [Space] }
    private struct Space: Decodable {
        let profile: String
        let profileName: String
        let shown: Bool
        let activeTab: String?
        let topApps: [Item]
        let pinned: [Item]
        let tabs: [Item]
    }
    /// A tab, or a group whose `items` nest tabs and groups.
    private struct Item: Decodable {
        let type: String
        let id: String?
        let url: String?
        let title: String?
        let items: [Item]?

        var leaves: [Item] { type == "tab" ? [self] : (items ?? []).flatMap(\.leaves) }
    }
}
