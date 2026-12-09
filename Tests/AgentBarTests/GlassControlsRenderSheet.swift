import AppKit
import IndieCommandBar
import ScreenCaptureKit
import SwiftUI
import Testing
@testable import AgentBar

/// Renders Agent Bar's glass controls (on a solid card, as in the panel) light and dark to PNGs, offscreen.
/// A tool, not a check: runs only when `AGENTBAR_GLASS_RENDER_OUT` is set. A bitmap capture (`cacheDisplay`)
/// skips macOS 26 Liquid Glass and everything inside it, so the solid fallback is rendered that way and the
/// glass through ScreenCaptureKit on an off-screen window.
@MainActor @Suite(.serialized)
struct GlassControlsRenderSheet {
    nonisolated static let outDir = ProcessInfo.processInfo.environment["AGENTBAR_GLASS_RENDER_OUT"]

    private struct Gallery: View {
        @State var draft = "Yes, start the migration"

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                // A list row's trailing controls: copy, ⋯ and the red Answer, one compact height.
                HStack(spacing: 6) {
                    Text("row controls").font(.avenir(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer()
                    CopyIdentityButton(isCopied: false, onCopy: {})
                    RowActionMenu(actions: [], font: .avenir(size: 11), controlHeight: AgentBarControlSize.compact.height) { _ in }
                        .agentBarGlass(shape: .circle)
                    RowActionCapsuleButton(titles: .init(idle: "Answer"), isAlert: true, font: .avenir(size: 11, weight: .medium),
                                           height: AgentBarControlSize.compact.height) {}
                        .agentBarGlass()
                }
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
                HStack(spacing: 8) {   // a Desktop turn's actions: solid choices, glass Message, one height
                    Button("Ship it") {}.buttonStyle(.agentBarChoice(isRecommended: true))
                    Button("Wait") {}.buttonStyle(.agentBarChoice())
                    Spacer()
                    Button {} label: { Label("Message", systemImage: "text.bubble") }.buttonStyle(.agentBarGlass())
                }
                HStack(spacing: 10) {
                    Button("Disabled") {}.buttonStyle(.agentBarGlass(prominent: true)).disabled(true)
                    Button("Allow always") {}.buttonStyle(.agentBarGlass(prominent: true, tint: AgentBarGlassColors.dangerFill.color))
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
        let size = CGSize(width: AgentPanelMetrics.width, height: 520)
        for dark in [false, true] {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let suffix = dark ? "dark" : "light"
            // 1. The solid (pre-macOS 26) controls: a plain bitmap capture, which skips Liquid Glass.
            let solid = NSHostingView(rootView: Gallery()
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.agentBarGlassDrawsSolid, true))
            solid.appearance = appearance
            solid.frame = CGRect(origin: .zero, size: size)
            for _ in 0..<4 {
                solid.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(200))
            }
            let bitmap = try #require(solid.bitmapImageRepForCachingDisplay(in: solid.bounds))
            appearance?.performAsCurrentDrawingAppearance { solid.cacheDisplay(in: solid.bounds, to: bitmap) }
            try #require(bitmap.representation(using: .png, properties: [:]))
                .write(to: dir.appendingPathComponent("controls-solid-\(suffix).png"))

            // 2. The real glass: an off-screen window captured by ScreenCaptureKit (needs Screen Recording
            // permission for the test host; skipped with a note when denied).
            let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = appearance
            window.contentView = NSHostingView(rootView: Gallery()
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, dark ? .dark : .light))
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(900))
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                let scWindow = try #require(content.windows.first { $0.windowID == CGWindowID(window.windowNumber) })
                let config = SCStreamConfiguration()
                config.width = Int(size.width * 2)
                config.height = Int(size.height * 2)
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(desktopIndependentWindow: scWindow), configuration: config)
                let rep = NSBitmapImageRep(cgImage: image)
                try #require(rep.representation(using: .png, properties: [:]))
                    .write(to: dir.appendingPathComponent("controls-glass-\(suffix).png"))
            } catch {
                try "glass capture unavailable: \(error)".write(
                    to: dir.appendingPathComponent("controls-glass-\(suffix).txt"), atomically: true, encoding: .utf8)
            }
        }
    }
}
