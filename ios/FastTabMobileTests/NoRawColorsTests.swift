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
    static let scannedFolders = ["FastTabMobile", "FastTabWidgets", "FastTabShare", "FocusMonitor",
                                 "FocusShieldConfig", "FocusShieldAction", "Shared"]

    static let remaining: [String: Int] = [
        "AccountSettingsView.swift": 1,
        "AppStoreDemo.swift": 6,
        "BookmarkBrowserView.swift": 2,
        "BookmarkMovePicker.swift": 2,
        "BookmarkNodeRow.swift": 6,
        "DSTokens.swift": 2,
        "DataFreshnessBanner.swift": 8,
        "DeskQueueView.swift": 11,
        "DeviceListView.swift": 2,
        "EmergingTopicsView.swift": 17,
        "FastTabListTrashView.swift": 1,
        "FaviconModel.swift": 1,
        "FloatingSubTabBar.swift": 5,
        "FocusSettingsView.swift": 3,
        "FocusShieldConfiguration.swift": 1,
        "HighlightGalleryCard.swift": 5,
        "HighlightSnippetRow.swift": 2,
        "HighlightTagEditorSheet.swift": 2,
        "HighlightThreadSheet.swift": 3,
        "HistoryListView.swift": 4,
        "LinkCardSiteViews.swift": 12,
        "LinkLibraryRow.swift": 3,
        "LinkThumbnailContent.swift": 2,
        "MoreView.swift": 4,
        "NaturalVoicePaywallView.swift": 7,
        "NewBookmarkFolderSheet.swift": 2,
        "OnboardingComponents.swift": 4,
        "OnboardingConnectMacStep.swift": 3,
        "OnboardingForkStep.swift": 3,
        "OnboardingHeroConnect.swift": 6,
        "OnboardingHeroDone.swift": 2,
        "OnboardingHeroParts.swift": 3,
        "OnboardingHeroReader.swift": 6,
        "OnboardingHeroReading.swift": 1,
        "OnboardingHeroSend.swift": 5,
        "OnboardingHeroWelcome.swift": 4,
        "OnboardingSaveFirstLinkStep.swift": 2,
        "OnboardingSendToMacStep.swift": 2,
        "OnboardingTryReaderStep.swift": 3,
        "OpenTabsWidget.swift": 2,
        "PendingBookmarkActionStrip.swift": 4,
        "PendingTabCloseStrip.swift": 4,
        "PremiumCard.swift": 4,
        "RandomLinksView.swift": 8,
        "ReadAloudViews.swift": 2,
        "ReaderFindBar.swift": 2,
        "ReaderHighlight.swift": 4,
        "ReaderHighlightBar.swift": 4,
        "ReaderPresentation.swift": 1,
        "ReaderRings.swift": 4,
        "ReaderSettingsSheet.swift": 4,
        "ReaderSummarySheet.swift": 7,
        "ReaderView.swift": 5,
        "ReadingFeedCardView.swift": 4,
        "ReadingFeedView.swift": 7,
        "ReadingRingWidget.swift": 4,
        "ReadingStatsCard.swift": 2,
        "SearchView.swift": 3,
        "SentLinksView.swift": 7,
        "ShareViewController.swift": 1,
        "ShuffleWidget.swift": 2,
        "StatsComponents.swift": 6,
        "SuggestBookmarksView.swift": 10,
        "TabListView.swift": 11,
        "TabSearchMotionArt.swift": 7,
        "TabStatsCard.swift": 2,
        "TranscriptFailureView.swift": 1,
        "UpNextWidget.swift": 1,
        "WidgetComponents.swift": 5,
    ]

    static let colorNames = "red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown|gray|white|black|primary|secondary|accentColor"
    static var patterns: [String] { [
        #"\bColor\.("# + colorNames + #")\b"#,
        #"(foregroundStyle|foregroundColor|tint|background|fill|stroke|strokeBorder|shadow|strikethrough|underline)\((color: )?\.("# + colorNames + #"|tertiary|quaternary)\b"#,
        #"color: \.("# + colorNames + #"|tertiary)\b"#,
        #"case [^:\n]+: \.(red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown|gray)\s*$"#,
        #"\bUIColor\.(system[A-Z]\w*|label|secondaryLabel|tertiaryLabel|white|black|red|orange|yellow|green|blue|purple|gray)\b"#,
        #"Color\((\.sRGB, )?(red|white):|Color\(hex:|UIColor\((red|white|displayP3Red):|#colorLiteral"#,
        // Text sizes come from Dynamic Type styles (DS.Font); SF Symbol sizes from DS.IconSize.
        #"\.font\(\.system\(size: ?[0-9]"#,
        // Radii come from DS.Radius.
        #"cornerRadius: ?[0-9]"#,
    ] }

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

    func testNoNewRawColorsOrSizes() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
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
                let n = Self.hits(in: try String(contentsOf: url, encoding: .utf8), regexes: regexes)
                if n > 0 { counts[name, default: 0] += n }
            }
        }
        XCTAssertGreaterThan(scanned, 100, "source scan found too few files: wrong ios/ path?")
        var over: [String] = []
        var lower: [String] = []
        for (name, n) in counts.sorted(by: { $0.key < $1.key }) {
            let allowed = Self.remaining[name] ?? 0
            if n > allowed { over.append("\(name): \(n) raw colors/sizes, allowed \(allowed)") }
            if n < allowed { lower.append("\(name): now \(n), lower its `remaining` row from \(allowed)") }
        }
        for (name, allowed) in Self.remaining where counts[name] == nil {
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
        ]
        for line in past {
            XCTAssertEqual(Self.hits(in: line, regexes: regexes) > 0, true, "not caught: \(line)")
        }
        XCTAssertEqual(Self.hits(in: ".font(.system(size: DS.IconSize.hero))", regexes: regexes), 0)
        XCTAssertEqual(Self.hits(in: "x = Color(red: 1, green: 0.27, blue: 0) // indie-design: allow", regexes: regexes), 0)
    }
}
