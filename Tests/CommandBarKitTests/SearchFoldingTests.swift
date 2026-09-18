import Foundation
import Testing
@testable import CommandBarKit

@Test func searchWordsSplitOnPunctuationAndFoldAccents() async throws {
    #expect(searchWords(in: "acme") == ["acme", "vn"])
    #expect(searchWords(in: "e-commerce") == ["e", "commerce"])
    #expect(searchWords(in: "  Đơn   hàng ") == ["don", "hang"])
    #expect(searchWords(in: "|||").isEmpty)
}

@Test func foldForMatchingStripsPunctuationAccentsAndCaseButKeepsSpaces() async throws {
    #expect(foldForMatching("Realtime E-Commerce | Ops Hub") == "realtime ecommerce  ops hub")
    #expect(foldForMatching("Đơn Hàng") == "don hang")
}

@Test func foldedKeysRequireEveryWordInSomeKey() async throws {
    let keys = [foldForMatching("Realtime e-commerce order"), foldForMatching("opshub.acme")]

    #expect(foldedKeys(keys, containAllWordsOf: searchWords(in: "real time acme")))
    #expect(!foldedKeys(keys, containAllWordsOf: searchWords(in: "real time invoice")))
    #expect(foldedKeys(keys, containAllWordsOf: []))
}
