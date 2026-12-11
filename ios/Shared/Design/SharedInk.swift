import IndieDesignTokens
import SwiftUI
import UIKit

/// The few colors the app AND its extensions (widgets, share sheet, Focus shield) must agree on, so the
/// Reading Ring widget draws the same rings as the reader. The app's DS layer reads these; extensions,
/// which cannot see DS, read them directly. Same switch as DS: `IndieLook` (1.0.0 values in Release).
enum SharedInk {
    // MARK: Accent (graphite: dark grey, light grey in dark mode)
    static let accent = IndieLook.pick(IndieAccent.graphite.default.color, legacy: Color.accentColor) // indie-design: allow (1.0.0 value)
    static let onAccent = IndieLook.pick(IndieAccent.graphite.on.color, legacy: Color.white) // indie-design: allow (1.0.0 value)
    static let accentUIColor = IndieLook.pick(IndieAccent.graphite.default.uiColor, legacy: UIColor.systemBlue) // indie-design: allow (1.0.0 value)
    static let onAccentUIColor = IndieLook.pick(IndieAccent.graphite.on.uiColor, legacy: UIColor.white) // indie-design: allow (1.0.0 value)

    // MARK: Reading rings (outer = article, inner = today, centre = week)
    static let ringArticle = IndieLook.pick(IndieTokens.Tag.blueFg.color, legacy: Color(red: 0.0, green: 0.48, blue: 1.0)) // indie-design: allow (1.0.0 value)
    static let ringToday = IndieLook.pick(IndieTokens.Tag.redFg.color, legacy: Color(red: 0.98, green: 0.27, blue: 0.37)) // indie-design: allow (1.0.0 value)
    static let ringWeek = IndieLook.pick(IndieTokens.Tag.greenFg.color, legacy: Color.green) // indie-design: allow (1.0.0 value)

    // MARK: Text and surfaces
    static let textPrimary = IndieLook.pick(IndieTokens.Text.primary.color, legacy: Color.primary) // indie-design: allow (1.0.0 value)
    static let textSecondary = IndieLook.pick(IndieTokens.Text.secondary.color, legacy: Color.secondary) // indie-design: allow (1.0.0 value)
    static let primaryStyle = IndieLook.pick(AnyShapeStyle(IndieTokens.Text.primary.color), legacy: AnyShapeStyle(HierarchicalShapeStyle.primary))
    static let secondaryStyle = IndieLook.pick(AnyShapeStyle(IndieTokens.Text.secondary.color), legacy: AnyShapeStyle(HierarchicalShapeStyle.secondary))
    static let labelUIColor = IndieLook.pick(IndieTokens.Text.primary.uiColor, legacy: UIColor.label) // indie-design: allow (1.0.0 value)
    static let secondaryLabelUIColor = IndieLook.pick(IndieTokens.Text.secondary.uiColor, legacy: UIColor.secondaryLabel) // indie-design: allow (1.0.0 value)
    /// Widget background (removed by iOS in tinted / clear home-screen modes).
    static let widgetBackground = IndieLook.pick(AnyShapeStyle(IndieTokens.Surface.raised.color), legacy: AnyShapeStyle(FillShapeStyle().tertiary))
    /// Dims the host app behind the share sheet card.
    static let dimmerUIColor = UIColor.black.withAlphaComponent(0.45) // indie-design: allow (dimmer, both modes)

    /// Letter tiles standing in for favicons: deep tag inks, white letter, stable per site.
    static let monogramPalette: [Color] = IndieLook.pick(
        [IndieTokens.Tag.blueFg, IndieTokens.Tag.indigoFg, IndieTokens.Tag.purpleFg, IndieTokens.Tag.pinkFg,
         IndieTokens.Tag.orangeFg, IndieTokens.Tag.tealFg, IndieTokens.Tag.greenFg, IndieTokens.Tag.redFg].map { $0.light.color },
        legacy: [.blue, .indigo, .purple, .pink, .orange, .teal, .green, .brown] // indie-design: allow (1.0.0 value)
    )
    static let onMonogram = Color.white // indie-design: allow (on deep tile ink, both modes)
}
