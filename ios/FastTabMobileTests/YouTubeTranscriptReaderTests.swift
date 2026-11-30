import XCTest
import IndieTranscripts
@testable import FastTabMobile

final class YouTubeTranscriptRouteTests: XCTestCase {
    func testWatchURLRoutesToTranscript() {
        XCTAssertEqual(ReaderContentRoute.route(for: URL(string: "https://www.youtube.com/watch?v=8jPQjjsBbIc")!),
                       .youtubeTranscript(videoID: "8jPQjjsBbIc"))
        XCTAssertEqual(ReaderContentRoute.route(for: URL(string: "https://youtu.be/8jPQjjsBbIc")!),
                       .youtubeTranscript(videoID: "8jPQjjsBbIc"))
    }

    func testShortStaysOnArticlePath() {
        XCTAssertEqual(ReaderContentRoute.route(for: URL(string: "https://www.youtube.com/shorts/8jPQjjsBbIc")!), .article)
    }

    func testNormalPageStaysOnArticlePath() {
        XCTAssertEqual(ReaderContentRoute.route(for: URL(string: "https://example.com/post")!), .article)
        XCTAssertEqual(ReaderContentRoute.route(for: URL(string: "https://www.youtube.com/@channel")!), .article)
    }
}

final class TranscriptArticleBuilderTests: XCTestCase {
    private let url = URL(string: "https://www.youtube.com/watch?v=abcdefghijk")!

    func testTimestampsAndStartMsPerParagraph() {
        let html = TranscriptArticleBuilder.html(for: [
            TranscriptParagraph(startMs: 0, endMs: 5_000, text: "Hello."),
            TranscriptParagraph(startMs: 3_725_000, endMs: 3_730_000, text: "Later."),
        ])
        XCTAssertTrue(html.contains("<p class=\"ft-transcript-paragraph\" data-start-ms=\"0\">"))
        XCTAssertTrue(html.contains("data-start-ms=\"0\">0:00</button> <span class=\"ft-text\">Hello.</span></p>"))
        XCTAssertTrue(html.contains("data-start-ms=\"3725000\">1:02:05</button> <span class=\"ft-text\">Later.</span></p>"))
    }

    func testTimestampFormat() {
        XCTAssertEqual(TranscriptArticleBuilder.timestamp(ms: 65_400), "1:05")
        XCTAssertEqual(TranscriptArticleBuilder.timestamp(ms: 3_600_000), "1:00:00")
        XCTAssertEqual(TranscriptArticleBuilder.timestamp(ms: -5), "0:00")
    }

    func testCaptionTextIsEscaped() {
        let sentinel = "<b>INJECTED</b> $(echo INJECTED) \"q\" 'a' & more"
        let html = TranscriptArticleBuilder.html(for: [TranscriptParagraph(startMs: 0, endMs: 1, text: sentinel)])
        XCTAssertFalse(html.contains("<b>"))
        XCTAssertTrue(html.contains("&lt;b&gt;INJECTED&lt;/b&gt; $(echo INJECTED) &quot;q&quot; &#39;a&#39; &amp; more"))
    }

    func testArticleCarriesVideoIDTitleAndChannelByline() {
        let transcript = Transcript(videoId: "abcdefghijk", title: nil, lang: "en", kind: .asr, availableLangs: ["en"],
                                    lines: [TranscriptLine(startMs: 0, durationMs: 2_000, text: "Hi there.")])
        let article = TranscriptArticleBuilder.article(from: transcript, url: url, videoID: "abcdefghijk",
                                                       title: "Opened title", channel: "Some Channel")
        XCTAssertEqual(article.youtubeVideoID, "abcdefghijk")
        XCTAssertEqual(article.title, "Opened title")
        XCTAssertEqual(article.byline, "Some Channel · Auto-generated transcript")
        XCTAssertEqual(article.siteName, "YouTube")
    }

    func testOldCacheEntriesDecodeWithoutVideoID() throws {
        let json = #"{"title":"t","byline":"","siteName":"","content":"c","excerpt":"","url":"https://e.com","extractedAt":0}"#
        let article = try JSONDecoder().decode(ReaderArticle.self, from: Data(json.utf8))
        XCTAssertNil(article.youtubeVideoID)
    }

    func testPreferredLangIsBareLanguageCode() {
        XCTAssertEqual(YouTubeTranscriptLoader.preferredLang(["vi-VN", "en"]), "vi")
        XCTAssertNil(YouTubeTranscriptLoader.preferredLang([]))
    }
}

final class TranscriptErrorMappingTests: XCTestCase {
    func testServerErrorsMapToFriendlyMessages() {
        XCTAssertEqual(TranscriptReaderError(TranscriptError.noCaptions).localizedDescription, "No transcript for this video")
        XCTAssertEqual(TranscriptReaderError(TranscriptError.loginRequired).localizedDescription,
                       "This video needs sign-in on YouTube")
        XCTAssertEqual(TranscriptReaderError(TranscriptError.server(status: 500)), .unavailable)
        XCTAssertEqual(TranscriptReaderError(URLError(.notConnectedToInternet)), .unavailable)
    }

    /// Only the server's `no_captions` 404 (theindie-api ApiError shape) means the video has no transcript.
    func testClient404NoCaptionsBecomesNoTranscript() async {
        let body = Data(#"{"error":{"code":"no_captions","message":"No captions"}}"#.utf8)
        await assertClientError(status: 404, body: body, maps: .noTranscript)
    }

    /// Any other 404 (unknown route, stale deploy) is a server error, not "no transcript".
    func testClientPlain404BecomesUnavailable() async {
        await assertClientError(status: 404, body: Data(), maps: .unavailable)
    }

    private func assertClientError(status: Int, body: Data, maps expected: TranscriptReaderError,
                                   line: UInt = #line) async {
        let client = TranscriptClient(baseURL: URL(string: "https://stub.invalid")!,
                                      session: StubTranscriptProtocol.session(status: status, body: body))
        do {
            _ = try await client.transcript(videoId: "abcdefghijk", lang: "en")
            XCTFail("expected an error", line: line)
        } catch {
            XCTAssertEqual(TranscriptReaderError(error), expected, line: line)
        }
    }

    @MainActor
    func testViewModelShowsTranscriptFailureForYouTube() async {
        let loader = YouTubeTranscriptLoader(fetchTranscript: { _, _ in throw TranscriptError.loginRequired },
                                             fetchChannel: { _ in nil })
        let vm = ReaderViewModel(url: URL(string: "https://www.youtube.com/watch?v=zzTestLogin")!, title: "t",
                                 statsRecorder: .isolatedForTests(), transcriptLoader: loader)
        await vm.extractIfNeeded()
        XCTAssertEqual(vm.transcriptFailure, .needsSignIn)
    }

    /// Transcripts never ask for a theindie account: no sign-in action, notSignedIn is just "unavailable".
    func testFailureViewNeverOffersSignIn() {
        XCTAssertEqual(TranscriptFailureView.Action(.unavailable), .retry)
        XCTAssertEqual(TranscriptFailureView.Action(.noTranscript), .none)
        XCTAssertEqual(TranscriptFailureView.Action(.needsSignIn), .none)
        XCTAssertEqual(TranscriptReaderError(TranscriptError.notSignedIn), .unavailable)
    }

    @MainActor
    func testViewModelLoadsTranscriptArticle() async {
        let loader = YouTubeTranscriptLoader(
            fetchTranscript: { id, _ in
                Transcript(videoId: id, lang: "en", kind: .manual, availableLangs: ["en"],
                           lines: [TranscriptLine(startMs: 0, durationMs: 1_000, text: "Only line.")])
            },
            fetchChannel: { _ in "Chan" })
        let vm = ReaderViewModel(url: URL(string: "https://www.youtube.com/watch?v=zzTestLoad1")!, title: "t",
                                 statsRecorder: .isolatedForTests(), transcriptLoader: loader)
        await vm.extractIfNeeded(force: true)
        guard case .loaded(let article) = vm.loadState else { return XCTFail("not loaded") }
        XCTAssertEqual(article.youtubeVideoID, "zzTestLoad1")
        XCTAssertTrue(article.content.contains("Only line."))
    }
}

/// Phone first: on-device YouTube fetch, no account needed. Server only when signed in, as fallback
/// and as the shared cache the phone's copy is uploaded to.
final class YouTubeTranscriptOrderTests: XCTestCase {
    private let phoneCopy = Transcript(videoId: "zzOrder0001", lang: "en", kind: .asr, availableLangs: ["en"],
                                       lines: [TranscriptLine(startMs: 0, durationMs: 1_000, text: "$(echo INJECTED) on device")])
    private let serverCopy = Transcript(videoId: "zzOrder0001", lang: "en", kind: .manual, availableLangs: ["en"],
                                        lines: [TranscriptLine(startMs: 0, durationMs: 1_000, text: "from server")])

    private func loader(signedIn: Bool, device: @escaping @Sendable () throws -> Transcript,
                        server: @escaping @Sendable () throws -> Transcript, uploads: UploadLog) -> YouTubeTranscriptLoader {
        YouTubeTranscriptLoader(fetchTranscript: { _, _ in try server() }, fetchChannel: { _ in nil },
                                fetchOnDevice: { _, _ in try device() },
                                uploadTranscript: { transcript, lang in uploads.record(transcript, lang) },
                                isSignedIn: { signedIn })
    }

    func testSignedOutDeviceSuccessNeverTouchesServerOrUploads() async throws {
        let copy = phoneCopy
        let uploads = UploadLog(nil)
        let result = try await loader(signedIn: false, device: { copy },
                                      server: { XCTFail("server called"); throw TranscriptError.notSignedIn },
                                      uploads: uploads).transcript(videoID: "zzOrder0001", lang: "en")
        XCTAssertEqual(result, copy)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(uploads.transcript)
    }

    func testSignedOutDeviceFailureShowsDeviceErrorWithoutServer() async {
        let cases: [(YouTubeCaptionError, TranscriptReaderError)] =
            [(.loginRequired, .needsSignIn), (.noCaptions, .noTranscript), (.upstream("x"), .unavailable)]
        for (deviceError, expected) in cases {
            do {
                _ = try await loader(signedIn: false, device: { throw deviceError },
                                     server: { XCTFail("server called"); throw TranscriptError.notSignedIn },
                                     uploads: UploadLog(nil)).transcript(videoID: "zzOrder0001", lang: "en")
                XCTFail("expected failure")
            } catch {
                XCTAssertEqual(TranscriptReaderError(error), expected)
                XCTAssertNotEqual(error as? TranscriptError, .notSignedIn)
            }
        }
    }

    func testSignedInDeviceFailureFallsBackToServer() async throws {
        let server = serverCopy
        let uploads = UploadLog(nil)
        let result = try await loader(signedIn: true, device: { throw YouTubeCaptionError.loginRequired },
                                      server: { server }, uploads: uploads).transcript(videoID: "zzOrder0001", lang: "en")
        XCTAssertEqual(result, server)
        XCTAssertNil(uploads.transcript)
    }

    func testSignedInBothFailShowsDeviceErrorUnlessServerSaysNoCaptions() async {
        do {
            _ = try await loader(signedIn: true, device: { throw YouTubeCaptionError.loginRequired },
                                 server: { throw TranscriptError.server(status: 502) }, uploads: UploadLog(nil))
                .transcript(videoID: "zzOrder0001", lang: "en")
            XCTFail("expected failure")
        } catch { XCTAssertEqual(TranscriptReaderError(error), .needsSignIn) }
        do {
            _ = try await loader(signedIn: true, device: { throw YouTubeCaptionError.upstream("x") },
                                 server: { throw TranscriptError.noCaptions }, uploads: UploadLog(nil))
                .transcript(videoID: "zzOrder0001", lang: "en")
            XCTFail("expected failure")
        } catch { XCTAssertEqual(TranscriptReaderError(error), .noTranscript) }
    }

    func testSignedInDeviceSuccessUploadsToCache() async throws {
        let uploads = UploadLog(expectation(description: "upload"))
        let copy = phoneCopy
        let result = try await loader(signedIn: true, device: { copy },
                                      server: { XCTFail("server called"); throw TranscriptError.notSignedIn },
                                      uploads: uploads).transcript(videoID: "zzOrder0001", lang: nil)
        XCTAssertEqual(result, copy)
        await fulfillment(of: [uploads.expectation!], timeout: 2)
        XCTAssertEqual(uploads.lang, "en")
        XCTAssertEqual(uploads.transcript, copy)
    }

    func testUploadErrorIsIgnored() async throws {
        let copy = phoneCopy
        let l = YouTubeTranscriptLoader(fetchTranscript: { _, _ in throw TranscriptError.server(status: 500) },
                                        fetchChannel: { _ in nil }, fetchOnDevice: { _, _ in copy },
                                        uploadTranscript: { _, _ in throw TranscriptError.server(status: 429) },
                                        isSignedIn: { true })
        let result = try await l.transcript(videoID: "zzOrder0001", lang: "vi")
        XCTAssertEqual(result, copy)
    }

    /// The pure decision table behind the order.
    func testDecisionTable() {
        typealias L = YouTubeTranscriptLoader
        XCTAssertEqual(L.afterDeviceSuccess(signedIn: true), .uploadToCache)
        XCTAssertEqual(L.afterDeviceSuccess(signedIn: false), .done)
        XCTAssertEqual(L.afterDeviceFailure(YouTubeCaptionError.noCaptions, signedIn: false), .fail(.noCaptions))
        XCTAssertEqual(L.afterDeviceFailure(YouTubeCaptionError.loginRequired, signedIn: false), .fail(.loginRequired))
        XCTAssertEqual(L.afterDeviceFailure(YouTubeCaptionError.upstream("x"), signedIn: false), .fail(.server(status: 502)))
        XCTAssertEqual(L.afterDeviceFailure(YouTubeCaptionError.loginRequired, signedIn: true), .tryServer(orElse: .loginRequired))
        XCTAssertEqual(L.finalError(device: .loginRequired, server: TranscriptError.server(status: 502)), .loginRequired)
        XCTAssertEqual(L.finalError(device: .server(status: 502), server: TranscriptError.noCaptions), .noCaptions)
    }
}

final class UploadLog: @unchecked Sendable {
    let expectation: XCTestExpectation?
    private(set) var transcript: Transcript?
    private(set) var lang: String?
    init(_ expectation: XCTestExpectation?) { self.expectation = expectation }
    func record(_ transcript: Transcript, _ lang: String) {
        self.transcript = transcript
        self.lang = lang
        expectation?.fulfill()
    }
}

/// Answers every request with a fixed status and an empty body.
final class StubTranscriptProtocol: URLProtocol {
    static var status = 200
    static var body = Data()

    static func session(status: Int, body: Data = Data()) -> URLSession {
        Self.status = status
        Self.body = body
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubTranscriptProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

import JavaScriptCore

/// Pure JS in reader_template.html between FT_PURE_BEGIN/END, run in JavaScriptCore.
final class TranscriptReadingLineJSTests: XCTestCase {
    private func context() throws -> JSContext {
        let url = try XCTUnwrap(Bundle(for: ReaderWebViewWarmer.self).url(forResource: "reader_template", withExtension: "html"))
        let html = try String(contentsOf: url, encoding: .utf8)
        let begin = try XCTUnwrap(html.range(of: "// FT_PURE_BEGIN"))
        let end = try XCTUnwrap(html.range(of: "// FT_PURE_END"))
        let ctx = try XCTUnwrap(JSContext())
        ctx.evaluateScript(String(html[begin.lowerBound..<end.lowerBound]))
        return ctx
    }

    private func index(_ tops: [Double], _ line: Double) throws -> Int32 {
        try context().objectForKeyedSubscript("ftParagraphIndexAtLine").call(withArguments: [tops, line]).toInt32()
    }

    func testPicksLastParagraphAboveReadingLine() throws {
        XCTAssertEqual(try index([-300, -40, 120, 400], 200), 2)
        XCTAssertEqual(try index([-300, -40, 220, 400], 200), 1)
    }

    func testLineAboveFirstParagraphIsZero() throws {
        XCTAssertEqual(try index([150, 400], 100), 0)
    }

    func testBoundaryAndEnd() throws {
        XCTAssertEqual(try index([0, 200], 200), 1)
        XCTAssertEqual(try index([-900, -500, -100], 200), 2)
        XCTAssertEqual(try index([], 200), 0)
    }
}
