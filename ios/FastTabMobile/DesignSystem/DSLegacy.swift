import SwiftUI
import UIKit

// The approved 1.0.0 look, kept only so Release builds (TestFlight / App Store) look unchanged
// while 1.0.0 is in review (switch: Shared/Design/IndieLook.swift). The only file allowed raw
// colors (NoRawColorsTests). Delete it, with the switch, once the shared look ships.
enum DSLegacy {
    static let canvasTop = dynamic(light: (0.988, 0.985, 0.980), dark: (0.045, 0.042, 0.040))
    static let canvasBottom = dynamic(light: (0.955, 0.950, 0.942), dark: (0.0, 0.0, 0.0))
    static let surface = dynamic(light: (1.0, 1.0, 1.0), dark: (0.095, 0.090, 0.086))
    static let surfaceMuted = dynamic(light: (0.890, 0.880, 0.870), dark: (0.135, 0.128, 0.122))
    static let hairline = Color.primary.opacity(0.07)
    static let toastBackground = Color.black.opacity(0.85)
    static let deckTop = Color(red: 0.08, green: 0.10, blue: 0.15)
    static let deckBottom = Color(red: 0.02, green: 0.03, blue: 0.06)
    static let readerPageUIColor = dynamicUIColor(light: (0.980, 0.980, 0.973), dark: (0.078, 0.078, 0.078))
    static let bookmark = dynamic(light: (0.78, 0.53, 0.0), dark: (1.0, 0.80, 0.04))

    static let ringArticle = Color(red: 0.0, green: 0.48, blue: 1.0)
    static let ringToday = Color(red: 0.98, green: 0.27, blue: 0.37)
    static func highlight(_ name: String) -> (Double, Double, Double, Double) {
        switch name {
        case "green": return (92, 222, 138, 0.40)
        case "blue": return (66, 174, 255, 0.40)
        case "pink": return (255, 110, 173, 0.40)
        default: return (255, 235, 59, 0.45)
        }
    }

    static let textTile = Color(uiColor: dynamicUIColor(light: (0.93, 0.94, 0.96), dark: (0.12, 0.13, 0.16)))
    static let redditTile = Color(uiColor: dynamicUIColor(light: (1.00, 0.93, 0.89), dark: (0.20, 0.11, 0.07)))
    static let secondarySystemFill = Color(.secondarySystemFill)

    // 1.0.0 system colors.
    static let accentColor = Color.accentColor
    static let blue = Color.blue
    static let green = Color.green
    static let orange = Color.orange
    static let primary = Color.primary
    static let purple = Color.purple
    static let red = Color.red
    static let secondary = Color.secondary
    static let teal = Color.teal
    static let white = Color.white

    static func dynamic(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(uiColor: dynamicUIColor(light: light, dark: dark))
    }

    static func dynamicUIColor(light: (Double, Double, Double), dark: (Double, Double, Double)) -> UIColor {
        UIColor { trait in
            let c = trait.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1.0)
        }
    }
}
