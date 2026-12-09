import Foundation
import IndieDesignTokens
import Testing
@testable import AgentBar

/// Glass on controls, solid on content (indie-design rule 6): the token pairs behind Agent Bar's glass
/// buttons stay readable (WCAG AA 4.5:1) in light and dark. On macOS 26 the tint carries the contrast;
/// before it, these exact fills are drawn solid. Pure: token values only.
struct AgentBarGlassButtonStyleTests {
    typealias G = AgentBarGlassColors

    private func luminance(_ c: IndieRGBA) -> Double {
        func linear(_ v: UInt8) -> Double {
            let s = Double(v) / 255
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
    }

    private func contrast(_ a: IndieRGBA, _ b: IndieRGBA) -> Double {
        let (hi, lo) = (max(luminance(a), luminance(b)), min(luminance(a), luminance(b)))
        return (hi + 0.05) / (lo + 0.05)
    }

    @Test(arguments: [false, true])
    func prominentLabelIsAAOnTheAccentTint(dark: Bool) {
        #expect(contrast(G.prominentLabel.resolved(dark: dark), G.prominentFill.resolved(dark: dark)) >= 4.5)
    }

    /// Armed risky presses keep a readable white label in dark mode too; the warn arrow is an icon (3:1).
    @Test(arguments: [false, true])
    func armedTintsKeepTheLabelReadable(dark: Bool) {
        #expect(contrast(G.prominentLabel.resolved(dark: dark), G.dangerFill.resolved(dark: dark)) >= 4.5)
        #expect(contrast(G.prominentLabel.resolved(dark: dark), G.warnFill.resolved(dark: dark)) >= 3)
    }

    @Test(arguments: [false, true])
    func neutralLabelIsAAOnTheRaisedFill(dark: Bool) {
        #expect(contrast(G.neutralLabel.resolved(dark: dark), G.neutralFill.resolved(dark: dark)) >= 4.5)
    }

    /// The prominent tint is the same deep cobalt native controls use, and its fallbacks are tokens.
    @Test func fillsAreTheSharedTokens() {
        #expect(G.prominentFill == AgentBarColors.Token.cobaltControl)
        #expect(G.neutralFill == IndieTokens.Surface.raised)
        #expect(G.neutralLabel == IndieTokens.Text.primary)
        #expect(G.prominentLabel.light == IndieAccent.cobalt.on.light)
        #expect(G.prominentLabel.dark == IndieAccent.cobalt.on.light)
    }

    /// Controls that sit together share one height: every size is a `control.height` token, in order.
    @Test func controlSizesAreTheSharedHeightTokens() {
        #expect(AgentBarControlSize.compact.height == IndieTokens.ControlHeight.compact)
        #expect(AgentBarControlSize.regular.height == IndieTokens.ControlHeight.regular)
        #expect(AgentBarControlSize.large.height == IndieTokens.ControlHeight.large)
        #expect(AgentBarControlSize.allCases.map(\.height) == AgentBarControlSize.allCases.map(\.height).sorted())
        #expect(AgentBarGlassButtonStyle.agentBarGlassIcon.size == .compact)
        #expect(AgentBarGlassButtonStyle.agentBarGlass().size == .regular)
        #expect(AgentBarGlassButtonStyle.agentBarGlassLarge().size == .large)
    }

    /// Answer / choice options are solid: opaque token fill and border, and readable text on the fill.
    @Test(arguments: [false, true])
    func choiceOptionsAreSolidTokens(dark: Bool) {
        #expect(AgentBarChoiceColors.fill == IndieTokens.Surface.raised)
        #expect(AgentBarChoiceColors.border == IndieTokens.Border.default)
        #expect(AgentBarChoiceColors.fill.resolved(dark: dark).alpha == 1)
        #expect(contrast(IndieTokens.Text.primary.resolved(dark: dark), AgentBarChoiceColors.fill.resolved(dark: dark)) >= 4.5)
    }

    /// Reading surfaces stay solid: the panel, cards and message field are opaque tokens, never glass.
    @Test(arguments: [false, true])
    func readingSurfacesStayOpaque(dark: Bool) {
        for token in [AgentBarColors.Token.panel, AgentBarColors.Token.raised, AgentBarColors.Token.input] {
            #expect(token.resolved(dark: dark).alpha == 1)
        }
    }
}
