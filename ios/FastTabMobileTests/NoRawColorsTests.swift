import Foundation
import XCTest

/// Colors and sizes come from the DS layer (FastTabMobile/DesignSystem), which maps them onto the shared
/// Indie tokens (skill `indie-design`). This scan keeps raw/system colors, fixed font sizes and numeric
/// corner radii from coming back anywhere in the app, widgets, share extension or Focus extensions.
///
/// It is a ratchet while the move is under way (plan: memory/Projects/fasttab-ios-design-system):
/// `remaining` is each file's leftover count. A file may only go down; a file not listed must be clean.
/// When you clean a file, lower (or delete) its row. Phase 7 ends with `remaining` empty.
/// Exempt: DSLegacy.swift (the 1.0.0 look kept for Release builds), IndieLook.swift, lines marked
/// `indie-design: allow` (third-party brand colors, scrims on photos).
final class NoRawColorsTests: XCTestCase {
    static let exemptFiles: Set<String> = ["DSLegacy.swift", "IndieLook.swift"]
    /// Drawings (onboarding heroes, motion art) are scaled pictures, not text: fixed font sizes and radii are
    /// part of the drawing there. Their colors are still checked.
    static let drawingFolders = ["/Onboarding/Views/Heroes/"]
    static let drawingFiles: Set<String> = ["TabSearchMotionArt.swift"]
    /// The first nine patterns are colors; the rest are sizes.
    static let colorPatternCount = 9
    static let scannedFolders = ["FastTabMobile", "FastTabWidgets", "FastTabShare", "FocusMonitor",
                                 "FocusShieldConfig", "FocusShieldAction", "Shared"]

    static let remaining: [String: Int] = [:]

    static let colorNames = "red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown|gray|white|black|primary|secondary|accentColor"
    static var patterns: [String] { [
        #"\bColor\.("# + colorNames + #")\b"#,
        #"(foregroundStyle|foregroundColor|tint|background|fill|stroke|strokeBorder|shadow|strikethrough|underline)\((color: )?\.("# + colorNames + #"|tertiary|quaternary)\b"#,
        #"color: \.("# + colorNames + #"|tertiary)\b"#,
        #"case [^:\n]+: \.(red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown|gray)\s*$"#,
        #"\bUIColor\.(system[A-Z]\w*|label|secondaryLabel|tertiaryLabel|white|black|red|orange|yellow|green|blue|purple|gray)\b"#,
        #"Color\((\.sRGB, )?(red|white):|Color\(hex:|UIColor\((red|white|displayP3Red):|#colorLiteral"#,
        // Color arrays, UIKit shorthand colors, system fills (missed by the first version of this scan).
        #"\[Color\]\s*=\s*\[\s*\.("# + colorNames + #")\b"#,
        #"(color|Color|BackgroundColor|backgroundColor|tintColor|textColor): \.(system[A-Z]\w*|label|secondaryLabel|tertiaryLabel|white|black)\b"#,
        #"Color\(\.(system|secondarySystem|tertiarySystem|label|secondaryLabel)\w*\)|\.containerBackground\(\.fill"#,
        // Text sizes come from Dynamic Type styles (DS.Font); SF Symbol sizes from DS.IconSize.
        #"\.font\(\.system\(size: ?[0-9]"#,
        // Radii come from DS.Radius.
        #"cornerRadius: ?[0-9]"#,
    ] }

    static func isDrawing(_ url: URL) -> Bool {
        drawingFiles.contains(url.lastPathComponent) || drawingFolders.contains { url.path.contains($0) }
    }

    static func hits(in text: String, regexes: [NSRegularExpression]) -> Int {
        var n = 0
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") || line.contains("indie-design: allow") { continue }
            let range = NSRange(line.startIndex..., in: line)
            n += regexes.filter { $0.firstMatch(in: line, range: range) != nil }.count
        }
        return n
    }

    /// Scans ~300 files: runs off the main thread so it never shows up as a UI stall in the test gate.
    func testNoNewRawColorsOrSizes() async throws {
        let filePath = #filePath
        let (counts, scanned) = try await Task.detached { try Self.scan(filePath: filePath) }.value
        Self.assertWithinBaseline(counts: counts, scanned: scanned)
    }

    static func scan(filePath: String) throws -> ([String: Int], Int) {
        let ios = URL(fileURLWithPath: filePath).deletingLastPathComponent().deletingLastPathComponent()
        let regexes = try Self.patterns.map { try NSRegularExpression(pattern: $0, options: [.anchorsMatchLines]) }
        var counts: [String: Int] = [:]
        var scanned = 0
        for folder in Self.scannedFolders {
            let dir = ios.appendingPathComponent(folder)
            guard let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in files where url.pathExtension == "swift" {
                let name = url.lastPathComponent
                if Self.exemptFiles.contains(name) { continue }
                scanned += 1
                let rules = Self.isDrawing(url) ? Array(regexes.prefix(Self.colorPatternCount)) : regexes
                let n = Self.hits(in: try String(contentsOf: url, encoding: .utf8), regexes: rules)
                if n > 0 { counts[name, default: 0] += n }
            }
        }
        return (counts, scanned)
    }

    static func assertWithinBaseline(counts: [String: Int], scanned: Int) {
        XCTAssertGreaterThan(scanned, 100, "source scan found too few files: wrong ios/ path?")
        var over: [String] = []
        var lower: [String] = []
        for (name, n) in counts.sorted(by: { $0.key < $1.key }) {
            let allowed = remaining[name] ?? 0
            if n > allowed { over.append("\(name): \(n) raw colors/sizes, allowed \(allowed)") }
            if n < allowed { lower.append("\(name): now \(n), lower its `remaining` row from \(allowed)") }
        }
        for (name, allowed) in remaining where counts[name] == nil {
            lower.append("\(name): now clean, delete its `remaining` row (was \(allowed))")
        }
        XCTAssertTrue(over.isEmpty, "Use DS tokens (FastTabMobile/DesignSystem), not raw/system colors, fixed font sizes or numeric radii:\n" + over.joined(separator: "\n"))
        XCTAssertTrue(lower.isEmpty, "Ratchet the baseline down:\n" + lower.joined(separator: "\n"))
    }

    /// The scan must catch the real past uses it replaced.
    func testPatternsCatchPastUses() throws {
        let regexes = try Self.patterns.map { try NSRegularExpression(pattern: $0, options: [.anchorsMatchLines]) }
        let past = [
            "public static let deckTop = Color(red: 0.08, green: 0.10, blue: 0.15)",
            "public static let emerging = Color.purple",
            ".foregroundStyle(.secondary)",
            ".background(isSelected ? Color.primary : DS.Palette.surfaceMuted, in: Capsule())",
            ".font(.system(size: 13, weight: .semibold))",
            "RoundedRectangle(cornerRadius: 10, style: .continuous)",
            "webView.backgroundColor = UIColor.systemBackground",
            "case .stale: .orange",
            "        let palette: [Color] = [.blue, .indigo, .purple, .pink, .orange, .teal, .green, .brown]",
            "primaryButtonBackgroundColor: .systemBlue",
            "title: ShieldConfiguration.Label(text: \"Read first\", color: .label),",
            "colorScheme == .dark ? Color.white.opacity(0.9) : Color(.secondarySystemFill)",
            ".containerBackground(.fill.tertiary, for: .widget)",
        ]
        for line in past {
            XCTAssertEqual(Self.hits(in: line, regexes: regexes) > 0, true, "not caught: \(line)")
        }
        XCTAssertEqual(Self.hits(in: ".font(.system(size: DS.IconSize.hero))", regexes: regexes), 0)
        XCTAssertEqual(Self.hits(in: "x = Color(red: 1, green: 0.27, blue: 0) // indie-design: allow", regexes: regexes), 0)
    }
}
