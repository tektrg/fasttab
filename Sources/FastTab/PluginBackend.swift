import Foundation
import IndieHooks
import OSLog

/// Fast Tab's plugin host (`~/.config/theindie/plugins`), following the portfolio `IndieHooks` standard.
enum FastTabPluginHost {
    static let shared = PluginHost(app: "fasttab")

    private static let cacheLock = NSLock()
    private static let cacheTTL: TimeInterval = 2.0
    nonisolated(unsafe) private static var hasLoaded = false
    nonisolated(unsafe) private static var isRefreshing = false
    nonisolated(unsafe) private static var cachedAt: Date = .distantPast
    nonisolated(unsafe) private static var cachedBackends: [PluginBackend] = []

    static func enabledTabSourceBackends(host: PluginHost = shared) -> [PluginBackend] {
        guard host === shared else {
            return loadTabSourceBackends(host: host)
        }
        let now = Date()
        cacheLock.lock()
        if !hasLoaded {
            cacheLock.unlock()
            let loaded = loadTabSourceBackends(host: host)
            cacheLock.lock()
            hasLoaded = true
            cachedAt = now
            cachedBackends = loaded
            cacheLock.unlock()
            return loaded
        }

        let current = cachedBackends
        let isStale = now.timeIntervalSince(cachedAt) >= cacheTTL
        let shouldRefresh = isStale && !isRefreshing
        if shouldRefresh {
            isRefreshing = true
        }
        cacheLock.unlock()

        if shouldRefresh {
            DispatchQueue.global(qos: .utility).async {
                let loaded = loadTabSourceBackends(host: host)
                let refreshedAt = Date()
                cacheLock.lock()
                cachedAt = refreshedAt
                cachedBackends = loaded
                isRefreshing = false
                cacheLock.unlock()
            }
        }
        return current
    }

    static func invalidateCache() {
        cacheLock.lock()
        hasLoaded = false
        isRefreshing = false
        cachedAt = .distantPast
        cachedBackends = []
        cacheLock.unlock()
    }

    private static func loadTabSourceBackends(host: PluginHost) -> [PluginBackend] {
        host.installedPlugins().compactMap { plugin in
            guard plugin.enabled,
                  let manifest = plugin.manifest,
                  let spec = PluginTabSource.fromContributes(manifest.contributes) else {
                return nil
            }
            return PluginBackend(
                pluginId: plugin.id,
                appName: manifest.name ?? plugin.id,
                bundleIdentifier: spec.bundleIdentifier,
                folder: plugin.folder,
                spec: spec
            )
        }
    }
}

/// JSON item emitted by a plugin's `listTabs` command.
struct PluginTabItem: Codable, Sendable, Equatable {
    let id: String
    let title: String
    let url: String
    let windowId: String?
    let isActive: Bool?
    let isPinned: Bool?
    let profile: String?
}

/// JSON payload sent on stdin to a plugin's `activateTab` / `closeTab` commands.
struct PluginTabActionPayload: Codable, Sendable, Equatable {
    let id: String
    let title: String
    let url: String
    let profile: String?
}

struct PluginCommandOutput: Sendable, Equatable {
    let exitCode: Int32
    let stdout: Data
    let stderr: Data
}

/// `BrowserBackend` adapter for user-authored `IndieHooks` plugins that contribute `contributes.tabSource`.
struct PluginBackend: BrowserBackend {
    let pluginId: String
    let appName: String
    let bundleIdentifier: String
    let folder: URL
    let spec: PluginTabSource

    private static let logger = Logger(subsystem: "app.theindie.FastTab", category: "PluginBackend")

    func fetchLiveTabs(
        fetchStart: Date,
        activeTimes: inout [String: Date],
        currentFlowSourceAppBundleIdentifier: String?
    ) -> [BrowserSearchResult] {
        switch fetchLiveTabsOutcome(
            fetchStart: fetchStart,
            activeTimes: &activeTimes,
            currentFlowSourceAppBundleIdentifier: currentFlowSourceAppBundleIdentifier
        ) {
        case .fetched(let tabs):
            return tabs
        case .unreadable:
            return []
        }
    }

    func fetchLiveTabsOutcome(
        fetchStart: Date,
        activeTimes: inout [String: Date],
        currentFlowSourceAppBundleIdentifier: String?
    ) -> LiveTabFetchOutcome {
        guard let output = runPluginCommand(
            argv: spec.listTabs,
            stdin: nil,
            timeout: TimeInterval(spec.timeoutSec)
        ) else {
            Self.logger.warning("plugin \(self.pluginId, privacy: .public) listTabs failed to run or timed out")
            return .unreadable
        }

        guard output.exitCode == 0 else {
            let err = String(data: output.stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            Self.logger.warning("plugin \(self.pluginId, privacy: .public) listTabs exit=\(output.exitCode) stderr=\(err, privacy: .public)")
            return .unreadable
        }

        guard let items = try? JSONDecoder().decode([PluginTabItem].self, from: output.stdout) else {
            Self.logger.warning("plugin \(self.pluginId, privacy: .public) listTabs returned invalid JSON")
            return .unreadable
        }

        let isCurrentFlow = currentFlowSourceAppBundleIdentifier == bundleIdentifier
        var results: [BrowserSearchResult] = []
        results.reserveCapacity(items.count)

        for (index, item) in items.enumerated() {
            let recencyKey = makeTabRecencyKey(
                browserName: appName,
                windowIndex: nil,
                tabIndex: index,
                url: item.url
            )
            let urlKey = makeTabURLRecencyKey(browserName: appName, url: item.url)
            let isActive = item.isActive == true
            let storedTime = activeTimes[recencyKey] ?? activeTimes[urlKey]
            let timestamp: Date
            if isActive {
                timestamp = fetchStart
                activeTimes[recencyKey] = fetchStart
                activeTimes[urlKey] = fetchStart
            } else {
                timestamp = storedTime ?? Date(timeIntervalSince1970: 0)
            }

            results.append(BrowserSearchResult(
                title: item.title,
                url: item.url,
                browserName: appName,
                type: .tab,
                timestamp: timestamp,
                windowName: item.windowId,
                bookmarkID: item.id,
                profileName: item.profile,
                isCurrentFlowActiveTab: isCurrentFlow && isActive,
                isPinned: item.isPinned ?? false
            ))
        }

        return .fetched(results)
    }

    func pollActiveTabKeys() -> [String] { [] }

    func fetchAllBookmarks() -> [BrowserSearchResult] { [] }
    func fetchBookmarkTree() -> [BookmarkFolder] { [] }
    func fetchRecentHistory(perBrowserLimit: Int) -> [BrowserSearchResult] { [] }
    func searchHistory(query: String, limit: Int) -> [BrowserSearchResult] { [] }
    func searchHistory(query: String, limit: Int, since: Date?, before: Date?) -> [BrowserSearchResult] { [] }
    func searchHistory(query: String, limit: Int, since: Date?, before: Date?, timeoutSeconds: TimeInterval) -> [BrowserSearchResult] { [] }
    func fetchFaviconData(pageURL: String) -> Data? { nil }

    func activateTab(_ result: BrowserSearchResult) {
        let payload = PluginTabActionPayload(
            id: result.bookmarkID ?? result.id,
            title: result.title,
            url: result.url,
            profile: result.profileName
        )
        guard let data = try? JSONEncoder().encode(payload) else { return }
        _ = runPluginCommand(argv: spec.activateTab, stdin: data, timeout: TimeInterval(spec.timeoutSec))
    }

    func closeTab(_ result: BrowserSearchResult) {
        _ = closeTabWithResult(result, allowPositionalFallback: false)
    }

    func closeTabWithResult(_ result: BrowserSearchResult, allowPositionalFallback: Bool) -> TabCloseResult {
        guard let closeArgv = spec.closeTab else {
            return .refused("Plugin does not support closing tabs")
        }
        let payload = PluginTabActionPayload(
            id: result.bookmarkID ?? result.id,
            title: result.title,
            url: result.url,
            profile: result.profileName
        )
        guard let data = try? JSONEncoder().encode(payload),
              let output = runPluginCommand(argv: closeArgv, stdin: data, timeout: TimeInterval(spec.timeoutSec)) else {
            return .notFound
        }
        return output.exitCode == 0 ? .closed : .notFound
    }

    func openURL(_ result: BrowserSearchResult) {
        activateTab(result)
    }

    func deleteBookmark(_ result: BrowserSearchResult) -> Bool { false }
    func deleteHistoryItem(_ result: BrowserSearchResult) {}

    /// Runs `argv` without a shell, resolving relative paths against `folder` and enforcing `timeout`.
    func runPluginCommand(argv: [String], stdin: Data? = nil, timeout: TimeInterval) -> PluginCommandOutput? {
        guard let first = argv.first, !first.isEmpty else { return nil }

        let process = Process()
        if first.hasPrefix("./") || first.hasPrefix("../") {
            let resolved = URL(fileURLWithPath: first, relativeTo: folder).standardizedFileURL
            process.executableURL = resolved
            process.arguments = Array(argv.dropFirst())
        } else if first.hasPrefix("/") {
            process.executableURL = URL(fileURLWithPath: first)
            process.arguments = Array(argv.dropFirst())
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = argv
        }

        process.currentDirectoryURL = folder

        var env = ProcessInfo.processInfo.environment
        let extraPaths = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path,
            "/opt/homebrew/bin"
        ]
        var pathParts = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        for p in extraPaths where !pathParts.contains(p) {
            pathParts.append(p)
        }
        env["PATH"] = pathParts.joined(separator: ":")
        env["THEINDIE_PLUGIN_ID"] = pluginId
        env["THEINDIE_PLUGIN_DIR"] = folder.path
        env["THEINDIE_APP"] = "fasttab"
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdinPipe = Pipe()
        if stdin != nil {
            process.standardInput = stdinPipe
        }

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            done.signal()
        }

        do {
            try process.run()
        } catch {
            Self.logger.warning("plugin \(self.pluginId, privacy: .public) launch error: \(error.localizedDescription, privacy: .public)")
            return nil
        }

        if let stdin {
            stdinPipe.fileHandleForWriting.write(stdin)
            try? stdinPipe.fileHandleForWriting.close()
        }

        let stdoutData = LockedData()
        let stderrData = LockedData()
        let ioGroup = DispatchGroup()

        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutData.set(stdoutPipe.fileHandleForReading.readDataToEndOfFile())
            ioGroup.leave()
        }
        ioGroup.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrData.set(stderrPipe.fileHandleForReading.readDataToEndOfFile())
            ioGroup.leave()
        }

        let waitResult = done.wait(timeout: .now() + max(0.1, timeout))
        if waitResult == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 0.5)
            return nil
        }

        _ = ioGroup.wait(timeout: .now() + 0.5)
        return PluginCommandOutput(
            exitCode: process.terminationStatus,
            stdout: stdoutData.get(),
            stderr: stderrData.get()
        )
    }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ newValue: Data) {
        lock.lock()
        data = newValue
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
