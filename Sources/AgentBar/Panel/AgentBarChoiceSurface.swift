import IndieCommandBar
import IndieDesignTokens
import SwiftUI

/// Answer and choice options (a question's options, a permission's choices, a plan's options, a Desktop
/// turn's action buttons) are a list you read before you pick: **solid, never glass** (indie-design rule 6,
/// owner 2026-12-09). A token surface with a hairline border; the keyboard / selected one keeps the neutral
/// selection fill and gets an accent border; hover strengthens the border. At least `regular` tall
/// (`IndieTokens.ControlHeight`), so a one-line option matches the buttons beside it.
struct AgentBarChoiceSurface: ViewModifier {
    @Environment(\.commandBarTheme) private var theme
    var isSelected: Bool
    var shape: AgentBarGlassShape = .rounded(IndieTokens.Radius.md)
    @State private var isHovering = false

    func body(content: Content) -> some View {
        let outline = shape.shape
        content
            .frame(minHeight: AgentBarControlSize.regular.height)
            .background(outline.fill(isSelected ? AnswerOptionRowView.selectionFill : AgentBarChoiceColors.fill.color))
            .overlay(
                outline.stroke(borderColor, lineWidth: isSelected ? 1.5 : 1).allowsHitTesting(false)
            )
            .onHover { isHovering = $0 }
    }

    private var borderColor: Color {
        if isSelected { return theme.accentColor }
        return isHovering ? theme.accentColor.opacity(0.5) : AgentBarChoiceColors.border.color
    }
}

/// The tokens behind a choice option (tests check them): the raised surface and the default border.
enum AgentBarChoiceColors {
    static let fill = IndieTokens.Surface.raised
    static let border = IndieTokens.Border.default
}

extension View {
    /// A solid choice option (see `AgentBarChoiceSurface`). Never `.agentBarGlass` on an option.
    func agentBarChoice(isSelected: Bool, shape: AgentBarGlassShape = .rounded(IndieTokens.Radius.md)) -> some View {
        modifier(AgentBarChoiceSurface(isSelected: isSelected, shape: shape))
    }
}

/// A choice that is a one-line button (a Desktop turn's actions): a solid capsule of the regular height;
/// `isRecommended` gets the accent border.
struct AgentBarChoiceButtonStyle: ButtonStyle {
    var isRecommended = false

    func makeBody(configuration: Configuration) -> some View {
        AgentBarChoiceButtonBody(label: configuration.label, isPressed: configuration.isPressed, isRecommended: isRecommended)
    }
}

private struct AgentBarChoiceButtonBody<Label: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    let label: Label
    let isPressed: Bool
    let isRecommended: Bool

    var body: some View {
        label
            .font(.avenir(size: AgentBarControlSize.regular.fontSize, weight: isRecommended ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(IndieTokens.Text.primary.color)
            .agentBarControlFrame(.regular)
            .contentShape(Capsule())
            .agentBarChoice(isSelected: isRecommended, shape: .capsule)
            .opacity(isEnabled ? (isPressed ? 0.8 : 1) : 0.45)
    }
}

extension ButtonStyle where Self == AgentBarChoiceButtonStyle {
    /// A solid choice button (never glass): see `AgentBarChoiceSurface`.
    static func agentBarChoice(isRecommended: Bool = false) -> AgentBarChoiceButtonStyle {
        AgentBarChoiceButtonStyle(isRecommended: isRecommended)
    }
}
