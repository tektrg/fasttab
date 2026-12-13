import Foundation
import IndieTextCleanup
import IndieTranscripts
import OSLog
import UIKit

/// Titles a transcript's "Part N" sections with the on-device model, one short reply per section,
/// in the background while the reader is open. The page shows the numbered parts at once and
/// swaps each title in as it lands. The model never rewrites text: it answers one line,
/// `H <paragraph> | <title>`, checked by `TranscriptEditValidator` (a bad answer keeps "Part N").
/// Titles are saved per video, so a later open shows them at once and only asks for the rest.
/// Sections with the creator's own chapters are never sent. No model (older iPhones): nothing runs.
@MainActor
final class TranscriptChapterTitler: ObservableObject {
    struct Title: Encodable, Equatable {
        let p: Int
        let t: String
    }

    /// Bumps whenever `titles` changes, so the reader pushes to the page only then.
    @Published private(set) var revision = 0
    private(set) var titles: [Int: String]

    let videoID: String
    let paragraphs: [String]
    /// Section starts still numbered ("Part N"), ascending.
    let pending: [Int]
    private let sectionStarts: [Int]
    private let responder: any TextResponding
    private let canTitle: Bool
    private let store: TranscriptChapterStore
    private let isAppActive: @MainActor () -> Bool
    private var runTask: Task<Void, Never>?
    private var isOpen = false
    private var activeObserver: NSObjectProtocol?
    private static let logger = Logger(subsystem: "app.theindie.FastTabMobile", category: "transcriptChapters")

    /// Bump when the prompt changes enough to redo saved titles.
    static let promptVersion = 1
    /// Characters of a section the model reads: its opening says what it is about.
    static let excerptCharacters = 1_200
    /// "H 12 | " plus up to ~8 words.
    static let maxReplyTokens = 24
    static let instruction = """
    You name one part of a video transcript. Reply with exactly one line: H <number> | <title>. \
    The title is 2 to 6 plain words saying what this part is about, in the transcript's language. \
    No quotes, no ending period, nothing else.
    """

    init(videoID: String, paragraphs: [String], headings: [TranscriptHeading],
         responder: any TextResponding = FoundationModelResponder(),
         canTitle: Bool = FoundationModelResponder.isAvailable,
         store: TranscriptChapterStore = .shared,
         isAppActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }) {
        self.videoID = videoID
        self.paragraphs = paragraphs
        self.sectionStarts = headings.map(\.paragraph).sorted()
        let pending = headings.filter { $0.source == .numbered }.map(\.paragraph).sorted()
        self.pending = pending
        self.responder = responder
        self.canTitle = canTitle
        self.store = store
        self.isAppActive = isAppActive
        let saved = store.titles(videoID: videoID, paragraphs: paragraphs) ?? [:]
        self.titles = saved.filter { pending.contains($0.key) }
    }

    /// What the page should show for each titled section.
    var shownTitles: [Title] { titles.keys.sorted().map { Title(p: $0, t: titles[$0]!) } }

    var isComplete: Bool { pending.allSatisfy { titles[$0] != nil || failed.contains($0) } }
    /// Sections whose reply was rejected or refused this session: keep "Part N", don't re-ask.
    private var failed: Set<Int> = []

    func open() {
        isOpen = true
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.resumeIfNeeded() } }
        }
        resumeIfNeeded()
    }

    func close() {
        isOpen = false
        runTask?.cancel()
        runTask = nil
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
    }

    private func resumeIfNeeded() {
        guard isOpen, canTitle, runTask == nil, !isComplete, isAppActive() else { return }
        let jobs = pending.filter { titles[$0] == nil && !failed.contains($0) }.map { start in
            (start, Self.prompt(paragraph: start, text: sectionText(from: start)))
        }
        let responder = responder
        runTask = Task { [weak self] in
            for (paragraph, prompt) in jobs {
                guard !Task.isCancelled else { break }
                let reply: String?
                do {
                    reply = try await responder.respond(to: prompt, instruction: Self.instruction,
                                                        maxTokens: Self.maxReplyTokens)
                } catch is CleanerUnavailable {
                    break // rate limit / background: the rest resumes on the next open or foreground
                } catch {
                    reply = nil // refusal, guardrail: this section keeps "Part N"
                }
                guard !Task.isCancelled, let self else { break }
                self.settle(paragraph: paragraph, reply: reply)
            }
            // A cancelled run was already cleared by close(); a reopen may own runTask now.
            if !Task.isCancelled { self?.runTask = nil }
        }
    }

    private func settle(paragraph: Int, reply: String?) {
        guard let reply, let title = Self.title(from: reply, paragraph: paragraph, paragraphs: paragraphs,
                                                sectionStarts: Set(sectionStarts)) else {
            Self.logger.info("\(self.videoID, privacy: .public): section \(paragraph) kept its number")
            failed.insert(paragraph)
            return
        }
        titles[paragraph] = title
        revision += 1
        store.save(titles, videoID: videoID, paragraphs: paragraphs)
    }

    /// The section's opening, rule-tidied, at most `excerptCharacters`.
    private func sectionText(from start: Int) -> String {
        let end = sectionStarts.first { $0 > start } ?? paragraphs.count
        var text = ""
        for index in start..<end where text.count < Self.excerptCharacters {
            text += (text.isEmpty ? "" : " ") + TranscriptFillerRules.apply(paragraphs[index])
        }
        return String(text.prefix(Self.excerptCharacters))
    }

    static func prompt(paragraph: Int, text: String) -> String { "Part starting at paragraph \(paragraph):\n\(text)" }

    /// The validated title in a reply, or nil. A bare title line (no `H n |`) counts for the
    /// section asked about; an op for any other paragraph is dropped.
    static func title(from reply: String, paragraph: Int, paragraphs: [String], sectionStarts: Set<Int>) -> String? {
        let parsed = TranscriptEditOp.parse(reply)
        var ops = parsed.filter { $0.paragraph == paragraph }
        if parsed.isEmpty, let line = reply.split(whereSeparator: \.isNewline).first {
            ops = [.heading(paragraph: paragraph, title: String(line))]
        }
        let validator = TranscriptEditValidator(paragraphs: paragraphs, sectionStarts: sectionStarts)
        return validator.titles(ops)[paragraph]
    }
}

/// Saved section titles, one JSON file per video in Caches (they can be made again).
struct TranscriptChapterStore: Sendable {
    struct Record: Codable, Equatable {
        var sourceDigest: String
        var promptVersion: Int
        var titles: [Int: String]
    }

    let directory: URL

    static let shared = TranscriptChapterStore(directory: URL.cachesDirectory
        .appending(path: "FastTabTranscriptChapters", directoryHint: .isDirectory))

    func titles(videoID: String, paragraphs: [String]) -> [Int: String]? {
        guard let data = try? Data(contentsOf: fileURL(videoID)),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.sourceDigest == TranscriptCleanupStore.digest(paragraphs),
              record.promptVersion == TranscriptChapterTitler.promptVersion else { return nil }
        return record.titles
    }

    func save(_ titles: [Int: String], videoID: String, paragraphs: [String]) {
        let record = Record(sourceDigest: TranscriptCleanupStore.digest(paragraphs),
                            promptVersion: TranscriptChapterTitler.promptVersion, titles: titles)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(record).write(to: fileURL(videoID), options: .atomic)
        } catch {
            // Best effort: the next open asks again.
        }
    }

    private func fileURL(_ videoID: String) -> URL {
        let safe = videoID.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return directory.appending(path: "\(safe.isEmpty ? "video" : safe).json")
    }
}
