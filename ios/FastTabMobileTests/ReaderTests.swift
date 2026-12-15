import XCTest
import CryptoKit
import WebKit
@testable import FastTabMobile

@MainActor
final class ReaderTests: XCTestCase {

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: "FastTabMobile.readerReadingProgressV1")
        UserDefaults.standard.removeObject(forKey: "FastTabMobile.readerHighlightsV1")
        UserDefaults.standard.removeObject(forKey: "FastTabMobile.lastOpenedReadingHistoryV1")
        UserDefaults.standard.removeObject(forKey: "FastTabMobile.readerArticleCacheIndexV1")
        ReaderArticleCache.shared.clear()
        LastOpenedStore.shared.clear()
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "FastTabMobile.readerReadingProgressV1")
        UserDefaults.standard.removeObject(forKey: "FastTabMobile.readerHighlightsV1")
        UserDefaults.standard.removeObject(forKey: "FastTabMobile.lastOpenedReadingHistoryV1")
        UserDefaults.standard.removeObject(forKey: "FastTabMobile.readerArticleCacheIndexV1")
        ReaderArticleCache.shared.clear()
        LastOpenedStore.shared.clear()
        super.tearDown()
    }

    func testReadingProgressClampingAndPersistence() {
        let store = ReaderReadingProgress.shared
        let testURL = URL(string: "https://example.com/article1")!

        store.set(progress: 0.45, for: testURL)
        XCTAssertEqual(store.progress(for: testURL), 0.45, accuracy: 0.001)

        store.set(progress: -0.5, for: testURL)
        XCTAssertEqual(store.progress(for: testURL), 0.0, accuracy: 0.001)

        store.set(progress: 1.5, for: testURL)
        XCTAssertEqual(store.progress(for: testURL), 1.0, accuracy: 0.001)
    }

    func testHighlightStoreAddAndRemove() {
        let store = ReaderHighlightStore.shared
        let url = URL(string: "https://example.com/test-article")!

        XCTAssertTrue(store.highlights(for: url).isEmpty)

        let h1 = ReaderHighlight(
            id: "hl-1",
            urlKey: "https://example.com/test-article",
            selectedText: "Hello world",
            color: .yellow,
            serializedRange: "{\"start\":0,\"len\":11}"
        )
        store.add(h1)

        let loaded = store.highlights(for: url)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.id, "hl-1")
        XCTAssertEqual(loaded.first?.selectedText, "Hello world")
        XCTAssertEqual(loaded.first?.color, .yellow)

        store.remove(id: "hl-1", url: url)
        XCTAssertTrue(store.highlights(for: url).isEmpty)
    }

    func testHighlightStoreRemoveAll() {
        let store = ReaderHighlightStore.shared
        let url = URL(string: "https://example.com/multi")!

        let h1 = ReaderHighlight(
            id: "h1",
            urlKey: "https://example.com/multi",
            selectedText: "One",
            color: .green,
            serializedRange: "{\"start\":0,\"len\":3}"
        )
        let h2 = ReaderHighlight(
            id: "h2",
            urlKey: "https://example.com/multi",
            selectedText: "Two",
            color: .pink,
            serializedRange: "{\"start\":10,\"len\":3}"
        )
        store.add(h1)
        store.add(h2)
        XCTAssertEqual(store.highlights(for: url).count, 2)

        store.removeAll(for: url)
        XCTAssertTrue(store.highlights(for: url).isEmpty)
    }

    /// Highlights saved before `tags` existed must still load: a decode failure would wipe
    /// every highlight on the next save.
    func testHighlightDecodesOldJSONWithoutTags() throws {
        let oldJSON = Data("""
        {"https://example.com/old": [{
            "id": "old-1", "urlKey": "https://example.com/old", "selectedText": "Old text",
            "color": "blue", "serializedRange": "{}", "createdAt": 700000000,
            "title": "Old article", "urlString": "https://example.com/old"
        }]}
        """.utf8)
        let decoded = try JSONDecoder().decode([String: [ReaderHighlight]].self, from: oldJSON)
        let highlight = try XCTUnwrap(decoded["https://example.com/old"]?.first)
        XCTAssertEqual(highlight.id, "old-1")
        XCTAssertEqual(highlight.title, "Old article")
        XCTAssertEqual(highlight.tags, [])
    }

    func testHighlightTagsRoundTripThroughStoreAndDisk() throws {
        let store = ReaderHighlightStore.shared
        let url = URL(string: "https://example.com/tagged")!
        let highlight = ReaderHighlight(
            id: "tag-1", urlKey: "https://example.com/tagged", selectedText: "Tagged",
            color: .yellow, serializedRange: "{}"
        )
        store.add(highlight)

        // Tidied, de-duplicated ignoring case, invalid names dropped.
        store.setTags(["work / work", "Work/WORK", "reading", "!!!"], for: highlight)
        XCTAssertEqual(store.highlights(for: url).first?.tags, ["work/work", "reading"])
        XCTAssertEqual(store.highlights(for: url).first?.selectedText, "Tagged")

        let saved = try XCTUnwrap(UserDefaults.standard.data(forKey: "FastTabMobile.readerHighlightsV1"))
        let decoded = try JSONDecoder().decode([String: [ReaderHighlight]].self, from: saved)
        XCTAssertEqual(decoded["https://example.com/tagged"]?.first?.tags, ["work/work", "reading"])

        store.setTags([], for: highlight)
        XCTAssertEqual(store.highlights(for: url).first?.tags, [])
        store.removeAll(for: url)
    }

    func testHostOnlyTitleIsTreatedAsPlaceholder() {
        let url = URL(string: "https://x.com/someone/status/123")!
        for placeholder in ["", "  ", "x.com", "X.com", "www.x.com", "https://x.com/someone/status/123"] {
            XCTAssertTrue(ReaderHighlightTitleResolver.isPlaceholder(placeholder, for: url), placeholder)
        }
        XCTAssertFalse(ReaderHighlightTitleResolver.isPlaceholder("Agents work best when the loop is short", for: url))
        XCTAssertFalse(ReaderHighlightTitleResolver.isPlaceholder("X", for: url))
    }

    func testLastOpenedStorePreservesReadingProgressOnReopen() {
        let store = LastOpenedStore.shared
        let url = URL(string: "https://example.com/preserve")!

        store.recordOpened(url: url, title: "Test Article")
        XCTAssertEqual(store.items.first?.url, "https://example.com/preserve")
        XCTAssertEqual(store.items.first?.readingProgress, 0.0)

        store.updateProgress(url: url, progress: 0.68)
        XCTAssertEqual(store.items.first?.readingProgress, 0.68)

        store.recordOpened(url: url, title: "Test Article Updated")
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(store.items.first?.readingProgress, 0.68)
        XCTAssertEqual(store.items.first?.title, "Test Article Updated")
    }

    func testReaderArticleValidation() {
        let valid = ReaderArticle(
            title: "Swift Concurrency",
            byline: "Apple",
            siteName: "developer.apple.com",
            content: "<p>Swift is modern.</p>",
            excerpt: "Swift is modern.",
            url: URL(string: "https://developer.apple.com/swift")!,
            extractedAt: Date()
        )
        XCTAssertFalse(valid.isEmpty)

        let empty = ReaderArticle(
            title: "",
            byline: "",
            siteName: "",
            content: "   \n\t  ",
            excerpt: "",
            url: URL(string: "https://example.com")!,
            extractedAt: Date()
        )
        XCTAssertTrue(empty.isEmpty)
    }

    func testHighlightColorProperties() {
        XCTAssertEqual(HighlightColor.yellow.label, "Yellow")
        XCTAssertEqual(HighlightColor.green.label, "Green")
        XCTAssertEqual(HighlightColor.blue.label, "Blue")
        XCTAssertEqual(HighlightColor.pink.label, "Pink")
        XCTAssertTrue(HighlightColor.yellow.cssRGBA.contains("rgba"))
    }

    func testHighlightWithQuotesAndEmojis() {
        let store = ReaderHighlightStore.shared
        let url = URL(string: "https://example.com/quotes-test")!

        let textWithQuotes = "She said: \"It's amazing!\" 🚀 & \\backslash\\"
        let rangeJSON = "{\"text\":\"\(textWithQuotes.replacingOccurrences(of: "\"", with: "\\\""))\",\"start\":12,\"len\":35}"

        let h = ReaderHighlight(
            id: "hl-quote-1",
            urlKey: "https://example.com/quotes-test",
            selectedText: textWithQuotes,
            color: .blue,
            serializedRange: rangeJSON
        )

        store.add(h)
        let loaded = store.highlights(for: url)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.selectedText, textWithQuotes)
        XCTAssertEqual(loaded.first?.serializedRange, rangeJSON)

        // Verify JSON encoding of payload doesn't crash or corrupt
        let payload: [String: String] = [
            "id": h.id,
            "range": h.serializedRange,
            "color": h.color.cssRGBA
        ]
        let data = try? JSONEncoder().encode(payload)
        XCTAssertNotNil(data)
        if let data, let jsonStr = String(data: data, encoding: .utf8) {
            XCTAssertTrue(jsonStr.contains("hl-quote-1"))
            // Verify round-trip decoding
            let decoded = try? JSONDecoder().decode([String: String].self, from: data)
            XCTAssertEqual(decoded?["range"], rangeJSON)
        }
    }

    func testAllHighlightsNewestFirst() {
        let store = ReaderHighlightStore.shared
        let urlA = URL(string: "https://example.com/article-a")!
        let urlB = URL(string: "https://example.com/article-b")!

        let oldest = ReaderHighlight(
            id: "oldest", urlKey: urlA.readerCanonicalKey, selectedText: "Oldest",
            color: .yellow, serializedRange: "{}", createdAt: Date(timeIntervalSince1970: 100)
        )
        let middle = ReaderHighlight(
            id: "middle", urlKey: urlB.readerCanonicalKey, selectedText: "Middle",
            color: .green, serializedRange: "{}", createdAt: Date(timeIntervalSince1970: 200)
        )
        let newest = ReaderHighlight(
            id: "newest", urlKey: urlA.readerCanonicalKey, selectedText: "Newest",
            color: .blue, serializedRange: "{}", createdAt: Date(timeIntervalSince1970: 300)
        )
        // Insert out of chronological order to prove the store sorts, not just preserves insertion order.
        store.add(middle)
        store.add(oldest)
        store.add(newest)
        defer {
            store.remove(id: "oldest", url: urlA)
            store.remove(id: "middle", url: urlB)
            store.remove(id: "newest", url: urlA)
        }

        // Filter to just this test's ids: the store is a shared singleton, so other tests'
        // highlights may also be present.
        let ours: Set<String> = ["oldest", "middle", "newest"]
        let ordered = store.allHighlightsNewestFirst().filter { ours.contains($0.id) }
        XCTAssertEqual(ordered.map(\.id), ["newest", "middle", "oldest"])
    }

    func testHighlightTitleResolverFallbackChain() {
        let url = URL(string: "https://fallback-example.com/article")!

        // 1. Title stored on the highlight itself wins.
        let withTitle = ReaderHighlight(
            urlKey: url.readerCanonicalKey, selectedText: "text", color: .yellow,
            serializedRange: "{}", title: "Stored Title", urlString: url.absoluteString
        )
        XCTAssertEqual(ReaderHighlightTitleResolver.resolve(for: withTitle), "Stored Title")

        // 2. No stored title, no cache/last-opened entry: falls back to the URL host.
        let withoutTitle = ReaderHighlight(
            urlKey: url.readerCanonicalKey, selectedText: "text", color: .yellow,
            serializedRange: "{}", title: nil, urlString: url.absoluteString
        )
        XCTAssertEqual(ReaderHighlightTitleResolver.resolve(for: withoutTitle), "fallback-example.com")

        // 3. No stored title, but Last Opened has a title for this URL.
        LastOpenedStore.shared.recordOpened(url: url, title: "Last Opened Title")
        XCTAssertEqual(ReaderHighlightTitleResolver.resolve(for: withoutTitle), "Last Opened Title")
    }

    func testReaderHighlightDecodesOldJSONWithoutTitleOrURLString() throws {
        // Pre-existing stored data never had `title`/`urlString` keys.
        let oldJSON = """
        {
            "id": "legacy-1",
            "urlKey": "https://example.com/legacy",
            "selectedText": "Legacy highlight",
            "color": "yellow",
            "serializedRange": "{\\"start\\":0,\\"len\\":5}",
            "createdAt": 700000000.0
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(ReaderHighlight.self, from: oldJSON)
        XCTAssertEqual(decoded.id, "legacy-1")
        XCTAssertEqual(decoded.selectedText, "Legacy highlight")
        XCTAssertNil(decoded.title)
        XCTAssertNil(decoded.urlString)
        // articleURL falls back to the canonical urlKey when urlString is absent.
        XCTAssertEqual(decoded.articleURL?.absoluteString, "https://example.com/legacy")
    }

    func testCommitHighlightCapturesTitleAndURL() {
        let url = URL(string: "https://example.com/commit-test")!
        let vm = ReaderViewModel(url: url, title: "Commit Test Title", statsRecorder: .isolatedForTests())

        vm.commitHighlight(selectedText: "Selected", serializedRange: "{\"start\":0,\"len\":8}", color: .pink)
        defer { ReaderHighlightStore.shared.removeAll(for: url) }

        let saved = ReaderHighlightStore.shared.highlights(for: url)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.title, "Commit Test Title")
        XCTAssertEqual(saved.first?.urlString, url.absoluteString)
    }

    func testFocusHighlightIDPropagatesFromNavigationItemToViewModel() {
        let url = URL(string: "https://example.com/focus-test")!
        let navItem = ReaderNavigationItem(url: url, title: "Focus Test", focusHighlightID: "hl-focus-1")
        XCTAssertEqual(navItem.focusHighlightID, "hl-focus-1")

        let vm = ReaderViewModel(url: navItem.url, title: navItem.title, focusHighlightID: navItem.focusHighlightID, statsRecorder: .isolatedForTests())
        XCTAssertEqual(vm.focusHighlightID, "hl-focus-1")

        // Default (no highlight requested) stays nil, so normal scroll restoration still applies.
        let defaultVM = ReaderViewModel(url: url, title: "Focus Test", statsRecorder: .isolatedForTests())
        XCTAssertNil(defaultVM.focusHighlightID)
    }

    func testViewModelIsFailedHelper() {
        let vm = ReaderViewModel(url: URL(string: "https://example.com")!, title: "Test", statsRecorder: .isolatedForTests())
        XCTAssertFalse(vm.isFailed)

        struct DummyError: Error {}
        vm.loadState = .failed(DummyError())
        XCTAssertTrue(vm.isFailed)

        vm.loadState = .loaded(ReaderArticle(
            title: "Test",
            byline: "",
            siteName: "",
            content: "<p>Content</p>",
            excerpt: "",
            url: URL(string: "https://example.com")!,
            extractedAt: Date()
        ))
        XCTAssertFalse(vm.isFailed)
    }

    func testReaderArticleCacheSaveAndRetrieve() {
        let cache = ReaderArticleCache.shared
        let url = URL(string: "https://example.com/cached-article")!

        XCTAssertFalse(cache.hasCachedArticle(for: url))
        XCTAssertNil(cache.article(for: url))

        let article = ReaderArticle(
            title: "Cached Title",
            byline: "Author",
            siteName: "Example",
            content: "<p>Cached article content</p>",
            excerpt: "Cached excerpt",
            url: url,
            extractedAt: Date()
        )

        cache.save(article)

        XCTAssertTrue(cache.hasCachedArticle(for: url))
        let retrieved = cache.article(for: url)
        XCTAssertNotNil(retrieved)
        XCTAssertEqual(retrieved?.title, "Cached Title")
        XCTAssertEqual(retrieved?.content, "<p>Cached article content</p>")
        XCTAssertEqual(retrieved?.url, url)

        cache.remove(for: url)
        XCTAssertFalse(cache.hasCachedArticle(for: url))
        XCTAssertNil(cache.article(for: url))
    }

    func testReaderArticleCacheDiskPersistence() {
        let url = URL(string: "https://example.com/disk-article")!
        let article = ReaderArticle(
            title: "Disk Title",
            content: "<p>Disk content</p>",
            url: url
        )

        let cache1 = ReaderArticleCache.shared
        cache1.save(article)

        // Create a separate instance pointing to same file storage to verify disk read
        let cache2 = ReaderArticleCache()
        let retrieved = cache2.article(for: url)
        XCTAssertNotNil(retrieved)
        XCTAssertEqual(retrieved?.title, "Disk Title")
        XCTAssertEqual(retrieved?.content, "<p>Disk content</p>")
    }

    func testViewModelLoadsFromCacheInstantly() {
        let url = URL(string: "https://example.com/instant-load")!
        let article = ReaderArticle(
            title: "Instant Title",
            content: "<p>Instant Content</p>",
            url: url
        )
        ReaderArticleCache.shared.save(article)

        let vm = ReaderViewModel(url: url, title: "Initial Title", statsRecorder: .isolatedForTests())
        XCTAssertEqual(vm.loadState, .idle)

        // On appear / loadInitialState, article is immediately restored without extraction
        vm.loadInitialState()

        if case .loaded(let loadedArticle) = vm.loadState {
            XCTAssertEqual(loadedArticle.title, "Instant Title")
            XCTAssertEqual(loadedArticle.content, "<p>Instant Content</p>")
        } else {
            XCTFail("Expected ViewModel to transition to .loaded immediately from cache")
        }
    }

    private func tempCacheDir() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ReaderCacheTests-\(UUID().uuidString)")
    }

    private func article(_ n: Int, body: String? = nil) -> ReaderArticle {
        ReaderArticle(title: "Article \(n)", content: body ?? "<p>Content \(n)</p>",
                      url: URL(string: "https://example.com/article-\(n)")!)
    }

    func testReaderArticleCacheSizeCapEvictsLeastRecentlyOpened() {
        let dir = tempCacheDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let body = String(repeating: "x", count: 1_000)
        // Each entry is ~1.2 KB of JSON; the cap holds about three.
        let cache = ReaderArticleCache(directory: dir, maxBytes: 4_000)
        for i in 1...3 { cache.save(article(i, body: body)) }
        _ = cache.article(for: article(1).url)               // 1 is now the freshest
        cache.clearMemoryTier()
        cache.save(article(4, body: body))                    // over the cap: 2 is the oldest
        XCTAssertNil(cache.article(for: article(2).url))
        XCTAssertNotNil(cache.article(for: article(1).url))
        XCTAssertNotNil(cache.article(for: article(4).url))
    }

    func testReaderArticleCacheOpensAfterRelaunchAndExpiresAfter30DaysUnused() {
        let dir = tempCacheDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        final class Clock: @unchecked Sendable { var now = Date() }
        let clock = Clock()
        let first = ReaderArticleCache(directory: dir, clock: { clock.now })
        first.save(article(1))
        clock.now.addTimeInterval(29 * 86_400)
        let relaunched = ReaderArticleCache(directory: dir, clock: { clock.now })   // fresh memory tier
        XCTAssertEqual(relaunched.article(for: article(1).url)?.title, "Article 1")  // restarts the clock
        clock.now.addTimeInterval(29 * 86_400)
        XCTAssertNotNil(ReaderArticleCache(directory: dir, clock: { clock.now }).article(for: article(1).url))
        clock.now.addTimeInterval(31 * 86_400)
        XCTAssertNil(ReaderArticleCache(directory: dir, clock: { clock.now }).article(for: article(1).url))
    }

    func testReaderArticleCacheSaveReportsWhetherThePageChanged() {
        let dir = tempCacheDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = ReaderArticleCache(directory: dir)
        let url = article(1).url
        XCTAssertTrue(cache.save(ReaderArticle(title: "T", content: "<p>a</p>", url: url, extractedAt: Date(timeIntervalSince1970: 1))))
        XCTAssertFalse(cache.save(ReaderArticle(title: "T", content: "<p>a</p>", url: url, extractedAt: Date(timeIntervalSince1970: 2))))
        XCTAssertTrue(cache.save(ReaderArticle(title: "T", content: "<p>b</p>", url: url)))
    }

    func testQuietRefreshNeverReplacesAnArticleWithAMuchShorterOne() {
        let old = article(1, body: String(repeating: "x", count: 1_000))
        XCTAssertTrue(ReaderArticleCache.shouldAcceptRefresh(old: old, new: article(1, body: String(repeating: "y", count: 900))))
        XCTAssertFalse(ReaderArticleCache.shouldAcceptRefresh(old: old, new: article(1, body: "<p>Subscribe to read</p>")))
        XCTAssertFalse(ReaderArticleCache.shouldAcceptRefresh(old: old, new: article(1, body: "  ")))
    }

    func testArticleOlderThanADayAsksForQuietRefresh() {
        let cache = ReaderArticleCache(directory: tempCacheDir())
        let fresh = ReaderArticle(title: "T", content: "<p>a</p>", url: article(1).url)
        let stale = ReaderArticle(title: "T", content: "<p>a</p>", url: article(1).url,
                                  extractedAt: Date().addingTimeInterval(-2 * 86_400))
        XCTAssertFalse(cache.needsRefresh(fresh))
        XCTAssertTrue(cache.needsRefresh(stale))
    }

    func testReaderArticleCacheEmptyArticleNotSaved() {
        let cache = ReaderArticleCache.shared
        let url = URL(string: "https://example.com/empty-article")!

        let emptyArticle = ReaderArticle(
            title: "Empty Article",
            content: "   \n\t  ",
            url: url
        )
        cache.save(emptyArticle)

        XCTAssertFalse(cache.hasCachedArticle(for: url))
        XCTAssertNil(cache.article(for: url))
    }

    func testReaderArticleCacheCorruptedFileRecovery() {
        let cache = ReaderArticleCache.shared
        let url = URL(string: "https://example.com/corrupt-test")!

        let article = ReaderArticle(
            title: "Original",
            content: "<p>Original</p>",
            url: url
        )
        cache.save(article)
        XCTAssertTrue(cache.hasCachedArticle(for: url))

        // Directly overwrite the stored payload with corrupted data (same folder the shared cache uses)
        let dirURL = ReaderArticleCache.defaultDirectory
        for file in (try? FileManager.default.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil)) ?? []
        where file.pathExtension == "payload" {
            try? Data("CORRUPTED_NON_JSON_DATA".utf8).write(to: file)
        }

        // A new cache instance checking this URL should gracefully return nil and remove corrupted file
        let freshCache = ReaderArticleCache()
        let result = freshCache.article(for: url)
        XCTAssertNil(result)
        XCTAssertFalse(freshCache.hasCachedArticle(for: url))
    }

    func testReaderCanonicalKeyNormalizesFragmentsAndTrackingParams() {
        let base = URL(string: "https://example.com/article")!
        let withAnchor = URL(string: "https://example.com/article#section-2")!
        let withTracking = URL(string: "https://example.com/article?utm_source=newsletter&utm_medium=email&utm_campaign=daily")!
        let withAnchorAndTracking = URL(string: "https://example.com/article?utm_source=twitter#top")!
        let mixedCasing = URL(string: "HTTPS://Example.COM/article")!

        XCTAssertEqual(base.readerCanonicalKey, "https://example.com/article")
        XCTAssertEqual(withAnchor.readerCanonicalKey, "https://example.com/article")
        XCTAssertEqual(withTracking.readerCanonicalKey, "https://example.com/article")
        XCTAssertEqual(withAnchorAndTracking.readerCanonicalKey, "https://example.com/article")
        XCTAssertEqual(mixedCasing.readerCanonicalKey, "https://example.com/article")

        // Legitimate non-tracking query parameters are preserved and sorted
        let queryA = URL(string: "https://example.com/post?id=123&page=2")!
        let queryB = URL(string: "https://example.com/post?page=2&id=123")!
        XCTAssertEqual(queryA.readerCanonicalKey, queryB.readerCanonicalKey)
        XCTAssertEqual(queryA.readerCanonicalKey, "https://example.com/post?id=123&page=2")
    }

    func testReaderArticleCacheAnchorAndTrackingNormalizationHit() {
        let cache = ReaderArticleCache.shared
        let urlWithAnchor = URL(string: "https://example.com/anchor-story#intro")!
        let cleanURL = URL(string: "https://example.com/anchor-story")!
        let urlWithTracking = URL(string: "https://example.com/anchor-story?utm_source=feed&ref=rss#comments")!

        let article = ReaderArticle(
            title: "Anchor Story",
            content: "<p>Content with anchor</p>",
            url: urlWithAnchor
        )
        cache.save(article)

        // Clean URL should hit cache
        XCTAssertTrue(cache.hasCachedArticle(for: cleanURL))
        let hitClean = cache.article(for: cleanURL)
        XCTAssertNotNil(hitClean)
        XCTAssertEqual(hitClean?.title, "Anchor Story")

        // URL with tracking and different fragment should hit cache
        XCTAssertTrue(cache.hasCachedArticle(for: urlWithTracking))
        let hitTracking = cache.article(for: urlWithTracking)
        XCTAssertNotNil(hitTracking)
        XCTAssertEqual(hitTracking?.title, "Anchor Story")
    }

    func testReaderArticleCacheMemoryPressureEviction() {
        let cache = ReaderArticleCache.shared
        let url = URL(string: "https://example.com/memory-pressure-test")!
        let article = ReaderArticle(
            title: "Memory Pressure Title",
            content: "<p>Memory pressure content</p>",
            url: url
        )
        cache.save(article)

        // Evict in-memory tier (as when UIApplication.didReceiveMemoryWarningNotification fires)
        cache.clearMemoryTier()

        // Disk tier remains intact and seamlessly restores article
        XCTAssertTrue(cache.hasCachedArticle(for: url))
        let reloaded = cache.article(for: url)
        XCTAssertNotNil(reloaded)
        XCTAssertEqual(reloaded?.title, "Memory Pressure Title")
    }

    func testNormalCacheMissWritesNothingToDisk() {
        let dir = tempCacheDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = ReaderArticleCache(directory: dir)
        XCTAssertNil(cache.article(for: URL(string: "https://example.com/never-cached-article")!))
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.count ?? 0, 0)
    }

    func testViewModelInstantLoadFromCacheInLoadInitialState() {
        let url = URL(string: "https://example.com/frame-zero-test")!
        let article = ReaderArticle(
            title: "Frame Zero Title",
            content: "<p>Frame Zero Content</p>",
            url: url
        )
        ReaderArticleCache.shared.save(article)
        ReaderReadingProgress.shared.set(progress: 0.72, for: url)

        let vm = ReaderViewModel(url: url, title: "Initial Title", statsRecorder: .isolatedForTests())
        XCTAssertEqual(vm.loadState, .idle)

        vm.loadInitialState()
        if case .loaded(let loaded) = vm.loadState {
            XCTAssertEqual(loaded.title, "Frame Zero Title")
        } else {
            XCTFail("ViewModel should have .loaded state immediately from cache in loadInitialState")
        }
        XCTAssertEqual(vm.scrollProgress, 0.72, accuracy: 0.001)
    }

    /// A finished article opens at the top (not on its last screen), and just opening it
    /// leaves the saved "finished" progress alone.
    func testViewModelFinishedArticleOpensAtTopWithoutRewritingProgress() {
        let url = URL(string: "https://example.com/finished-open-test")!
        ReaderReadingProgress.shared.set(progress: 1, for: url)
        let vm = ReaderViewModel(url: url, title: "Finished", statsRecorder: .isolatedForTests())
        vm.loadInitialState()
        XCTAssertEqual(vm.scrollProgress, 0)
        vm.flushPendingProgress()
        XCTAssertEqual(ReaderReadingProgress.shared.progress(for: url), 1)
    }

    func testViewModelUpdateScrollProgressImmediateAtTheEndFlushesToStores() {
        let url = URL(string: "https://example.com/immediate-flush")!
        let vm = ReaderViewModel(url: url, title: "Immediate Flush Test", statsRecorder: .isolatedForTests())
        LastOpenedStore.shared.recordOpened(url: url, title: "Immediate Flush Test")

        // A finished gesture mid-article now coalesces like scrolling (see PerformancePublishTests);
        // reaching the end still writes at once.
        vm.updateScrollProgress(1, immediate: true)

        XCTAssertEqual(vm.scrollProgress, 1, accuracy: 0.001)
        XCTAssertEqual(ReaderReadingProgress.shared.progress(for: url), 1, accuracy: 0.001)
        XCTAssertEqual(LastOpenedStore.shared.items.first(where: { $0.url == url.absoluteString })?.readingProgress, 1)
    }

    func testViewModelFlushPendingProgressFlushesDebouncedProgress() {
        let url = URL(string: "https://example.com/flush-pending")!
        let vm = ReaderViewModel(url: url, title: "Flush Pending Test", statsRecorder: .isolatedForTests())
        LastOpenedStore.shared.recordOpened(url: url, title: "Flush Pending Test")

        // Without immediate, store has old value immediately
        vm.updateScrollProgress(0.62)
        XCTAssertEqual(vm.scrollProgress, 0.62, accuracy: 0.001)

        // Calling flushPendingProgress immediately writes to store
        vm.flushPendingProgress()
        XCTAssertEqual(ReaderReadingProgress.shared.progress(for: url), 0.62, accuracy: 0.001)
        XCTAssertEqual(LastOpenedStore.shared.items.first(where: { $0.url == url.absoluteString })?.readingProgress, 0.62)
    }

    func testRapidScrollUpdatesDoNotInterfereAndLatestPersisted() {
        let url = URL(string: "https://example.com/rapid-scroll")!
        let vm = ReaderViewModel(url: url, title: "Rapid Scroll Test", statsRecorder: .isolatedForTests())
        LastOpenedStore.shared.recordOpened(url: url, title: "Rapid Scroll Test")

        // Simulate 20 rapid scroll updates
        for i in 1...20 {
            let progress = Double(i) / 20.0
            vm.updateScrollProgress(progress)
        }

        XCTAssertEqual(vm.scrollProgress, 1.0, accuracy: 0.001)
        vm.flushPendingProgress()
        XCTAssertEqual(ReaderReadingProgress.shared.progress(for: url), 1.0, accuracy: 0.001)
        XCTAssertEqual(LastOpenedStore.shared.items.first(where: { $0.url == url.absoluteString })?.readingProgress, 1.0)
    }

    // MARK: - Twitter Reader Extraction DOM Tests

    /// Tests extraction with the new stable data-testid="tweet" and data-testid="tweetText"
    /// selectors, simulating the fully-hydrated X.com DOM state.
    func testTwitterExtractionWithDataTestIdSelectors() async throws {
        let html = """
        <html><body>
        <article data-testid="tweet">
          <div data-testid="User-Name">
            <a href="/jack"><span>Jack Dorsey</span></a>
            <a href="/jack"><span>@jack</span></a>
          </div>
          <time datetime="2006-03-21T20:50:00.000Z">Mar 21, 2006</time>
          <div data-testid="tweetText" dir="auto">
            <span>just setting up my twttr</span>
          </div>
          <img src="https://pbs.twimg.com/media/abc.jpg" />
        </article>
        </body></html>
        """

        let result = try await evaluateTwitterExtraction(html: html)
        XCTAssertNotNil(result)
        XCTAssertEqual(result?["title"] as? String, "just setting up my twttr")
        XCTAssertEqual(result?["byline"] as? String, "Jack Dorsey (@jack) · Mar 21, 2006")
        XCTAssertEqual(result?["siteName"] as? String, "X")
        XCTAssertEqual(result?["excerpt"] as? String, "just setting up my twttr")
        // hasText must be true — signals to ExtractionDelegate that text was found
        XCTAssertEqual(result?["hasText"] as? Bool, true)

        let content = (result?["content"] as? String) ?? ""
        XCTAssertTrue(content.contains("just setting up my twttr"))
        XCTAssertTrue(content.contains("https://pbs.twimg.com/media/abc.jpg"))
        XCTAssertTrue(content.contains("tweet-body"))
    }

    /// Verifies that skeleton articles (no data-testid="tweet") are ignored by the new selector,
    /// simulating the pre-hydration state. The script returns nil so polling continues.
    func testTwitterExtractionSkeletonArticlesWithoutDataTestIdReturnsNil() async throws {
        let html = """
        <html><body>
        <article>
          <img src="https://pbs.twimg.com/media/skeleton.jpg" />
        </article>
        </body></html>
        """
        let result = try await evaluateTwitterExtraction(html: html)
        XCTAssertNil(result)
    }

    /// Verifies that an images-only result (no text) still produces a result dict, but with
    /// hasText: false — which causes the Swift layer to continue polling for text hydration.
    func testTwitterExtractionImagesOnlyHasTextFalse() async throws {
        let html = """
        <html><body>
        <article data-testid="tweet">
          <div data-testid="User-Name">
            <a href="/artist"><span>Artist Name</span></a>
            <a href="/artist"><span>@artist</span></a>
          </div>
          <img src="https://pbs.twimg.com/media/artwork.jpg" />
        </article>
        </body></html>
        """

        let result = try await evaluateTwitterExtraction(html: html)
        XCTAssertNotNil(result)
        // hasText must be false — Swift ExtractionDelegate must reject this and continue polling
        XCTAssertEqual(result?["hasText"] as? Bool, false)
        let content = (result?["content"] as? String) ?? ""
        XCTAssertTrue(content.contains("https://pbs.twimg.com/media/artwork.jpg"))
        XCTAssertFalse(content.contains("tweet-body"))
    }

    /// Thread extraction: only continuation posts from the original author are included.
    func testTwitterExtractionThreadContinuationFiltersStrangerReplies() async throws {
        let html = """
        <html><body>
        <article data-testid="tweet">
          <div data-testid="User-Name">
            <a href="/author"><span>Thread Author</span></a>
            <a href="/author"><span>@author</span></a>
          </div>
          <div data-testid="tweetText" dir="auto">First post in thread</div>
        </article>
        <article data-testid="tweet">
          <div data-testid="User-Name">
            <a href="/author"><span>Thread Author</span></a>
            <a href="/author"><span>@author</span></a>
          </div>
          <div data-testid="tweetText" dir="auto">Second post in thread</div>
        </article>
        <article data-testid="tweet">
          <div data-testid="User-Name">
            <a href="/stranger"><span>Stranger</span></a>
            <a href="/stranger"><span>@stranger</span></a>
          </div>
          <div data-testid="tweetText" dir="auto">Unrelated third-party reply</div>
        </article>
        </body></html>
        """

        let result = try await evaluateTwitterExtraction(html: html)
        XCTAssertNotNil(result)
        let content = (result?["content"] as? String) ?? ""
        XCTAssertTrue(content.contains("First post in thread"))
        XCTAssertTrue(content.contains("Thread continuation"))
        XCTAssertTrue(content.contains("Second post in thread"))
        XCTAssertFalse(content.contains("Unrelated third-party reply"))
    }

    func testTwitterExtractionUnhydratedPageReturnsNil() async throws {
        let html = "<html><body><div id=\"react-root\"></div></body></html>"
        let result = try await evaluateTwitterExtraction(html: html)
        XCTAssertNil(result)
    }

    // MARK: - oEmbed text extraction tests

    func testExtractTextFromOEmbedHTMLBasic() {
        let html = """
        <blockquote class="twitter-tweet"><p lang="en" dir="ltr">just setting up my twttr</p>&mdash; jack (@jack) <a href="https://twitter.com/jack/status/20">March 21, 2006</a></blockquote>
        """
        let text = ReaderExtractor.extractTextFromOEmbedHTML(html)
        XCTAssertEqual(text, "just setting up my twttr")
    }

    func testExtractTextFromOEmbedHTMLWithLinks() {
        let html = """
        <blockquote class="twitter-tweet"><p lang="en" dir="ltr">Check out <a href="https://fasttab.app">FastTab</a> for browsing!</p>&mdash; User</blockquote>
        """
        let text = ReaderExtractor.extractTextFromOEmbedHTML(html)
        XCTAssertEqual(text, "Check out FastTab for browsing!")
    }

    func testExtractTextFromOEmbedHTMLDecodesEntities() {
        let html = """
        <blockquote><p lang="en">It&#39;s &ldquo;FastTab&rdquo; &amp; &lt;b&gt;awesome&lt;/b&gt;</p></blockquote>
        """
        let text = ReaderExtractor.extractTextFromOEmbedHTML(html)
        XCTAssertEqual(text, "It's \u{201C}FastTab\u{201D} & <b>awesome</b>")
    }

    func testExtractTextFromOEmbedHTMLWithLineBreaks() {
        let html = """
        <blockquote><p lang="en">Line 1<br>Line 2<br />Line 3</p></blockquote>
        """
        let text = ReaderExtractor.extractTextFromOEmbedHTML(html)
        XCTAssertEqual(text, "Line 1\nLine 2\nLine 3")
    }

    func testExtractTextFromOEmbedHTMLEmptyOrMalformed() {
        XCTAssertEqual(ReaderExtractor.extractTextFromOEmbedHTML(""), "")
        XCTAssertEqual(ReaderExtractor.extractTextFromOEmbedHTML("<blockquote>no paragraph here</blockquote>"), "")
    }

    // MARK: - ReaderExtractor URL detection tests

    func testReaderExtractorIsTwitterURLDetection() {
        XCTAssertTrue(ReaderExtractor.isTwitterURL(URL(string: "https://x.com/jack")!))
        XCTAssertTrue(ReaderExtractor.isTwitterURL(URL(string: "https://www.x.com/jack")!))
        XCTAssertTrue(ReaderExtractor.isTwitterURL(URL(string: "https://twitter.com/jack")!))
        XCTAssertTrue(ReaderExtractor.isTwitterURL(URL(string: "https://www.twitter.com/jack")!))
        XCTAssertFalse(ReaderExtractor.isTwitterURL(URL(string: "https://example.com/jack")!))
        XCTAssertFalse(ReaderExtractor.isTwitterURL(URL(string: "https://notx.com/jack")!))
    }

    func testReaderExtractorIsTwitterStatusURLDetection() {
        XCTAssertTrue(ReaderExtractor.isTwitterStatusURL(URL(string: "https://x.com/jack/status/20")!))
        XCTAssertTrue(ReaderExtractor.isTwitterStatusURL(URL(string: "https://twitter.com/user/status/123456789")!))
        XCTAssertFalse(ReaderExtractor.isTwitterStatusURL(URL(string: "https://x.com/jack")!))
        XCTAssertFalse(ReaderExtractor.isTwitterStatusURL(URL(string: "https://x.com/home")!))
        XCTAssertFalse(ReaderExtractor.isTwitterStatusURL(URL(string: "https://example.com/status/20")!))
    }

    // MARK: - Test Helpers

    private func evaluateTwitterExtraction(html: String) async throws -> [String: Any]? {
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        return try await withCheckedThrowingContinuation { continuation in
            var strongDelegate: TestNavigationDelegate?
            strongDelegate = TestNavigationDelegate { error in
                if let error = error {
                    continuation.resume(throwing: error)
                    strongDelegate = nil
                    return
                }
                webView.evaluateJavaScript(ReaderExtractor.buildTwitterExtractionScript()) { result, jsError in
                    if let jsError = jsError {
                        continuation.resume(throwing: jsError)
                    } else {
                        continuation.resume(returning: result as? [String: Any])
                    }
                    strongDelegate = nil
                }
            }
            webView.navigationDelegate = strongDelegate
            webView.loadHTMLString(html, baseURL: URL(string: "https://x.com/jack/status/20"))
        }
    }
}

private final class TestNavigationDelegate: NSObject, WKNavigationDelegate {
    private var onFinish: ((Error?) -> Void)?

    init(onFinish: @escaping (Error?) -> Void) {
        self.onFinish = onFinish
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onFinish?(nil)
        onFinish = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        onFinish?(error)
        onFinish = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        onFinish?(error)
        onFinish = nil
    }
}
