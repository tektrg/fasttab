import Foundation
import IndieCommandBar
import IndieDesignTokens
import Testing
@testable import AgentBar

/// The opaque panel (2026-12-08) must stay readable: every status/text role meets WCAG AA (4.5:1) as small
/// text on both surfaces it sits on (panel canvas, raised cards), in light and dark. Pure: token values only.
struct AgentBarColorsTests {
    typealias T = AgentBarColors.Token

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

    @Test(arguments: [
        ("need", T.need), ("run", T.run), ("warn", T.warn), ("park", T.park), ("cobalt", T.cobalt),
        ("text.primary", IndieTokens.Text.primary), ("text.secondary", IndieTokens.Text.secondary),
        ("text.muted", IndieTokens.Text.muted),
    ])
    func textRolesAreAAOnPanelAndCards(name: String, token: IndieColorToken) {
        for dark in [false, true] {
            for surface in [T.panel, T.raised, T.input] {
                let ratio = contrast(token.resolved(dark: dark), surface.resolved(dark: dark))
                #expect(ratio >= 4.5, "\(name) on \(surface.resolved(dark: dark).hex) (\(dark ? "dark" : "light")) = \(ratio)")
            }
        }
    }

    @Test func surfacesAreOpaqueAndFollowTheAppearance() {
        for surface in [T.panel, T.raised, T.input] {
            #expect(surface.light.alpha == 1 && surface.dark.alpha == 1)
            #expect(surface.light != surface.dark)
        }
    }

    @Test func warningTextIsTheSharedWarnToken() {
        #expect(T.warn == IndieTokens.Status.warn)
    }

    @Test func statusBackgroundsKeepTheirTextReadable() {
        for dark in [false, true] {
            #expect(contrast(T.need.resolved(dark: dark), T.needBg.resolved(dark: dark)) >= 4.5)
            #expect(contrast(T.warn.resolved(dark: dark), T.warnBg.resolved(dark: dark)) >= 4.5)
        }
    }

    @Test func labelsOnTheAccentAreReadable() {
        // Theme fills (selected chips, ⌘K row) carry cobalt's `on`; native controls draw white on the deep tint.
        for dark in [false, true] {
            #expect(contrast(T.cobaltOn.resolved(dark: dark), T.cobalt.resolved(dark: dark)) >= 4.5)
            #expect(contrast(IndieRGBA(255, 255, 255), T.cobaltControl.resolved(dark: dark)) >= 4.5)
        }
    }
}
