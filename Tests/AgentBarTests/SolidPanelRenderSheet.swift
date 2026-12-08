import AppKit
import SwiftUI
import Testing
@testable import AgentBar

/// Renders the opaque panel (list + message card) light and dark to PNGs, offscreen (never on screen).
/// A tool, not a check: runs only when `AGENTBAR_SOLID_RENDER_OUT` is set.
@MainActor @Suite(.serialized)
struct SolidPanelRenderSheet {
    typealias F = AgentListFixtures
    nonisolated static let outDir = ProcessInfo.processInfo.environment["AGENTBAR_SOLID_RENDER_OUT"]

    private func makeModel(_ name: String, message: MessageCardModel = MessageCardModel()) -> AgentPanelModel {
        let defaults = makeScratchDefaults(name)
        let model = AgentPanelModel(
            store: FrecencyStore(defaults: defaults), triageStore: TriageStore(defaults: defaults),
            answer: AnswerCardModel(loadSessionContext: { _ in .empty }, openFile: { _ in }),
            permission: PermissionCardModel(loadSessionContext: { _ in .empty }),
            message: message,
            pages: AgentPagesModel(store: AgentSavedViewStore(defaults: defaults)), now: { F.now }
        )
        model.receive(F.snapshot([
            F.agent("a", label: "fix-login", project: "aptusfit", section: .needsYou, statusText: "asking a question"),
            F.agent("b", label: "chief-ops", project: "portfolio", section: .needsYou, statusText: "finished"),
            F.agent("c", label: "worker-fe", project: "agent-bar", section: .working, statusText: "running tests"),
            F.agent("d", label: "docs-pass", project: "mdly", section: .parked, statusText: "parked"),
        ]))
        return model
    }

    private func write(_ view: some View, size: CGSize, name: String, to dir: URL) async throws {
        for dark in [false, true] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            // A busy, saturated backdrop stands in for the desktop: the panel must hide it completely.
            let root = view
                .frame(width: size.width, height: size.height)
                .padding(24)
                .background(LinearGradient(colors: [.pink, .yellow, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing))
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
            try png.write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    @Test(.enabled(if: SolidPanelRenderSheet.outDir != nil))
    func renderPanel() async throws {
        let dir = URL(fileURLWithPath: try #require(Self.outDir))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let list = makeModel("solid-list")
        try await write(AgentPanelView(model: list, onClose: {}, onOpenSettings: {}),
                        size: CGSize(width: AgentPanelMetrics.width, height: 460), name: "panel-list", to: dir)

        let message = MessageCardModel(loadSessionContext: { _ in
            SessionContext(latestMessage: "All three refactors are done and the tests pass. **Next up:** the migration. Want me to start it?", planFile: nil)
        })
        message.statusSource = MessageFakeSource()
        let card = makeModel("solid-message", message: message)
        var agent = F.agent("c", label: "worker-fe", project: "agent-bar", section: .working)
        agent.sessionId = "session-1"
        message.open(agent)
        await waitUntil { message.card?.message != .loading }
        message.showComposer()
        message.setDraft("Yes, start the migration")
        try await write(AgentPanelView(model: card, onClose: {}, onOpenSettings: {}),
                        size: CGSize(width: AgentPanelMetrics.width, height: 460), name: "panel-message", to: dir)
    }
}
