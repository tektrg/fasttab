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

    /// Shows the tab in its window. Ardia does not raise the window: the caller activates the app.
    func activate(_ result: BrowserSearchResult) -> Bool {
        guard let id = layout()?.tabToActivate(for: result) else { return false }
        return run(["tabs", "activate", id]) != nil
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
        let index: Int
        let isActive: Bool
        let isPinned: Bool
        /// The same in every window's copy of this tab. Pins go by position: each copy of one can be on
        /// a different page.
        let mirrorKey: String
        var windowTitle: String
    }

    enum CloseTarget: Equatable { case tab(String), notFound, ambiguous }

    let tabs: [Tab]
    let copies: [Tab]

    init?(json: Data) {
        guard let file = try? JSONDecoder().decode(File.self, from: json) else { return nil }
        let windows = file.windows.filter(\.focused) + file.windows.filter { !$0.focused }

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
                        window: offset + 1, index: index,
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

    /// Prefers the copy in the front window: activating Ardia raises that one, and Ardia has no
    /// way to raise another.
    func tabToActivate(for result: BrowserSearchResult) -> String? {
        let matches = matches(for: result)
        if let exact = exactMatch(for: result, in: matches), exact.window == 1 { return exact.id }
        return (matches.first { $0.window == 1 } ?? exactMatch(for: result, in: matches) ?? matches.first)?.id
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
    private struct Window: Decodable { let focused: Bool; let spaces: [Space] }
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
