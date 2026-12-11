@testable import FastTabMobile
import IndieDesignTokens
import SwiftUI
import UIKit
import XCTest

/// The shared Indie look (Debug builds, `IndieLook.isOn`): graphite accent that flips in dark mode,
/// readable text on every surface, soft category pastels. Contrast floor 4.5:1 (WCAG AA body text).
final class DesignSystemLookTests: XCTestCase {
    private func rgb(_ color: Color, dark: Bool) -> (Double, Double, Double) {
        let ui = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Double(r), Double(g), Double(b))
    }

    private func luminance(_ c: (Double, Double, Double)) -> Double {
        func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.0) + 0.7152 * lin(c.1) + 0.0722 * lin(c.2)
    }

    func contrast(_ fg: Color, on bg: Color, dark: Bool) -> Double {
        let a = luminance(rgb(fg, dark: dark)), b = luminance(rgb(bg, dark: dark))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    func testSwitchIsOnInDebugBuilds() {
        XCTAssertTrue(IndieLook.isOn, "Debug builds (and tests) run the shared look; Release keeps 1.0.0")
    }

    func testAccentIsDarkGreyInLightModeAndLightGreyInDarkMode() {
        let light = luminance(rgb(DS.Tint.action, dark: false))
        let dark = luminance(rgb(DS.Tint.action, dark: true))
        XCTAssertLessThan(light, 0.05, "light mode accent should be near-black")
        XCTAssertGreaterThan(dark, 0.7, "dark mode accent should be near-white")
        let (r, g, b) = rgb(DS.Tint.action, dark: false)
        XCTAssertLessThan(max(r, g, b) - min(r, g, b), 0.05, "accent is grey, not a hue")
    }

    func testReadablePairsInBothModes() {
        let pairs: [(String, Color, Color)] = [
            ("label on primary button", DS.Tint.onAction, DS.Tint.action),
            ("accent text on card", DS.Tint.action, DS.Palette.surface),
            ("accent text on canvas", DS.Tint.action, DS.Palette.canvasTop),
            ("primary text on card", DS.Palette.textPrimary, DS.Palette.surface),
            ("secondary text on card", DS.Palette.textSecondary, DS.Palette.surface),
            ("primary text on chip", DS.Palette.textPrimary, DS.Palette.surfaceMuted),
            ("toast text", DS.Palette.toastText, DS.Palette.toastBackground),
            ("primary text on reader page", DS.Palette.textPrimary, DS.Palette.readerPage),
            ("emerging tag", DS.Tint.emerging, DS.Palette.surface),
            ("recent tag", DS.Tint.recent, DS.Palette.surface),
            ("bookmark tag", DS.Tint.bookmark, DS.Palette.surface),
            ("shared tag", DS.Tint.shared, DS.Palette.surface),
            ("destructive", DS.Tint.destructive, DS.Palette.surface),
            ("success", DS.Tint.success, DS.Palette.surface),
            ("warning", DS.Tint.warning, DS.Palette.surface),
        ]
        for dark in [false, true] {
            for (name, fg, bg) in pairs {
                let ratio = contrast(fg, on: bg, dark: dark)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(dark ? "dark" : "light"): \(name) = \(String(format: "%.2f", ratio))")
            }
        }
    }

    func testDecisionsOfTheOwner() {
        XCTAssertFalse(DS.Palette.showsArticleCardOutline, "article card has no outline (owner 2026-12-11)")
        XCTAssertFalse(DS.Palette.deckIsAlwaysDark, "Tab Switcher follows light/dark (owner 2026-12-11)")
        // Flat canvas: no gradient in the shared look.
        XCTAssertEqual(rgb(DS.Palette.canvasTop, dark: false).0, rgb(DS.Palette.canvasBottom, dark: false).0, accuracy: 0.001)
    }

    func testCategoryTintsArePastelsNotSystemHues() {
        // Soft = low saturation compared with the old system purple / teal / blue.
        for tint in [DS.Tint.emerging, DS.Tint.recent, DS.Tint.shared, DS.Tint.bookmark] {
            let (r, g, b) = rgb(tint, dark: false)
            XCTAssertLessThan(max(r, g, b) - min(r, g, b), 0.45, "category tint too saturated")
        }
    }

    // MARK: - Reader (phase 2)

    private func hexContrast(_ a: String, _ b: String) -> Double {
        let x = ReaderResolvedTheme.relativeLuminance(hex: a), y = ReaderResolvedTheme.relativeLuminance(hex: b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    func testReaderPageUsesSharedSurfaceAndInkIsReadable() {
        XCTAssertEqual(ReaderReadingSettings.defaultLightBackgroundHex, IndieTokens.Surface.raised.light.hex)
        XCTAssertEqual(ReaderReadingSettings.defaultDarkBackgroundHex, IndieTokens.Surface.raised.dark.hex)
        for bg in ReaderReadingSettings.lightPresets + ReaderReadingSettings.darkPresets {
            let t = ReaderResolvedTheme.resolve(backgroundHex: bg)
            XCTAssertGreaterThanOrEqual(hexContrast(t.foregroundHex, bg), 7, "body text on \(bg)")
            XCTAssertGreaterThanOrEqual(hexContrast(t.linkHex, bg), 4.5, "link on \(bg)")
            XCTAssertGreaterThanOrEqual(hexContrast(t.mutedHex, bg), 4.5, "muted text on \(bg)")
        }
    }

    func testReadingRingsAreThreeDistinctHuesThatReadOnCardsInBothModes() {
        let rings = [DS.Ring.article, DS.Ring.today, DS.Ring.week]
        for dark in [false, true] {
            var hues: [Double] = []
            for ring in rings {
                XCTAssertGreaterThanOrEqual(contrast(ring, on: DS.Palette.surface, dark: dark), 3, "ring on card (\(dark ? "dark" : "light"))")
                var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                UIColor(ring).resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
                    .getHue(&h, saturation: &s, brightness: &b, alpha: &a)
                hues.append(Double(h) * 360)
            }
            for i in 0..<hues.count { for j in (i + 1)..<hues.count {
                let d = abs(hues[i] - hues[j]), dist = min(d, 360 - d)
                XCTAssertGreaterThan(dist, 60, "rings \(i) and \(j) too close in hue (\(dark ? "dark" : "light"))")
            } }
        }
    }

    func testHighlightMarksUseSharedTints() {
        XCTAssertEqual(HighlightColor.blue.cssRGBA, "rgba(\(IndieTokens.Tag.blueTint.light.red), \(IndieTokens.Tag.blueTint.light.green), \(IndieTokens.Tag.blueTint.light.blue), 0.6)")
    }

    // MARK: - The switch stays out of Release (TestFlight / App Store) — phase 7

    /// INDIE_LOOK may be set only in the project-wide Debug config. A copy under Release, or on a single
    /// target, would ship the new look into TestFlight / App Store builds during the 1.0.0 review.
    func testNewLookFlagIsSetOnlyForDebugBuilds() throws {
        let yml = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("project.yml")
        let lines = try String(contentsOf: yml, encoding: .utf8).components(separatedBy: "\n")
        let uses = lines.indices.filter { lines[$0].contains("INDIE_LOOK") && !lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        XCTAssertEqual(uses.count, 1, "INDIE_LOOK must be set exactly once in project.yml")
        guard let i = uses.first else { return }
        XCTAssertTrue(lines[i].hasPrefix("      SWIFT_ACTIVE_COMPILATION_CONDITIONS:"), "set as a project-level compilation condition")
        XCTAssertEqual(lines[i - 1], "    Debug:", "only under the project-wide Debug config")
        XCTAssertEqual(lines[i - 2], "  configs:")
        XCTAssertEqual(lines[i - 3], "settings:")
    }

    /// The global accent asset (Debug only) must equal the graphite token, and only Debug may name it.
    func testGlobalAccentAssetMatchesGraphiteAndIsDebugOnly() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let asset = ios.appendingPathComponent("FastTabMobile/Assets.xcassets/IndieAccent.colorset/Contents.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: asset)) as? [String: Any]
        let colors = try XCTUnwrap(json?["colors"] as? [[String: Any]])
        func rgb(_ entry: [String: Any]) -> [Int] {
            let c = (entry["color"] as? [String: Any])?["components"] as? [String: String] ?? [:]
            return ["red", "green", "blue"].map { Int(c[$0] ?? "") ?? -1 }
        }
        let light = try XCTUnwrap(colors.first { $0["appearances"] == nil })
        let dark = try XCTUnwrap(colors.first { $0["appearances"] != nil })
        let g = IndieAccent.graphite.default
        XCTAssertEqual(rgb(light), [Int(g.light.red), Int(g.light.green), Int(g.light.blue)])
        XCTAssertEqual(rgb(dark), [Int(g.dark.red), Int(g.dark.green), Int(g.dark.blue)])

        let lines = try String(contentsOf: ios.appendingPathComponent("project.yml"), encoding: .utf8).components(separatedBy: "\n")
        let uses = lines.indices.filter { lines[$0].contains("ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME") }
        XCTAssertEqual(uses.count, 1)
        if let i = uses.first {
            let block = lines[..<i].last { $0.hasSuffix(":") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            XCTAssertEqual(block?.trimmingCharacters(in: .whitespaces), "Debug:", "the graphite global accent is Debug-only")
        }
    }
}
