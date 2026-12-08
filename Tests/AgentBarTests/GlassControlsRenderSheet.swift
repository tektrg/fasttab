import AppKit
import SwiftUI
import Testing
@testable import AgentBar

/// Renders Agent Bar's glass controls (on a solid card, as in the panel) light and dark to PNGs, offscreen.
/// A tool, not a check: runs only when `AGENTBAR_GLASS_RENDER_OUT` is set. `cacheDisplay` may not draw
/// macOS 26 Liquid Glass faithfully (it is a window-server backdrop); the shapes, tints and labels show.
@MainActor @Suite(.serialized)
struct GlassControlsRenderSheet {
    nonisolated static let outDir = ProcessInfo.processInfo.environment["AGENTBAR_GLASS_RENDER_OUT"]

    private struct Gallery: View {
        @State var draft = "Yes, start the migration"

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    DetailBackButton(action: {})
                    Text("fix-login").font(.avenir(size: 14, weight: .semibold))
                    Spacer()
                    OpenAgentButton(onOpen: {})
                    CopyIdentityButton(isCopied: false, showsLabel: true, onCopy: {})
                }
                Text("Answer options").font(.avenir(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                VStack(spacing: 4) {
                    AnswerOptionRowView(option: .init(index: 1, label: "Ship it", description: "Merge and deploy now", isOther: false),
                                        isMultiSelect: false, isHighlighted: true, isChecked: false, isTypingHere: false,
                                        otherText: .constant(""), onSubmitText: {}, onLeaveText: {})
                    AnswerOptionRowView(option: .init(index: 2, label: "Wait", description: "Hold until tests pass", isOther: false),
                                        isMultiSelect: false, isHighlighted: false, isChecked: false, isTypingHere: false,
                                        otherText: .constant(""), onSubmitText: {}, onLeaveText: {})
                }
                HStack(spacing: 10) {
                    PersonaMachineChips(chips: [.init(id: "pro", label: "Pro"), .init(id: "air", label: "Air")], selectedID: "pro")
                    Spacer()
                    Button("Open terminal") {}.buttonStyle(.agentBarGlass())
                    Button("Deny") {}.buttonStyle(.agentBarGlass())
                    Button("Allow") {}.buttonStyle(.agentBarGlass(prominent: true))
                }
                HStack(spacing: 10) {
                    Button("Disabled") {}.buttonStyle(.agentBarGlass(prominent: true)).disabled(true)
                    Button("Allow always") {}.buttonStyle(.agentBarGlass(prominent: true, tint: AgentBarColors.danger))
                    Spacer()
                    Image(systemName: "ellipsis").frame(width: 20, height: 20).agentBarGlass(shape: .circle)
                }
                GlassMessageField(text: $draft, placeholder: "Message", canSend: true, sendHelp: "Send",
                                  onSubmit: {}, onLeave: {})
                GlassMessageField(text: .constant(""), placeholder: "Message (nothing to send)", canSend: false, sendHelp: "Send",
                                  onSubmit: {}, onLeave: {})
            }
            .padding(18)
            .background(AgentBarColors.panel)
        }
    }

    @Test(.enabled(if: GlassControlsRenderSheet.outDir != nil))
    func renderControls() async throws {
        let dir = URL(fileURLWithPath: try #require(Self.outDir))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let size = CGSize(width: AgentPanelMetrics.width, height: 420)
        for dark in [false, true] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let root = Gallery()
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: root)
            host.appearance = appearance
            host.frame = CGRect(origin: .zero, size: size)
            for _ in 0..<4 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(200))
            }
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            appearance?.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: bitmap) }
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent("controls-\(dark ? "dark" : "light").png"))
        }
    }
}
