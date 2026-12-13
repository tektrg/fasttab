import Foundation
import IndieTextCleanup
import IndieTranscripts
import OSLog
import UIKit

/// On-device clean-up of the open transcript (engine: IndieTextCleanup). Runs while the reader is
/// open and the app is in front: the page shows the original at once, and each paragraph swaps to
/// its clean text as it lands, on-screen ones first. Progress is saved per video, so a later open
/// shows the clean version at once and only finishes what is missing. Devices without Apple
/// Intelligence get no clean-up and no toggle. Opt-in and experimental (`TranscriptCleanupPreference`,
/// default OFF): while it is off nothing runs and the page shows the originals.
@MainActor
final class TranscriptCleanupSession: ObservableObject {
    /// One paragraph as the page shows it: `v` is "clean" or "original" (reader_template.html).
    struct ParagraphText: Encodable, Equatable {
        let i: Int
        let text: String
        let v: String
    }

    @Published private(set) var isCleaning = false
    @Published private(set) var showsClean: Bool
    /// The experimental opt-in (`TranscriptCleanupPreference`); changes only via `setEnabled`.
    @Published private(set) var isEnabled: Bool
    /// Bumps whenever `shownTexts` changes, so the reader pushes to the page only then.
    private(set) var revision = 0

    let videoID: String
    let originals: [String]
    private var cleaned: [String?]
    private let cleaner: any TextCleaning
    private let canClean: Bool
    private let store: TranscriptCleanupStore
    private let defaults: UserDefaults
    private let isAppActive: @MainActor () -> Bool
    private var runTask: Task<Void, Never>? {
        didSet { runCanceller.task = runTask }
    }
    /// Cancels the run if the session goes away without `close()`.
    private let runCanceller = CancelOnDeinit()
    private var retryTask: Task<Void, Never>?
    /// Wait before asking a model that said it was unavailable again (doubles, capped).
    private var retryDelay: Duration
    private let firstRetryDelay: Duration
    static let maxRetryDelay: Duration = .seconds(120)
    private var run: ChunkedTextCleanup?
    /// Paragraph index for each item of the current run.
    private var runIndices: [Int] = []
    private var visibleParagraphs: ClosedRange<Int>?
    private var isOpen = false
    private var activeObserver: NSObjectProtocol?

    static let showsCleanKey = "reader.transcriptShowsClean"
    private static let logger = Logger(subsystem: "app.theindie.FastTabMobile", category: "transcriptCleanup")

    private func log(_ message: String) {
        Self.logger.info("\(self.videoID, privacy: .public): \(message, privacy: .public)")
        #if DEBUG
        print("[transcript-cleanup] \(videoID): \(message)")
        #endif
    }

    init(videoID: String, originals: [String],
         cleaner: any TextCleaning = FoundationModelTextCleaner(),
         canClean: Bool = FoundationModelTextCleaner.isAvailable,
         store: TranscriptCleanupStore = .shared,
         defaults: UserDefaults = .standard,
         isAppActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active },
         firstRetryDelay: Duration = .seconds(10)) {
        self.firstRetryDelay = firstRetryDelay
        self.retryDelay = firstRetryDelay
        self.isAppActive = isAppActive
        self.videoID = videoID
        self.originals = originals
        self.cleaner = cleaner
        self.canClean = canClean
        self.store = store
        self.defaults = defaults
        self.isEnabled = TranscriptCleanupPreference.isEnabled(defaults)
        self.showsClean = defaults.object(forKey: Self.showsCleanKey) as? Bool ?? true
        self.cleaned = store.record(videoID: videoID, originals: originals)?.texts
            ?? Array(repeating: nil, count: originals.count)
    }

    /// The device can clean (the model is here), or a saved clean-up exists: the opt-in is worth showing.
    var isAvailable: Bool { canClean || cleaned.contains { $0 != nil } }

    /// Whether to show the Clean / Original bar button: opted in and available.
    var isOffered: Bool { isEnabled && isAvailable }

    var isComplete: Bool { !cleaned.contains(nil) }

    /// Every paragraph as it should be shown now.
    var shownTexts: [ParagraphText] {
        originals.indices.map { index in
            // A paragraph the model left as it was stays "original", so its highlights keep showing.
            if isEnabled, showsClean, let clean = cleaned[index], clean != originals[index] {
                return ParagraphText(i: index, text: clean, v: "clean")
            }
            return ParagraphText(i: index, text: originals[index], v: "original")
        }
    }

    /// The reader opened (or came back): start or resume cleaning what is missing.
    func open() {
        log("open, \(cleaned.filter { $0 != nil }.count)/\(originals.count) saved")
        isOpen = true
        // The opt-in may have been flipped in the More tab since this session was made.
        let stored = TranscriptCleanupPreference.isEnabled(defaults)
        if stored != isEnabled {
            isEnabled = stored
            revision += 1
        }
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.resumeIfNeeded() }
            }
        }
        resumeIfNeeded()
    }

    /// The reader closed: stop asking the model. Saved progress stays.
    func close() {
        log("close")
        isOpen = false
        retryTask?.cancel()
        retryTask = nil
        runTask?.cancel()
        runTask = nil
        run = nil
        isCleaning = false
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
    }

    /// The opt-in changed (reader menu): persist it, start or stop cleaning, repaint the page.
    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        defaults.set(on, forKey: TranscriptCleanupPreference.defaultsKey)
        isEnabled = on
        revision += 1
        if on {
            resumeIfNeeded()
        } else {
            retryTask?.cancel()
            retryTask = nil
            runTask?.cancel()
            runTask = nil
            run = nil
            isCleaning = false
        }
    }

    func setShowsClean(_ on: Bool) {
        showsClean = on
        revision += 1
        defaults.set(on, forKey: Self.showsCleanKey)
    }

    /// The page reports which paragraphs are on screen; those are cleaned next.
    func paragraphsVisible(_ range: ClosedRange<Int>) {
        visibleParagraphs = range
        prioritizeVisible()
    }

    private func resumeIfNeeded() {
        guard isEnabled, isOpen, runTask == nil, !isComplete else { return }
        settleByRules()
        guard canClean, !isComplete, isAppActive() else { return }
        let pending = cleaned.indices.filter { cleaned[$0] == nil }
        log("run: \(pending.count) paragraphs")
        // The model gets text already tidied by rules: fewer tokens in and out.
        let run = ChunkedTextCleanup(items: pending.map { TranscriptFillerRules.apply(originals[$0]) },
                                     instruction: TranscriptCleanup.instruction,
                                     cleaner: cleaner,
                                     maxConcurrentChunks: TranscriptCleanup.maxConcurrentChunks,
                                     validator: TranscriptCleanup.validator)
        self.run = run
        runIndices = pending
        isCleaning = true
        prioritizeVisible()
        runTask = Task { [weak self] in
            _ = try? await run.run { [weak self] items in await self?.settle(items, from: run) }
            self?.runFinished(run)
        }
    }

    /// Deterministic first: paragraphs that already read as sentences (manual captions, YouTube's
    /// punctuated auto captions) are tidied by rules at once and never sent to the model, which
    /// would only rewrite them slowly. Works without the model too.
    private func settleByRules() {
        var changed = false
        for index in cleaned.indices where cleaned[index] == nil && TranscriptFillerRules.isPunctuated(originals[index]) {
            cleaned[index] = TranscriptCleanup.polish(TranscriptFillerRules.apply(originals[index]))
            changed = true
        }
        guard changed else { return }
        log("rules settled \(cleaned.filter { $0 != nil }.count)/\(originals.count)")
        revision += 1
        store.save(TranscriptCleanupRecord(sourceDigest: TranscriptCleanupStore.digest(originals), texts: cleaned,
                                           instructionVersion: TranscriptCleanup.instructionVersion),
                   videoID: videoID)
        objectWillChange.send()
    }

    private func prioritizeVisible() {
        guard let run, let visibleParagraphs else { return }
        let positions = runIndices.indices.filter { visibleParagraphs.contains(runIndices[$0]) }
        Task { await run.prioritize(positions) }
    }

    private func settle(_ items: [CleanedItem], from finishedRun: ChunkedTextCleanup) {
        guard finishedRun === run else { return }
        log("settled \(items.map { "\($0.index):\($0.fallback.map { String(describing: $0) } ?? "clean")" }.joined(separator: " "))")
        var changed = false
        for item in items where item.isSettled && item.index < runIndices.count {
            cleaned[runIndices[item.index]] = item.isCleaned ? TranscriptCleanup.polish(item.text) : item.text
            changed = true
        }
        guard changed else { return }
        retryDelay = firstRetryDelay
        revision += 1
        store.save(TranscriptCleanupRecord(sourceDigest: TranscriptCleanupStore.digest(originals), texts: cleaned,
                                           instructionVersion: TranscriptCleanup.instructionVersion),
                   videoID: videoID)
        objectWillChange.send()
    }

    /// Done, or stopped because the model became unavailable (the app left the front, rate
    /// limit): the rest resumes on the next foreground or open.
    private func runFinished(_ finishedRun: ChunkedTextCleanup) {
        guard finishedRun === run else { return }
        log("run ended, \(cleaned.filter { $0 != nil }.count)/\(originals.count) saved")
        run = nil
        runTask = nil
        isCleaning = false
        scheduleRetryIfNeeded()
    }

    /// The model said it was unavailable while the reader is still open and in front (a
    /// background trip retries on its own via didBecomeActive): try again after a growing wait.
    private func scheduleRetryIfNeeded() {
        guard isEnabled, isOpen, canClean, !isComplete, retryTask == nil else { return }
        let delay = retryDelay
        log("retry in \(delay)")
        retryDelay = min(retryDelay * 2, Self.maxRetryDelay)
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil
            self.resumeIfNeeded()
        }
    }
}

/// Holds a task and cancels it on deinit (nonisolated, so a main-actor owner's teardown works).
private final class CancelOnDeinit: @unchecked Sendable {
    var task: Task<Void, Never>?
    deinit { task?.cancel() }
}
