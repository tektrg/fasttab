import IndieDesignTokens
import SwiftUI

/// Agent Bar's one look for things you press (skill `indie-design` rule 6, owner 2026-12-08):
/// **glass on controls, solid on content.** Buttons, chips, ⋯ triggers, icon buttons and the send
/// button are Liquid Glass; the panel, cards, menus and the message field stay solid on tokens
/// (`AgentBarColors`). The one primary action of a group (Allow, Send, Submit) is `prominent`:
/// glass tinted with the control tint, white label. Before macOS 26 the same control is solid:
/// a raised capsule with a hairline, or the control tint for a prominent one.
///
/// Screens never pick a material themselves: `.buttonStyle(.agentBarGlass(...))` on a `Button`,
/// `.agentBarGlass(...)` on anything else that is pressed (a `Menu` label, a shared IndieCommandBar
/// capsule, a selection chip).
///
/// **Controls in one row share one height** (indie-design, owner 2026-12-09): every control is one of the
/// `AgentBarControlSize` heights (`IndieTokens.ControlHeight`); an icon button is a circle of that height,
/// a text button or chip a capsule of it. A row picks ONE size for all its controls.
struct AgentBarGlassButtonStyle: ButtonStyle {
    var prominent = false
    var shape: AgentBarGlassShape = .capsule
    /// Overrides the prominent tint (e.g. `AgentBarColors.danger` while a risky press is armed).
    var tint: Color?
    var size: AgentBarControlSize = .regular

    func makeBody(configuration: Configuration) -> some View {
        AgentBarGlassButtonBody(
            label: configuration.label, isPressed: configuration.isPressed,
            prominent: prominent, shape: shape, tint: tint, size: size
        )
    }
}

/// The control heights (`IndieTokens.ControlHeight`): compact = list-row actions and detail headers,
/// regular = card action bars and answer options, large = Focus mode.
enum AgentBarControlSize: CaseIterable {
    case compact, regular, large

    var height: CGFloat {
        switch self {
        case .compact: IndieTokens.ControlHeight.compact
        case .regular: IndieTokens.ControlHeight.regular
        case .large: IndieTokens.ControlHeight.large
        }
    }

    /// A text control's side padding (its height is fixed; the label is centred in it).
    var horizontalPadding: CGFloat {
        switch self {
        case .compact: IndieTokens.Space.s2
        case .regular: IndieTokens.Space.s3
        case .large: IndieTokens.Space.s4
        }
    }

    /// The label's size when it sets no font of its own.
    var fontSize: CGFloat {
        switch self {
        case .compact: 12
        case .regular: 13
        case .large: 15
        }
    }
}

extension View {
    /// Sizes a control to `size`: a circle/square of the height for icon controls, else a fixed-height
    /// capsule with the size's side padding. Never taller with a bigger label: the label is one line.
    func agentBarControlFrame(_ size: AgentBarControlSize, isIcon: Bool = false) -> some View {
        Group {
            if isIcon {
                frame(width: size.height, height: size.height)
            } else {
                padding(.horizontal, size.horizontalPadding).frame(height: size.height)
            }
        }
    }
}

extension ButtonStyle where Self == AgentBarGlassButtonStyle {
    /// Glass for a text button: neutral, or accent-tinted for the group's primary action.
    static func agentBarGlass(
        prominent: Bool = false, shape: AgentBarGlassShape = .capsule, tint: Color? = nil,
        size: AgentBarControlSize = .regular
    ) -> AgentBarGlassButtonStyle {
        AgentBarGlassButtonStyle(prominent: prominent, shape: shape, tint: tint, size: size)
    }

    /// Focus mode's big buttons.
    static func agentBarGlassLarge(prominent: Bool = false, tint: Color? = nil) -> AgentBarGlassButtonStyle {
        AgentBarGlassButtonStyle(prominent: prominent, tint: tint, size: .large)
    }

    /// Glass for an icon-only button: a circle of the compact height (rows and detail headers).
    static var agentBarGlassIcon: AgentBarGlassButtonStyle {
        AgentBarGlassButtonStyle(shape: .circle, size: .compact)
    }
}

/// The glass's outline. `circle` for icon buttons, `rounded` for option rows.
enum AgentBarGlassShape: Equatable {
    case capsule, circle
    case rounded(CGFloat)

    var shape: AnyShape {
        switch self {
        case .capsule: AnyShape(Capsule())
        case .circle: AnyShape(Circle())
        case .rounded(let radius): AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }
}

/// The token pairs behind the glass (tests check their contrast). Neutral: primary text on the raised
/// surface; prominent: the control tint (deep cobalt, both appearances) with cobalt's light `on` (white).
enum AgentBarGlassColors {
    static let neutralFill = IndieTokens.Surface.raised
    static let neutralLabel = IndieTokens.Text.primary
    static let neutralBorder = IndieTokens.Border.default
    static let prominentFill = AgentBarColors.Token.cobaltControl
    /// White in both appearances: the prominent fill stays deep in dark mode too.
    static let prominentLabel = IndieColorToken(light: IndieAccent.cobalt.on.light, dark: IndieAccent.cobalt.on.light)
    /// A prominent control armed for a risky press (Allow always, a privileged plan): the deep `need`
    /// in both appearances, so the white label stays readable (dark mode's `need` is a light red).
    static let dangerFill = IndieColorToken(light: AgentBarColors.Token.need.light, dark: AgentBarColors.Token.need.light)
    /// The send arrow while a risky send is armed: the deep `warn` in both appearances (icon only).
    static let warnFill = IndieColorToken(light: AgentBarColors.Token.warn.light, dark: AgentBarColors.Token.warn.light)
}

private struct ControlTintKey: EnvironmentKey {
    static let defaultValue: Color = AgentBarColors.Token.cobaltControl.color
}

extension EnvironmentValues {
    /// `AgentBarColors.controlTint(for:)` for the panel's accent (set once by `AgentPanelView`): the
    /// prominent glass's tint, so an owner-picked accent reaches it like it reaches native controls.
    var agentBarControlTint: Color {
        get { self[ControlTintKey.self] }
        set { self[ControlTintKey.self] = newValue }
    }
}

private struct SolidGlassFallbackKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Draws the pre-macOS 26 solid controls even on 26 (offscreen renders: bitmap capture skips Liquid Glass).
    var agentBarGlassDrawsSolid: Bool {
        get { self[SolidGlassFallbackKey.self] }
        set { self[SolidGlassFallbackKey.self] = newValue }
    }
}

private struct AgentBarGlassButtonBody<Label: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    let label: Label
    let isPressed: Bool
    let prominent: Bool
    let shape: AgentBarGlassShape
    let tint: Color?
    let size: AgentBarControlSize

    var body: some View {
        label
            .font(.avenir(size: size.fontSize, weight: prominent ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(prominent && isEnabled ? AgentBarGlassColors.prominentLabel.color : AgentBarGlassColors.neutralLabel.color)
            .agentBarControlFrame(size, isIcon: shape == .circle)
            .contentShape(shape.shape)
            .agentBarGlass(prominent: prominent && isEnabled, shape: shape, tint: tint)
            .opacity(isEnabled ? (isPressed ? 0.8 : 1) : 0.45)
            .scaleEffect(isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.08), value: isPressed)
    }
}

private struct AgentBarGlassBackground: ViewModifier {
    @Environment(\.agentBarControlTint) private var controlTint
    @Environment(\.agentBarGlassDrawsSolid) private var drawsSolid
    let prominent: Bool
    let shape: AgentBarGlassShape
    let tint: Color?

    func body(content: Content) -> some View {
        let outline = shape.shape
        let fill = tint ?? controlTint
        if #available(macOS 26, *), !drawsSolid {
            // A prominent control also gets a solid tint fill under its label: the system greys a
            // tinted glass in a window that is not key, and the corner card almost never is
            // (`becomesKeyOnlyIfNeeded`), so its Send read grey while the panel's was in the accent.
            content
                .background(outline.fill(prominent ? fill : Color.clear))
                .glassEffect(prominent ? Glass.regular.tint(fill).interactive() : Glass.regular.interactive(), in: outline)
        } else {
            content
                .background(outline.fill(prominent ? fill : AgentBarGlassColors.neutralFill.color))
                .overlay(outline.stroke(prominent ? Color.clear : AgentBarGlassColors.neutralBorder.color, lineWidth: 1).allowsHitTesting(false))
        }
    }
}

extension View {
    /// The glass behind something pressed that is not a plain `Button` (a `Menu` trigger, a shared
    /// capsule, a selection chip). Never on a panel, card, list or text box.
    func agentBarGlass(prominent: Bool = false, shape: AgentBarGlassShape = .capsule, tint: Color? = nil) -> some View {
        modifier(AgentBarGlassBackground(prominent: prominent, shape: shape, tint: tint))
    }
}
