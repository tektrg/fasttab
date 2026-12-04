import AppKit
import SwiftUI

/// The message box: a rounded Liquid Glass field (material on macOS < 26) with the send arrow inside at the
/// trailing edge, disabled while nothing can go. Keys stay `MultiLineAnswerField`'s: Return sends, Shift+Return
/// adds a line, Esc leaves. Grows with its text from one line up to `maxTextHeight`, then scrolls inside.
struct GlassMessageField: View {
    @Binding var text: String
    let placeholder: String
    let canSend: Bool
    /// Tooltip of the arrow (Send, Send anyway, Wake & send, Compact…).
    let sendHelp: String
    var isConfirming = false
    /// Focus mode: fill the height it is given instead of growing with the text.
    var fills = false
    var fontSize: CGFloat?
    let onSubmit: () -> Void
    let onLeave: () -> Void
    var onImages: (([NSImage]) -> Void)?

    static let maxTextHeight: CGFloat = 132
    static let cornerRadius: CGFloat = 18
    private static let sendSize: CGFloat = 24

    @State private var textHeight: CGFloat = 0

    private var font: CGFloat { fontSize ?? 13 }
    /// One line of the text view (font line height + its 2pt top/bottom inset).
    private var minTextHeight: CGFloat { ceil(NSFont.systemFont(ofSize: font).boundingRectForFont.height) + 4 }

    /// The field's text height for a measured text height: never below one line, never above the cap.
    static func clampedHeight(measured: CGFloat, min: CGFloat, max: CGFloat = maxTextHeight) -> CGFloat {
        Swift.min(Swift.max(measured, min), max)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        HStack(alignment: .bottom, spacing: 6) {
            ZStack(alignment: .topLeading) {
                MultiLineAnswerField(text: $text, onSubmit: onSubmit, onLeave: onLeave, onImages: onImages, fontSize: fontSize)
                if text.isEmpty {
                    Text(placeholder)
                        .font(.avenir(size: font))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .padding(.leading, 5)   // the text view's line fragment padding
                        .padding(.top, 2)
                        .allowsHitTesting(false)
                }
            }
            .background(alignment: .top) { sizer }
            .frame(height: fills ? nil : Self.clampedHeight(measured: textHeight, min: minTextHeight))
            .frame(maxHeight: fills ? .infinity : nil)
            sendButton
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .padding(.vertical, 5)
        .glassField(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.10)).allowsHitTesting(false))
    }

    /// The draft laid out like the text view (same font, width minus padding), never drawn: its height drives the field's.
    private var sizer: some View {
        Text(text.hasSuffix("\n") || text.isEmpty ? text + " " : text)
            .font(.system(size: font))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .hidden()
            .onContentHeightChange { textHeight = $0 }
    }

    private var sendButton: some View {
        Button(action: onSubmit) {
            Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: Self.sendSize, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(canSend ? (isConfirming ? Color.orange : Color.accentColor) : Color.secondary.opacity(0.5))
                .frame(width: Self.sendSize + 4, height: Self.sendSize + 4)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        .help("\(sendHelp) (↩)")
        .accessibilityLabel(sendHelp)
        .keepsColorWhenInactive()
    }
}

private extension View {
    /// Liquid Glass on macOS 26 (the SDK this builds with), the regular material before it.
    @ViewBuilder
    func glassField(_ shape: RoundedRectangle) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }
}
