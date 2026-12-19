import Foundation
import IndieHooks
import Testing
@testable import FastTab

struct PluginBackendTests {
    private func makeTempPluginDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PluginBackendTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeExecutable(_ url: URL, script: String) throws {
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    @Test func listTabsParsesJSONAndUpdatesActiveTimes() throws {
        let dir = try makeTempPluginDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let script = """
        #!/usr/bin/env bash
        cat <<'EOF'
        [
          {"id":"t1","title":"Docs","url":"https://example.com/docs","windowId":"w1","isActive":true,"isPinned":true,"profile":"Work"},
          {"id":"t2","title":"Inbox","url":"https://example.com/inbox","windowId":"w1","isActive":false,"isPinned":false}
        ]
        EOF
        """
        try writeExecutable(dir.appendingPathComponent("source.sh"), script: script)

        let spec = PluginTabSource(
            bundleIdentifier: "com.example.browser",
            listTabs: ["./source.sh"],
            activateTab: ["./source.sh"],
            closeTab: nil,
            timeoutSec: 3
        )
        let backend = PluginBackend(
            pluginId: "example",
            appName: "ExampleBrowser",
            bundleIdentifier: "com.example.browser",
            folder: dir,
            spec: spec
        )

        let fetchStart = Date(timeIntervalSince1970: 1_700_000_000)
        var activeTimes: [String: Date] = [:]
        let outcome = backend.fetchLiveTabsOutcome(
            fetchStart: fetchStart,
            activeTimes: &activeTimes,
            currentFlowSourceAppBundleIdentifier: "com.example.browser"
        )

        guard case .fetched(let tabs) = outcome else {
            Issue.record("Expected .fetched outcome")
            return
        }
        #expect(tabs.count == 2)
        #expect(tabs[0].title == "Docs")
        #expect(tabs[0].url == "https://example.com/docs")
        #expect(tabs[0].browserName == "ExampleBrowser")
        #expect(tabs[0].bookmarkID == "t1")
        #expect(tabs[0].windowName == "w1")
        #expect(tabs[0].profileName == "Work")
        #expect(tabs[0].isPinned)
        #expect(tabs[0].isCurrentFlowActiveTab)
        #expect(tabs[0].timestamp == fetchStart)
        #expect(!activeTimes.isEmpty)

        #expect(tabs[1].title == "Inbox")
        #expect(tabs[1].bookmarkID == "t2")
        #expect(!tabs[1].isPinned)
        #expect(!tabs[1].isCurrentFlowActiveTab)
    }

    @Test func activateTabPassesJSONPayloadOnStdin() throws {
        let dir = try makeTempPluginDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let captureFile = dir.appendingPathComponent("captured.json")
        let script = """
        #!/usr/bin/env bash
        cat > "\(captureFile.path)"
        """
        try writeExecutable(dir.appendingPathComponent("activate.sh"), script: script)

        let spec = PluginTabSource(
            bundleIdentifier: "com.example.browser",
            listTabs: ["./activate.sh"],
            activateTab: ["./activate.sh"],
            closeTab: nil,
            timeoutSec: 3
        )
        let backend = PluginBackend(
            pluginId: "example",
            appName: "ExampleBrowser",
            bundleIdentifier: "com.example.browser",
            folder: dir,
            spec: spec
        )

        let item = BrowserSearchResult(
            title: "Docs",
            url: "https://example.com/docs",
            browserName: "ExampleBrowser",
            type: .tab,
            timestamp: Date(),
            bookmarkID: "tab-42",
            profileName: "Work"
        )
        backend.activateTab(item)

        let payload = try JSONDecoder().decode(PluginTabActionPayload.self, from: Data(contentsOf: captureFile))
        #expect(payload == PluginTabActionPayload(
            id: "tab-42",
            title: "Docs",
            url: "https://example.com/docs",
            profile: "Work"
        ))
    }

    @Test func closeTabReturnsClosedOrRefusedWhenOmitted() throws {
        let dir = try makeTempPluginDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        try writeExecutable(dir.appendingPathComponent("close.sh"), script: "#!/usr/bin/env bash\nexit 0\n")

        let item = BrowserSearchResult(
            title: "Docs",
            url: "https://example.com/docs",
            browserName: "ExampleBrowser",
            type: .tab,
            timestamp: Date(),
            bookmarkID: "tab-42"
        )

        let withoutClose = PluginBackend(
            pluginId: "example",
            appName: "ExampleBrowser",
            bundleIdentifier: "com.example.browser",
            folder: dir,
            spec: PluginTabSource(
                bundleIdentifier: "com.example.browser",
                listTabs: ["./close.sh"],
                activateTab: ["./close.sh"],
                closeTab: nil
            )
        )
        if case .refused = withoutClose.closeTabWithResult(item, allowPositionalFallback: false) {
            // expected
        } else {
            Issue.record("Expected .refused when closeTab is omitted")
        }

        let withClose = PluginBackend(
            pluginId: "example",
            appName: "ExampleBrowser",
            bundleIdentifier: "com.example.browser",
            folder: dir,
            spec: PluginTabSource(
                bundleIdentifier: "com.example.browser",
                listTabs: ["./close.sh"],
                activateTab: ["./close.sh"],
                closeTab: ["./close.sh"]
            )
        )
        #expect(withClose.closeTabWithResult(item, allowPositionalFallback: false) == .closed)
    }

    @Test func fetchLiveTabsOutcomeReturnsUnreadableOnFailureOrInvalidJSON() throws {
        let dir = try makeTempPluginDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        try writeExecutable(dir.appendingPathComponent("fail.sh"), script: "#!/usr/bin/env bash\nexit 1\n")
        try writeExecutable(dir.appendingPathComponent("bad.sh"), script: "#!/usr/bin/env bash\necho 'not-json'\n")

        var activeTimes: [String: Date] = [:]

        let failing = PluginBackend(
            pluginId: "fail",
            appName: "Fail",
            bundleIdentifier: "com.example.fail",
            folder: dir,
            spec: PluginTabSource(bundleIdentifier: "com.example.fail", listTabs: ["./fail.sh"], activateTab: ["./fail.sh"])
        )
        #expect(failing.fetchLiveTabsOutcome(fetchStart: Date(), activeTimes: &activeTimes, currentFlowSourceAppBundleIdentifier: nil) == .unreadable)

        let invalid = PluginBackend(
            pluginId: "bad",
            appName: "Bad",
            bundleIdentifier: "com.example.bad",
            folder: dir,
            spec: PluginTabSource(bundleIdentifier: "com.example.bad", listTabs: ["./bad.sh"], activateTab: ["./bad.sh"])
        )
        #expect(invalid.fetchLiveTabsOutcome(fetchStart: Date(), activeTimes: &activeTimes, currentFlowSourceAppBundleIdentifier: nil) == .unreadable)
    }
}
