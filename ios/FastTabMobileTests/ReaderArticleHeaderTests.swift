import XCTest
@testable import FastTabMobile

/// Reader article header: avatar fallback order, byline parsing, minutes to read.
final class ReaderArticleHeaderTests: XCTestCase {
    private let ld = "https://e.com/ld.jpg", meta = "https://e.com/meta.jpg", icon = "https://e.com/icon.png"

    // MARK: Avatar fallback order

    func testAvatarPrefersJSONLDThenMetaThenSiteIcon() {
        XCTAssertEqual(ReaderAuthorAvatar.pick(jsonLDAuthorImage: ld, metaAuthorImage: meta, siteIcon: icon), ld)
        XCTAssertEqual(ReaderAuthorAvatar.pick(jsonLDAuthorImage: nil, metaAuthorImage: meta, siteIcon: icon), meta)
        XCTAssertEqual(ReaderAuthorAvatar.pick(jsonLDAuthorImage: nil, metaAuthorImage: nil, siteIcon: icon), icon)
        XCTAssertNil(ReaderAuthorAvatar.pick(jsonLDAuthorImage: nil, metaAuthorImage: nil, siteIcon: nil))
    }

    func testAvatarSkipsUnusableURLs() {
        XCTAssertEqual(ReaderAuthorAvatar.pick(jsonLDAuthorImage: "", metaAuthorImage: "data:image/png;base64,AA", siteIcon: icon), icon)
        XCTAssertEqual(ReaderAuthorAvatar.pick(jsonLDAuthorImage: "/relative.jpg", metaAuthorImage: nil, siteIcon: icon), icon)
    }

    func testInitialsThenGlyph() {
        XCTAssertEqual(ReaderAuthorAvatar.initials(of: "Satya Nadella"), "SN")
        XCTAssertEqual(ReaderAuthorAvatar.initials(of: "Mary Ann de la Cruz"), "MC")
        XCTAssertEqual(ReaderAuthorAvatar.initials(of: "plato"), "P")
        XCTAssertNil(ReaderAuthorAvatar.initials(of: "  "))
        XCTAssertNil(ReaderAuthorAvatar.initials(of: "123 !!"))
    }

    func testHeaderUsesImageWhenPresentAndInitialsAsFallback() {
        let a = ReaderArticle(title: "T", byline: "Jane Doe", siteName: "Blog", content: "<p>x</p>",
                              url: URL(string: "https://blog.com/a")!, metaAuthorImageURL: meta, siteIconURL: icon)
        let h = ReaderArticleHeader(article: a)
        XCTAssertEqual(h.avatarURL, meta)
        XCTAssertEqual(h.initials, "JD")
        XCTAssertEqual(h.name, "Jane Doe")
        XCTAssertEqual(h.subtitle, "Blog")
    }

    // MARK: Author row

    func testNoAuthorShowsSiteThenHost() {
        let site = ReaderArticleHeader(article: ReaderArticle(title: "T", siteName: "The Verge", content: "",
                                                              url: URL(string: "https://www.theverge.com/x")!))
        XCTAssertEqual(site.name, "The Verge")
        XCTAssertNil(site.subtitle)
        let host = ReaderArticleHeader(article: ReaderArticle(title: "T", content: "", url: URL(string: "https://www.e.com/x")!))
        XCTAssertEqual(host.name, "e.com")
        XCTAssertNil(host.subtitle)
        XCTAssertEqual(host.initials, "E")
    }

    func testBylineParsing() {
        XCTAssertEqual(ReaderArticleHeader.parseByline("By Jane Doe").name, "Jane Doe")
        let x = ReaderArticleHeader.parseByline("Satya Nadella @satyanadella")
        XCTAssertEqual(x.name, "Satya Nadella"); XCTAssertEqual(x.handle, "@satyanadella")
        let tweet = ReaderArticleHeader.parseByline("Jane (@jane) · 2h")
        XCTAssertEqual(tweet.name, "Jane"); XCTAssertEqual(tweet.handle, "@jane")
        XCTAssertEqual(ReaderArticleHeader.parseByline("Channel · Transcript").name, "Channel")
    }

    // MARK: Minutes to read

    func testReadTimeAtLeastOneMinute() {
        XCTAssertEqual(ReaderReadTime.minutes(text: ""), 1)
        XCTAssertEqual(ReaderReadTime.minutes(text: "short"), 1)
    }

    func testReadTimeWordsAt230PerMinute() {
        let words = Array(repeating: "word", count: 2300).joined(separator: " ")
        XCTAssertEqual(ReaderReadTime.minutes(text: words), 10)
        XCTAssertEqual(ReaderReadTime.minutes(html: "<p>" + words + "</p><img src=\"a.jpg\">"), 10)
    }

    func testReadTimeCJKCountsCharacters() {
        let cjk = String(repeating: "漢", count: 2500)
        XCTAssertEqual(ReaderReadTime.minutes(text: cjk), 5)
    }

    func testOldCacheEntriesWithoutAvatarFieldsDecode() throws {
        let json = #"{"title":"T","byline":"","siteName":"","content":"<p>a</p>","excerpt":"","url":"https://e.com","extractedAt":0}"#
        let a = try JSONDecoder().decode(ReaderArticle.self, from: Data(json.utf8))
        XCTAssertNil(a.authorImageURL); XCTAssertNil(a.siteIconURL)
    }
}
