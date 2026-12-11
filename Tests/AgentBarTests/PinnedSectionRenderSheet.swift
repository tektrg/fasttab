import AppKit
import SwiftUI
import Testing
@testable import AgentBar

/// Renders the panel with its Pinned section (a waiting pinned agent, a working one, a Not running pin) light
/// and dark to PNGs, offscreen (never on screen). A tool, not a check: runs only when `AGENTBAR_PINS_RENDER_OUT` is set.
@MainActor @Suite(.serialized)
struct PinnedSectionRenderSheet {
    typealias F = AgentListFixtures
    nonisolated static let outDir = ProcessInfo.processInfo.environment["AGENTBAR_PINS_RENDER_OUT"]

    private func agent(_ id: String, _ label: String, _ project: String, _ section: AgentSection, _ status: String) -> AgentSnapshot {
        var agent = F.agent(id, label: label, project: project, section: section, statusText: status)
        agent.pinKey = "local|\(project)|\(label)"
        return agent
    }

    @Test(.enabled(if: PinnedSectionRenderSheet.outDir != nil))
    func renderPinnedSection() async throws {
        let dir = URL(fileURLWithPath: try #require(Self.outDir))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let defaults = makeScratchDefaults("pins-render")
        let model = AgentPanelModel(store: FrecencyStore(defaults: defaults), triageStore: TriageStore(defaults: defaults), now: { F.now })
        var ask = agent("a", "fix-login", "aptusfit", .needsYou, "Permission: run the migration?")
        ask.blocker = .questionNotAnswerable
        var snapshot = F.snapshot([
            ask,
            agent("b", "chief-ops", "portfolio", .working, "running tests"),
            agent("c", "worker-fe", "agent-bar", .working, "editing files"),
            agent("d", "docs-pass", "mdly", .finished, "finished"),
        ])
        snapshot.pins = [
            AgentPin(key: "local|portfolio|chief-ops", name: "chief-ops", machine: "local", project: "portfolio", pinnedAt: 3),
            AgentPin(key: "local|aptusfit|fix-login", name: "fix-login", machine: "local", project: "aptusfit", pinnedAt: 2),
            AgentPin(key: "oracle|vn-house|scraper", name: "scraper", machine: "oracle", project: "vn-house", pinnedAt: 1),
        ]
        model.receive(snapshot)
        model.select(agentID: "b")

        let size = CGSize(width: AgentPanelMetrics.width, height: 520)
        for dark in [false, true] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let root = AgentPanelView(model: model, onClose: {}, onOpenSettings: {})
                .frame(width: size.width, height: size.height)
                .padding(24)
                .background(Color.gray.opacity(0.3))
                .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: root)
            host.appearance = appearance
            host.frame = CGRect(origin: .zero, size: CGSize(width: size.width + 48, height: size.height + 48))
            for _ in 0..<4 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(200))
            }
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            appearance?.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: bitmap) }
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent("pinned-\(dark ? "dark" : "light").png"))
        }
    }
}
