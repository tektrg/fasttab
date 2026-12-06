import XCTest
@testable import FastTabMobile

final class ArticleCardLayoutTests: XCTestCase {
    private func layout(hasImage: Bool = true, isLoading: Bool = false, siteSubtitle: String? = nil,
                        domain: String = "example.com", snippet: String? = "A summary",
                        isAccessibilitySize: Bool = false) -> ArticleCardLayout {
        ArticleCardLayout(hasImage: hasImage, isLoading: isLoading, siteSubtitle: siteSubtitle,
                          domain: domain, snippet: snippet, isAccessibilitySize: isAccessibilitySize)
    }

    func testImageGivesHero() {
        XCTAssertEqual(layout(hasImage: true).variant, .hero)
    }

    func testNoImageGivesTitleFirstWithNoHeroGap() {
        XCTAssertEqual(layout(hasImage: false).variant, .textFirst)
    }

    func testLoadingKeepsHeroSlotSoTheCardDoesNotJump() {
        XCTAssertEqual(layout(hasImage: false, isLoading: true).variant, .hero)
    }

    func testSourcePrefersSiteSubtitleThenDomainThenHidden() {
        XCTAssertEqual(layout(siteSubtitle: "@ann · X").source, "@ann · X")
        XCTAssertEqual(layout(siteSubtitle: "  ").source, "example.com")
        XCTAssertNil(layout(siteSubtitle: nil, domain: "").source)
    }

    func testEmptySummaryIsHiddenAndNewlinesCollapse() {
        XCTAssertNil(layout(snippet: nil).summary)
        XCTAssertNil(layout(snippet: " \n ").summary)
        XCTAssertEqual(layout(snippet: "First line\n\n second").summary, "First line second")
    }

    func testAccessibilitySizesGiveTheTitleMoreLines() {
        XCTAssertEqual(layout().titleLineLimit, 3)
        XCTAssertGreaterThan(layout(isAccessibilitySize: true).titleLineLimit, 3)
    }
}
