import XCTest
import IndieTestSupport
import IndieTextCleanup
import IndieTranscripts
@testable import FastTabMobile

/// Builds a talk-like ASR transcript: no punctuation, ~150 words a minute, 4 s caption lines,
/// a 3 s pause every 5 minutes.
enum SyntheticTranscript {
    static let words = ("okay so um the model we train it on a lot of text and then uh it can predict the next word "
        + "that is the training part and now the second stage is fine tuning where we change the data set you know "
        + "basically we take examples of good answers and the the model learns to follow instructions").split(separator: " ")

    static func make(minutes: Int, chapters: [TranscriptChapter] = []) -> Transcript {
        var lines: [TranscriptLine] = []
        var ms = 0, word = 0
        while ms < minutes * 60_000 {
            let text = (0..<10).map { _ in defer { word += 1 }; return String(words[word % words.count]) }.joined(separator: " ")
            lines.append(TranscriptLine(startMs: ms, durationMs: 4_000, text: text))
            ms += 4_000
            if ms % 300_000 == 0 { ms += 3_000 }
        }
        return Transcript(videoId: "synthetic\(minutes)", lang: "en", kind: .asr, availableLangs: ["en"],
                          lines: lines, chapters: chapters)
    }
}

final class TranscriptChapterArticleTests: XCTestCase {
    private let url = URL(string: "https://www.youtube.com/watch?v=x")!

    func testCreatorChaptersBecomeHeadingsOnTheirParagraphs() {
        let transcript = SyntheticTranscript.make(minutes: 10, chapters: [
            TranscriptChapter(startMs: 0, title: "Intro"), TranscriptChapter(startMs: 240_000, title: "Fine <tuning>"),
            TranscriptChapter(startMs: 480_000, title: "Wrap up")])
        let article = TranscriptArticleBuilder.article(from: transcript, url: url, videoID: "x", title: "T", channel: nil)
        let headings = TranscriptArticleBuilder.headings(fromHTML: article.content)
        XCTAssertEqual(headings.map(\.title), ["Intro", "Fine <tuning>", "Wrap up"])
        XCTAssertEqual(headings.map(\.source), [.youtube, .youtube, .youtube])
        XCTAssertEqual(headings.first?.paragraph, 0)
        XCTAssertTrue(article.content.contains("data-chapter=\"Fine &lt;tuning&gt;\""))
        // Headings are attributes, not page text: the paragraph texts read back unchanged.
        XCTAssertEqual(TranscriptArticleBuilder.paragraphTexts(fromHTML: article.content),
                       TranscriptParagraphs(transcript).paragraphs.map(\.text))
    }

    func testNoChaptersGivesNumberedPartsWithinTheLengthLimits() {
        let transcript = SyntheticTranscript.make(minutes: 30)
        let paragraphs = TranscriptParagraphs(transcript).paragraphs
        let headings = TranscriptArticleBuilder.headings(for: transcript, paragraphs: paragraphs, similarity: nil)
        XCTAssertGreaterThanOrEqual(headings.count, 4)
        XCTAssertEqual(headings.map(\.title).prefix(2), ["Part 1", "Part 2"])
        XCTAssertTrue(headings.allSatisfy { $0.source == .numbered })
    }

    func testShortVideoGetsNoHeadings() {
        let transcript = SyntheticTranscript.make(minutes: 2)
        XCTAssertTrue(TranscriptArticleBuilder.headings(
            for: transcript, paragraphs: TranscriptParagraphs(transcript).paragraphs, similarity: nil).isEmpty)
    }
}

/// Answers each heading request from a script; counts calls.
private actor FakeResponder: TextResponding {
    var calls = 0
    var prompts: [String] = []
    let reply: @Sendable (Int, String) throws -> String
    init(reply: @escaping @Sendable (Int, String) throws -> String) { self.reply = reply }
    func respond(to prompt: String, instruction: String, maxTokens: Int) async throws -> String {
        calls += 1
        prompts.append(prompt)
        return try reply(calls, prompt)
    }
}

@MainActor
final class TranscriptChapterTitlerTests: XCTestCase {
    private var directory: URL!
    private let paragraphs = (0..<9).map { "paragraph \($0) about topic \($0 / 3)" }
    private let headings = [TranscriptHeading(paragraph: 0, title: "Part 1", source: .numbered),
                            TranscriptHeading(paragraph: 3, title: "Part 2", source: .numbered),
                            TranscriptHeading(paragraph: 6, title: "Part 3", source: .numbered)]

    override func setUp() { directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func titler(_ responder: FakeResponder, canTitle: Bool = true) -> TranscriptChapterTitler {
        TranscriptChapterTitler(videoID: "vid", paragraphs: paragraphs, headings: headings, responder: responder,
                                canTitle: canTitle, store: TranscriptChapterStore(directory: directory), isAppActive: { true })
    }

    private func waitForCalls(_ responder: FakeResponder, _ count: Int) async throws {
        for _ in 0..<200 { if await responder.calls >= count { break }; try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(30))
    }

    func testTitlesEachSectionWithValidatedOpsAndSavesThem() async throws {
        let responder = FakeResponder { call, prompt in
            switch call {
            case 1: "H 0 | Training the model"
            case 2: "I'm sorry, I can't help with that." // refusal: keeps "Part 2"
            default: "\"Wrap up.\""                         // bare title, cleaned
            }
        }
        let session = titler(responder)
        session.open()
        try await waitForCalls(responder, 3)
        XCTAssertEqual(session.shownTitles, [.init(p: 0, t: "Training the model"), .init(p: 6, t: "Wrap up")])
        let prompts = await responder.prompts
        XCTAssertTrue(prompts[1].hasPrefix("Part starting at paragraph 3:"))
        XCTAssertFalse(prompts[1].contains("paragraph 6"), "a prompt holds only its own section")

        // A later open shows the saved titles at once and asks only for what failed before.
        let again = FakeResponder { _, _ in "H 3 | Fine tuning" }
        let reopened = titler(again)
        XCTAssertEqual(reopened.shownTitles.count, 2)
        reopened.open()
        try await waitForCalls(again, 1)
        let calls = await again.calls
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(reopened.shownTitles.map(\.t), ["Training the model", "Fine tuning", "Wrap up"])
    }

    func testOpForAnotherSectionOrTooLongIsRejected() {
        XCTAssertNil(TranscriptChapterTitler.title(from: "H 3 | Something", paragraph: 0, paragraphs: paragraphs, sectionStarts: [0, 3]))
        XCTAssertNil(TranscriptChapterTitler.title(from: String(repeating: "very ", count: 15), paragraph: 0,
                                                   paragraphs: paragraphs, sectionStarts: [0, 3]))
        XCTAssertEqual(TranscriptChapterTitler.title(from: "H 0 | Setup\nH 3 | Extra", paragraph: 0,
                                                     paragraphs: paragraphs, sectionStarts: [0, 3]), "Setup")
    }

    func testUnavailableModelStopsAndNoModelDoesNothing() async throws {
        let busy = FakeResponder { _, _ in throw CleanerUnavailable("rate limited") }
        let session = titler(busy)
        session.open()
        try await waitForCalls(busy, 1)
        let busyCalls = await busy.calls
        XCTAssertEqual(busyCalls, 1, "stops at the first 'unavailable', the rest waits for the next open")
        XCTAssertTrue(session.shownTitles.isEmpty)

        let none = FakeResponder { _, _ in "H 0 | X" }
        let off = titler(none, canTitle: false)
        off.open()
        try await Task.sleep(for: .milliseconds(50))
        let noneCalls = await none.calls
        XCTAssertEqual(noneCalls, 0)
    }
}

/// Punctuated paragraphs are tidied by rules at once and never reach the model.
private actor CountingCleaner: TextCleaning {
    var inputs: [String] = []
    func clean(_ text: String, instruction: String) async throws -> String { inputs.append(text); return text }
}

@MainActor
final class TranscriptCleanupRulesFirstTests: XCTestCase {
    func testPunctuatedParagraphsSkipTheModel() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = TestDefaults.make("TranscriptCleanupRulesFirstTests")
        defaults.set(true, forKey: TranscriptCleanupPreference.defaultsKey)
        let cleaner = CountingCleaner()
        let originals = ["Um, we train the the model. Then we tune it. That is it.", "so um we we take the model and tune it"]
        let session = TranscriptCleanupSession(videoID: "v", originals: originals, cleaner: cleaner, canClean: true,
                                               store: TranscriptCleanupStore(directory: directory), defaults: defaults,
                                               isAppActive: { true })
        session.open()
        XCTAssertEqual(session.shownTexts[0].text, "We train the model. Then we tune it. That is it.", "settled before any model call")
        for _ in 0..<200 where session.isCleaning { try await Task.sleep(for: .milliseconds(10)) }
        let inputs = await cleaner.inputs
        XCTAssertEqual(inputs.count, 1)
        XCTAssertFalse(inputs[0].contains("Then we tune it"), "the punctuated paragraph was not sent")
        XCTAssertTrue(inputs[0].contains("so we take the model"), "the model gets rule-tidied text")
        session.close()
    }
}

/// Before/after cost of the transcript pipeline, printed as `[measure]` lines (scripts/ios-test-air.sh
/// shows them). Calls and tokens are exact for the prompts we build (~4 characters a token); wall
/// times are measured here, and the model is timed live when the simulator has it.
final class TranscriptPipelineCostTests: XCTestCase {
    private func report(_ line: String) { print("[measure] \(line)") }

    func testBeforeAndAfter() async throws {
        let responderUp = FoundationModelResponder.isAvailable
        var liveOld: Double?, liveNew: Double?
        if responderUp {
            let sample = SyntheticTranscript.make(minutes: 1).lines.prefix(12).map(\.text).joined(separator: " ")
            _ = try? await FoundationModelTextCleaner().clean("[[1]]\nok so um hello", instruction: TranscriptCleanup.instruction)
            var start = ContinuousClock.now
            let chunkText = String(repeating: sample + " ", count: 4).prefix(TextChunker.defaultCharacterBudget)
            _ = try? await FoundationModelTextCleaner().clean("[[1]]\n\(chunkText)", instruction: TranscriptCleanup.instruction)
            liveOld = seconds(start.duration(to: .now))
            start = ContinuousClock.now
            _ = try? await FoundationModelResponder().respond(
                to: TranscriptChapterTitler.prompt(paragraph: 0, text: String(chunkText.prefix(TranscriptChapterTitler.excerptCharacters))),
                instruction: TranscriptChapterTitler.instruction, maxTokens: TranscriptChapterTitler.maxReplyTokens)
            liveNew = seconds(start.duration(to: .now))
        }
        report("model on this device: \(responderUp)" + (liveOld.map { String(format: " oldChunk=%.1fs", $0) } ?? "")
               + (liveNew.map { String(format: " newHeading=%.1fs", $0) } ?? ""))

        for minutes in [30, 120] {
            let transcript = SyntheticTranscript.make(minutes: minutes)
            let paragraphs = TranscriptParagraphs(transcript).paragraphs
            let texts = paragraphs.map(\.text)

            // Before: every paragraph rewritten by the model, 2 000-character chunks, one at a time.
            let chunks = TextChunker.chunks(for: texts)
            let instructionChars = TranscriptCleanup.instruction.count + 250 // + marker contract
            let oldIn = chunks.map { chunk in instructionChars + chunk.indices.reduce(0) { $0 + texts[$1].count + 8 } }
            let oldOut = chunks.map { chunk in chunk.indices.reduce(0) { $0 + texts[$1].count + 8 } * 9 / 10 }
            report("\(minutes)min BEFORE calls=\(chunks.count) tokensIn/call=\(avg(oldIn) / 4) tokensOut/call=\(avg(oldOut) / 4) "
                   + "totalOut=\(oldOut.reduce(0, +) / 4) firstVisibleChange=after 1 full chunk"
                   + (liveOld.map { String(format: " total≈%.0fs", $0 * Double(chunks.count)) } ?? ""))

            // After: deterministic sections now (timed), the model only titles numbered parts.
            let start = ContinuousClock.now
            let similarity = TopicSimilarity(lang: "en")
            let headings = TranscriptArticleBuilder.headings(for: transcript, paragraphs: paragraphs,
                                                             similarity: similarity?.callAsFunction)
            let rules = texts.map(TranscriptFillerRules.apply)
            _ = TranscriptArticleBuilder.html(for: paragraphs, headings: headings)
            let deterministic = seconds(start.duration(to: .now))
            let newIn = TranscriptChapterTitler.instruction.count + TranscriptChapterTitler.excerptCharacters + 40
            let calls = headings.filter { $0.source == .numbered }.count
            let ruleSaved = 100 - rules.reduce(0) { $0 + $1.count } * 100 / max(1, texts.reduce(0) { $0 + $1.count })
            report("\(minutes)min AFTER deterministic=\(String(format: "%.2f", deterministic))s (sections+rules+html, embeddings=\(similarity != nil)) "
                   + "sections=\(headings.count) calls=\(calls) tokensIn/call≤\(newIn / 4) tokensOut/call≤\(TranscriptChapterTitler.maxReplyTokens) "
                   + "totalOut≤\(calls * TranscriptChapterTitler.maxReplyTokens) rulesTrimmed=\(ruleSaved)%"
                   + (liveNew.map { String(format: " total≈%.0fs", $0 * Double(calls)) } ?? ""))
            XCTAssertLessThan(deterministic, 2.0, "the instant part must stay instant")
            XCTAssertLessThan(calls * TranscriptChapterTitler.maxReplyTokens * 10, oldOut.reduce(0, +) / 4)
        }
    }

    private func avg(_ values: [Int]) -> Int { values.isEmpty ? 0 : values.reduce(0, +) / values.count }
    private func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
}
