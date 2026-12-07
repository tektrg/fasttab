import Foundation

/// What the reader's article header shows above the title: author row (avatar + name + handle or
/// site) and the "N min read" line. Pure: built from `ReaderArticle` only, tested in
/// `ReaderArticleHeaderTests`. The page (`reader_template.html`) renders it.
struct ReaderArticleHeader: Equatable, Encodable {
    /// Bold first line: the author, or the site when the page names no author. Empty = no row.
    let name: String
    /// Secondary line under the name: handle, else site name / host. Nil when it would repeat `name`.
    let subtitle: String?
    /// The one avatar image to load (first usable URL in `ReaderAuthorAvatar.order`), nil = none.
    let avatarURL: String?
    /// Shown when there is no image or it fails to load; nil = generic person glyph.
    let initials: String?
    let minutesToRead: Int

    init(article: ReaderArticle) {
        let host = article.url.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
        let site = article.siteName.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = Self.parseByline(article.byline)
        let siteLabel = site.isEmpty ? host : site
        let name = parsed.name.isEmpty ? siteLabel : parsed.name
        let sub = parsed.handle ?? siteLabel
        self.name = name
        self.subtitle = (sub.isEmpty || sub.caseInsensitiveCompare(name) == .orderedSame) ? nil : sub
        self.avatarURL = ReaderAuthorAvatar.pick(
            jsonLDAuthorImage: article.authorImageURL, metaAuthorImage: article.metaAuthorImageURL, siteIcon: article.siteIconURL)
        self.initials = ReaderAuthorAvatar.initials(of: name)
        self.minutesToRead = ReaderReadTime.minutes(html: article.content)
    }

    /// "By Jane Doe" → Jane Doe; "Jane Doe @jane" / "Jane Doe (@jane) · 2h" → Jane Doe + @jane;
    /// "Channel · Transcript" → Channel.
    static func parseByline(_ raw: String) -> (name: String, handle: String?) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("by ") { s = String(s.dropFirst(3)) }
        var handle: String?
        if let r = s.range(of: #"\(?@[A-Za-z0-9_\.]+\)?"#, options: .regularExpression) {
            handle = String(s[r]).trimmingCharacters(in: CharacterSet(charactersIn: "()"))
            s = String(s[..<r.lowerBound])
        }
        if let dot = s.range(of: " · ") { s = String(s[..<dot.lowerBound]) }
        return (s.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",|-"))), handle)
    }
}

/// Avatar fallback order: JSON-LD `author.image` → meta author image → site icon → initials → glyph.
/// Only URLs the page already carried; no guessing.
enum ReaderAuthorAvatar {
    static func pick(jsonLDAuthorImage: String?, metaAuthorImage: String?, siteIcon: String?) -> String? {
        [jsonLDAuthorImage, metaAuthorImage, siteIcon].lazy.compactMap { $0 }.first(where: isUsable)
    }

    static func isUsable(_ s: String) -> Bool {
        guard let u = URL(string: s.trimmingCharacters(in: .whitespaces)), let scheme = u.scheme?.lowercased()
        else { return false }
        return (scheme == "https" || scheme == "http") && u.host() != nil
    }

    /// Up to two initials from the first and last word that start with a letter; nil = use the glyph.
    static func initials(of name: String) -> String? {
        let words = name.split(whereSeparator: { $0.isWhitespace })
            .compactMap { w in w.first(where: { $0.isLetter }) }
        guard let first = words.first else { return nil }
        let picked = words.count > 1 ? [first, words[words.count - 1]] : [first]
        return String(picked).uppercased()
    }
}

/// Minutes to read: ~230 words/min for spaced scripts, ~500 characters/min for CJK. At least 1.
enum ReaderReadTime {
    static let wordsPerMinute = 230.0
    static let cjkCharsPerMinute = 500.0

    static func minutes(html: String) -> Int {
        let text = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "&[a-zA-Z#0-9]+;", with: " ", options: .regularExpression)
        return minutes(text: text)
    }

    static func minutes(text: String) -> Int {
        var cjk = 0
        var words = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            if isCJK(scalar) {
                cjk += 1; inWord = false
            } else if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                inWord = false
            } else if !inWord {
                words += 1; inWord = true
            }
        }
        let total = Double(words) / wordsPerMinute + Double(cjk) / cjkCharsPerMinute
        return max(1, Int(total.rounded()))
    }

    static func isCJK(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF: return true
        default: return false
        }
    }
}
