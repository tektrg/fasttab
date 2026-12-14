import IndieCommandBar
import IndieDesignTokens
import SwiftUI

/// Agent Bar's one alias file onto the shared Indie design tokens (skill `indie-design`).
/// Views use these names, never a raw or system colour (`.red`, `.orange`…), so light/dark and
/// contrast come from `IndieDesignTokens` (L1). The panel is opaque on purpose (owner 2026-12-08:
/// the glass was hard to read over busy desktops): panel = canvas, cards/menus = raised, message
/// box = raised fill + strong border.
enum AgentBarColors {
    /// The token behind each role (tests check contrast and light/dark on these).
    enum Token {
        static let panel = IndieTokens.Surface.canvas
        static let raised = IndieTokens.Surface.raised
        static let input = IndieTokens.Surface.raised
        static let inputBorder = IndieTokens.Border.strong
        static let panelBorder = IndieTokens.Border.default
        static let need = IndieTokens.Status.need
        static let needBg = IndieTokens.Status.needBg
        static let ask = IndieTokens.Status.ask
        static let askBg = IndieTokens.Status.askBg
        static let run = IndieTokens.Status.run
        static let warn = IndieTokens.Status.warn
        static let warnBg = IndieTokens.Status.warnBg
        static let park = IndieTokens.Status.park
        static let ended = IndieTokens.Text.faint
        static let cobalt = IndieAccent.cobalt.default
        static let cobaltOn = IndieAccent.cobalt.on
        /// Native controls draw white labels on their tint, so the tint stays the deep cobalt in dark too.
        static let cobaltControl = IndieTokens.Palette.cobalt600
    }

    // MARK: Surfaces

    /// The whole panel (list, cards, footer) and the corner pill.
    static var panel: Color { Token.panel.color }
    /// Cards, menus, banners and quoted blocks that sit on the panel.
    static var raised: Color { Token.raised.color }
    /// The message box's fill: raised, so it reads as a field on the canvas panel.
    static var input: Color { Token.input.color }
    /// The message box's outline.
    static var inputBorder: Color { Token.inputBorder.color }
    /// The outline of the panel, menus and quoted blocks.
    static var border: Color { Token.panelBorder.color }

    // MARK: Status: same meaning in every app (`need`/`ask`/`run`/`warn`/`park`)

    static var need: Color { Token.need.color }
    static var needBg: Color { Token.needBg.color }
    /// An offer the user may take (a Suggested row): calm blue, never the red `need`.
    static var ask: Color { Token.ask.color }
    static var askBg: Color { Token.askBg.color }
    static var run: Color { Token.run.color }
    static var warn: Color { Token.warn.color }
    static var warnBg: Color { Token.warnBg.color }
    static var park: Color { Token.park.color }
    /// A failure (send failed, switch failed). No AA-safe `danger` token exists (`feedback.negative`
    /// is a soft clay, below 4.5:1 as text), and a failure is something that needs you: `need`.
    static var danger: Color { need }
    static var dangerBg: Color { needBg }
    /// An ended row's dot: faint, no status meaning.
    static var ended: Color { Token.ended.color }

    // MARK: Accent

    /// Agent Bar's accent (the shell theme: highlights, selected chips, accent text): cobalt
    /// (indie-design accent registry). A colour the owner picked in Settings › Appearance still wins;
    /// "System" means the app's own accent.
    static func accent(for choice: CommandBarAccent) -> Color {
        choice == .system ? Token.cobalt.color : choice.color
    }

    /// Text/icons on an `accent(for:)` fill: cobalt's own `on` token (dark text on the light
    /// dark-mode cobalt), white on a system colour the owner picked.
    static func onAccent(for choice: CommandBarAccent) -> Color {
        choice == .system ? Token.cobaltOn.color : .white
    }

    /// `.tint` for native controls (prominent buttons, toggles), which draw a white label on it.
    static func controlTint(for choice: CommandBarAccent) -> Color {
        choice == .system ? Token.cobaltControl.color : choice.color
    }
}

private struct OnAccentKey: EnvironmentKey {
    static let defaultValue: Color = .white
}

extension EnvironmentValues {
    /// `AgentBarColors.onAccent(for:)` for the panel's accent; set once by `AgentPanelView`.
    var agentBarOnAccent: Color {
        get { self[OnAccentKey.self] }
        set { self[OnAccentKey.self] = newValue }
    }
}

extension AgentSection {
    /// The row's status dot, by section (the status colours above).
    var dotColor: Color {
        switch self {
        case .needsYou, .olderQuestions: AgentBarColors.need
        case .suggested: AgentBarColors.ask
        case .working: AgentBarColors.run
        case .finished: AgentBarColors.ended
        case .parked: AgentBarColors.park
        case .ended: AgentBarColors.ended
        case .sleeping: .clear   // no live status to show
        }
    }
}
