import AppKit
import SwiftUI
import Testing
@testable import AgentBar

/// Renders the auto-shown corner card (one agent with a question) light and dark to PNGs, offscreen,
/// at the default and at a dragged panel size. A tool, not a check: runs only when
/// `AGENTBAR_CORNER_RENDER_OUT` is set. Controls draw their solid fallback (bitmap capture skips glass).
@MainActor @Suite(.serialized)
struct CornerCardRenderSheet {
    typealias A = AnswerFixtures
    typealias F = AgentListFixtures
    nonisolated static let outDir = ProcessInfo.processInfo.environment["AGENTBAR_CORNER_RENDER_OUT"]

    nonisolated private static let longMessage = """
    Two workers are now running on this. Nothing is finished yet.

    A per-subreddit library already exists in `memory/Areas/audience-building/reddit/`: an index, one page per sub \
    with its rules, top posts and our history, plus a log. It was last checked on 12-12, though.

    1. **Library refresh (reading Reddit only):** for every sub we use or target, the worker re-reads the live rules, \
    the top posts of the month and everything we have posted there.
    2. **Rules gate in `social-preflight`:** any Reddit draft that breaks a sub's rules will fail the check.
    """

    private func makeModel() async throws -> AgentPanelModel {
        let defaults = makeScratchDefaults("corner-render")
        let model = AgentPanelModel(
            store: FrecencyStore(defaults: defaults), triageStore: TriageStore(defaults: defaults),
            answer: AnswerCardModel(loadSessionContext: { _ in
                SessionContext(latestMessage: Self.longMessage, planFile: nil)
            }, openFile: { _ in }),
            permission: PermissionCardModel(loadSessionContext: { _ in .empty }),
            now: { F.now }
        )
        // Same rig as `CornerCardOpeningTests`: a status source must be set for a card to open.
        let source = PermissionFakeSource()
        source.screen = .screen(lines: PermissionFixtures.screen(for: PermissionFixtures.bash), readAt: F.now)
        model.statusSource = source
        var agent = F.agent("q", label: "reddit-channel", project: "01_Project", section: .needsYou)
        agent.blocker = .question(A.question())
        agent.sessionId = "session-1"
        model.receive(F.snapshot([agent]))
        #expect(model.openCardForCorner(agentID: "q"))
        await waitUntil { model.answer.card?.message != .loading }
        return model
    }

    private func write(_ view: some View, size: CGSize, name: String, to dir: URL) async throws {
        for dark in [false, true] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let root = view
                .frame(width: size.width, height: size.height)
                .padding(24)
                .background(Color.gray.opacity(0.4))
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.agentBarGlassDrawsSolid, true)
            let host = NSHostingView(rootView: root)
            host.appearance = appearance
            host.frame = CGRect(origin: .zero, size: CGSize(width: size.width + 48, height: size.height + 48))
            for _ in 0..<5 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(200))
            }
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            appearance?.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: bitmap) }
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    @Test(.enabled(if: CornerCardRenderSheet.outDir != nil))
    func renderCornerCard() async throws {
        let dir = URL(fileURLWithPath: try #require(Self.outDir))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let screen = CGRect(x: 0, y: 0, width: 1_728, height: 1_080)
        for (name, panelSize) in [("corner-default", AgentPanelSize()), ("corner-dragged", AgentPanelSize(width: 820, listHeight: 560))] {
            let model = try await makeModel()
            let size = CornerTabPlacement.cardSize(for: panelSize, maxVisibleRows: 9, in: screen)
            let view = AgentPanelView(
                model: model, onClose: {}, onOpenSettings: {},
                corner: .init(onExpand: {}, onDismiss: {}, bodyHeight: CornerTabPlacement.cardBodyHeight(cardHeight: size.height))
            )
            try await write(view, size: size, name: name, to: dir)
        }
        // The panel's own answer card, for comparison.
        let panel = try await makeModel()
        try await write(AgentPanelView(model: panel, onClose: {}, onOpenSettings: {}),
                        size: CornerTabPlacement.cardSize(for: AgentPanelSize(), maxVisibleRows: 9, in: screen),
                        name: "panel-answer", to: dir)
    }
}
