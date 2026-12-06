import Foundation

/// What the Read tab's article card (`ReadingFeedCardView`) shows, decided without SwiftUI so
/// tests can pin it: a hero image that fades into the card, or a title-first card with no image
/// gap; how many title lines; which source and summary lines appear.
struct ArticleCardLayout: Equatable {
    enum Variant: Equatable {
        /// Full-bleed image on top, fading into the card fill; text overlaps the fade.
        case hero
        /// No image: title-first, no empty picture area.
        case textFirst
    }

    let variant: Variant
    /// Favicon + source line ("x.com", "@author · X"); nil hides the line.
    let source: String?
    /// Two-line summary under the title; nil hides it.
    let summary: String?
    let titleLineLimit: Int

    static let summaryLineLimit = 2

    /// - Parameters:
    ///   - hasImage: the preview has a picture.
    ///   - isLoading: the preview is still loading; keeps the hero slot so the card does not jump
    ///     from text-first to hero when the picture arrives.
    ///   - isAccessibilitySize: an accessibility text size; the title gets more lines so it is
    ///     not cut to a few words.
    init(hasImage: Bool, isLoading: Bool, siteSubtitle: String?, domain: String, snippet: String?,
         isAccessibilitySize: Bool) {
        variant = (hasImage || isLoading) ? .hero : .textFirst
        source = Self.oneLine(siteSubtitle) ?? Self.oneLine(domain)
        summary = Self.oneLine(snippet)
        titleLineLimit = isAccessibilitySize ? 6 : 3
    }

    /// Trimmed, newlines collapsed to spaces; nil when nothing is left.
    private static func oneLine(_ text: String?) -> String? {
        guard let text else { return nil }
        let joined = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return joined.isEmpty ? nil : joined
    }
}
