import Foundation
import IndieTranscripts
import NaturalLanguage

/// Turns a transcript into a `ReaderArticle` the reader template renders like any article:
/// one `<p class="ft-transcript-paragraph">` per paragraph, each led by a tappable timestamp,
/// its words in `<span class="ft-text">` (the part the clean-up swaps, `TranscriptCleanupSession`).
/// `data-start-ms` on both is what the page's player sync (reader_template.html) reads.
enum TranscriptArticleBuilder {
    static func article(from transcript: Transcript, url: URL, videoID: String,
                        title fallbackTitle: String, channel: String?) -> ReaderArticle {
        let paragraphs = TranscriptParagraphs(transcript).paragraphs
        let headings = headings(for: transcript, paragraphs: paragraphs,
                                similarity: TopicSimilarity(lang: transcript.lang)?.callAsFunction)
        let title = [transcript.title, fallbackTitle].compactMap { $0?.trimmed }.first { !$0.isEmpty } ?? "YouTube video"
        let kindNote = transcript.kind == .asr ? "Auto-generated transcript" : "Transcript"
        let byline = [channel?.trimmed, kindNote].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return ReaderArticle(
            title: title,
            byline: byline,
            siteName: "YouTube",
            content: html(for: paragraphs, headings: headings),
            excerpt: String(paragraphs.first?.text.prefix(200) ?? ""),
            url: url,
            youtubeVideoID: videoID
        )
    }

    /// Section headings without a model: the creator's chapters, else breaks at pauses and topic
    /// shifts numbered "Part N" (the on-device model may title those later,
    /// `TranscriptChapterTitler`). A video that is one section gets none.
    static func headings(for transcript: Transcript, paragraphs: [TranscriptParagraph],
                         similarity: ((String, String) -> Double?)?) -> [TranscriptHeading] {
        let headings: [TranscriptHeading]
        if !transcript.chapters.isEmpty {
            headings = TranscriptHeading.merge(starts: [], youtube: transcript.chapters, paragraphs: paragraphs)
        } else {
            let starts = TranscriptSections.starts(paragraphs: paragraphs, similarity: similarity)
            headings = TranscriptHeading.merge(starts: starts, youtube: nil, paragraphs: paragraphs)
        }
        return headings.count >= 2 ? headings : []
    }

    /// A heading is an attribute shown by CSS (`::before`), not page text: saved highlights hold
    /// offsets into the page text, so adding headings must not move them. The chapter list is
    /// drawn by the page from these attributes, outside `#reader-body`.
    static func html(for paragraphs: [TranscriptParagraph], headings: [TranscriptHeading] = []) -> String {
        let byParagraph = Dictionary(headings.map { ($0.paragraph, $0) }, uniquingKeysWith: { first, _ in first })
        return paragraphs.enumerated().map { index, paragraph in
            let ms = paragraph.startMs
            let chapter = byParagraph[index].map {
                " data-chapter=\"\(escapeHTML($0.title))\" data-chapter-source=\"\($0.source.rawValue)\""
            } ?? ""
            return "<p class=\"ft-transcript-paragraph\" data-start-ms=\"\(ms)\"\(chapter)>"
                + "<button type=\"button\" class=\"ft-ts\" data-start-ms=\"\(ms)\">\(timestamp(ms: ms))</button> "
                + "<span class=\"ft-text\">" + escapeHTML(paragraph.text) + "</span></p>"
        }.joined(separator: "\n")
    }

    /// `m:ss`, or `h:mm:ss` from an hour on.
    static func timestamp(ms: Int) -> String {
        let total = max(0, ms) / 1000
        let hours = total / 3600, minutes = (total % 3600) / 60, seconds = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    /// Each paragraph's plain text, read back from `article.content` (current markup, and the
    /// older one without the `ft-text` span that cached articles still hold).
    static func paragraphTexts(fromHTML html: String) -> [String] {
        html.components(separatedBy: "<p class=\"ft-transcript-paragraph\"").dropFirst().map { block in
            var text = block.components(separatedBy: "</button> ").dropFirst().joined(separator: "</button> ")
            if let end = text.range(of: "</p>") { text = String(text[..<end.lowerBound]) }
            text = text.replacingOccurrences(of: "<span class=\"ft-text\">", with: "")
                .replacingOccurrences(of: "</span>", with: "")
            return unescapeHTML(text)
        }
    }

    /// The headings an article was built with, read back from its markup.
    static func headings(fromHTML html: String) -> [TranscriptHeading] {
        html.components(separatedBy: "<p class=\"ft-transcript-paragraph\"").dropFirst().enumerated().compactMap { index, block in
            guard let tagEnd = block.firstIndex(of: ">") else { return nil }
            let tag = String(block[..<tagEnd])
            guard let title = attribute("data-chapter", in: tag) else { return nil }
            let source = attribute("data-chapter-source", in: tag).flatMap(TranscriptHeadingSource.init(rawValue:)) ?? .numbered
            return TranscriptHeading(paragraph: index, title: unescapeHTML(title), source: source)
        }
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let start = tag.range(of: " \(name)=\"") else { return nil }
        let rest = tag[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    static func unescapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    static func escapeHTML(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// How alike two stretches of speech are (0...1), from Apple's on-device sentence embedding.
/// nil when the language has no embedding (then sections break on pauses and length only).
/// Each text's vector is computed once.
final class TopicSimilarity {
    private let embedding: NLEmbedding
    private var vectors: [String: [Double]] = [:]

    init?(lang: String) {
        guard let embedding = NLEmbedding.sentenceEmbedding(for: NLLanguage(rawValue: lang)) else { return nil }
        self.embedding = embedding
    }

    func callAsFunction(_ a: String, _ b: String) -> Double? {
        guard let x = vector(a), let y = vector(b), x.count == y.count else { return nil }
        var dot = 0.0, nx = 0.0, ny = 0.0
        for i in x.indices { dot += x[i] * y[i]; nx += x[i] * x[i]; ny += y[i] * y[i] }
        guard nx > 0, ny > 0 else { return nil }
        return max(0, min(1, dot / (nx.squareRoot() * ny.squareRoot())))
    }

    private func vector(_ text: String) -> [Double]? {
        // The last ~600 characters before a candidate and the first ~600 after are what matter.
        let key = String(text.prefix(600))
        if let cached = vectors[key] { return cached }
        let vector = embedding.vector(for: key)
        vectors[key] = vector
        return vector
    }
}
