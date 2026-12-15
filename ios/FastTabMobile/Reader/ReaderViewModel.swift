import SwiftUI
import Combine
import IndieTranscripts
import FastTabSync
import os

/// State & business logic for a single reader session.
/// Drives `ReaderView` via `@StateObject`.
@MainActor
public final class ReaderViewModel: ObservableObject {

    // MARK: - Published State

    public enum LoadState: Equatable {
        case idle
        case extracting
        case loaded(ReaderArticle)
        case failed(Error)

        public static func == (lhs: LoadState, rhs: LoadState) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle):
                return true
            case (.extracting, .extracting):
                return true
            case (.loaded(let a), .loaded(let b)):
                return a == b
            case (.failed(let e1), .failed(let e2)):
                return e1.localizedDescription == e2.localizedDescription
            default:
                return false
            }
        }
    }

    public var isFailed: Bool {
        if case .failed = loadState { return true }
        return false
    }

    /// True when extraction failed on an X Article; the view shows Safari Reader instead.
    public var needsSafariReader: Bool {
        guard case .failed(let error) = loadState,
              let extraction = error as? ReaderExtractor.ExtractionError,
              case .xArticleUnavailable = extraction else { return false }
        return true
    }

    /// Why a YouTube transcript couldn't be shown; the view shows it with "Open in YouTube".
    var transcriptFailure: TranscriptReaderError? {
        guard case .failed(let error) = loadState else { return nil }
        return error as? TranscriptReaderError
    }

    /// Corner YouTube player on a transcript page. The page reports changes it makes itself
    /// (a timestamp tap opens it) through `videoVisibilityChanged`.
    @Published var isVideoVisible = false

    /// The page has laid out, placed its open position and painted (its `ready` message).
    /// Until then the reader covers it with `ReaderOpeningPlaceholder`.
    @Published private(set) var isPageShown = false

    func pageDidShow() {
        if !isPageShown { isPageShown = true }
    }

    /// Set by the web view: reads the page's current selection as a serialized range, on demand
    /// (when the user taps a highlight colour), instead of the page sending it on every
    /// handle-drag tick.
    var selectionRangeProvider: ((@escaping (String) -> Void) -> Void)?

    /// Transcript player size: Corner (false) or Large, full-width pinned at the top.
    /// Chosen on the player itself; persisted so the next transcript page opens the same way.
    private(set) var isVideoLarge = UserDefaults.standard.bool(forKey: ReaderViewModel.videoLargeKey)
    private static let videoLargeKey = "reader.transcriptVideoLarge"

    @Published public var loadState: LoadState = .idle {
        didSet {
            // Count words as soon as a tracked article is on screen, off the main thread.
            if case .loaded(let article) = loadState {
                // Tracked: the daily goal loads once the word count lands. Untracked: the
                // article adds nothing, the bar just shows today so far.
                if statsRecorder.isTracked(url) { startWordCountIfNeeded(article) } else { loadDailyGoal(articleWords: 0) }
            }
            if case .loaded(let article) = loadState { setUpTranscriptCleanup(for: article) }
        }
    }

    /// On-device clean-up of a transcript page; nil for articles. Its changes re-render the
    /// reader (forwarded), which pushes swapped paragraphs to the page.
    private(set) var transcriptCleanup: TranscriptCleanupSession?
    private var transcriptCleanupCancellable: AnyCancellable?
    /// Builds the clean-up session for tests (fake model, temp store).
    private let makeTranscriptCleanup: (_ videoID: String, _ originals: [String]) -> TranscriptCleanupSession
    /// Titles a transcript's numbered sections in the background; nil for articles.
    private(set) var chapterTitler: TranscriptChapterTitler?
    private var chapterTitlerCancellable: AnyCancellable?
    private let makeChapterTitler: (_ videoID: String, _ originals: [String], _ headings: [TranscriptHeading]) -> TranscriptChapterTitler
    /// Current reading scroll progress [0.0 – 1.0]. Not @Published to prevent redundant
    /// SwiftUI view-graph invalidations and main-thread re-renders during active scrolling.
    public var scrollProgress: Double = 0.0
    @Published public var highlights: [ReaderHighlight] = []
    /// Live mirror of `ReaderReadingSettingsStore.shared.settings`. Mutate through
    /// `readingSettings` (the store) so changes persist + sync via iCloud KVS.
    @Published public var readerSettings: ReaderReadingSettings = ReaderReadingSettingsStore.shared.settings
    /// Backwards-compatible accessor for the article font size in pts (CSS variable).
    public var fontSize: Int { readerSettings.fontSize }
    @Published public var pendingHighlightToApply: ReaderHighlight? = nil
    @Published public var highlightToRemoveID: String? = nil
    @Published public var pendingClearAllHighlights: Bool = false
    /// Highlights on this page with an open comment thread: the page marks them 💬.
    @Published public private(set) var commentedHighlightIDs: Set<String> = []
    /// Today's reading against the daily word goal, for the page's second progress bar.
    /// Set once per loaded article; the page adds this session's new ground itself.
    @Published public private(set) var dailyGoal: ReaderDailyGoal?
    /// Bottom-panel rings. Refreshed with the capped progress writes, never per scroll tick.
    let ring = ReaderRingState()
    private func refreshRing() {
        ring.update(ReaderRingModel(articleProgress: scrollProgress, goal: dailyGoal),
                    popup: ReaderRingsPopupModel(articleProgress: scrollProgress, goal: dailyGoal))
    }
    private var dailyGoalTask: Task<Void, Never>?

    // MARK: - Inputs

    public let url: URL
    public let title: String
    /// Highlight to scroll to and flash on load, set when opened from `HighlightsListView`
    /// or the Read tab's Recent Highlights carousel. `nil` restores the last scroll position instead.
    public let focusHighlightID: String?

    // MARK: - Dependencies (lazy so init is nonisolated-safe)

    private var progressStore: ReaderReadingProgress { .shared }
    /// Counts a reread once per session (`ReadSession`); armed by `loadInitialState` with the
    /// restored position, so it never counts before the reader has opened.
    private var readSession = ReadSession(startProgress: 1)
    private var highlightStore: ReaderHighlightStore { .shared }
    private var articleCache: ReaderArticleCache { .shared }
    private var settingsStore: ReaderReadingSettingsStore { .shared }
    private let statsRecorder: ReadingStatsRecorder
    /// How long an article that fits on one screen must stay visible before it counts as read
    /// to the end. Nothing to scroll means no scroll progress, so this stands in for it; the
    /// dwell keeps an instant open-and-back from counting.
    private let fitsOnScreenDwell: Duration
    private var fitsOnScreenDwellTask: Task<Void, Never>?
    /// Words in the loaded article, counted once per extraction (off the main thread) for stats.
    private var articleWordCount: Int?
    private var wordCountTask: Task<Void, Never>?
    private var settingsCancellable: AnyCancellable?
    private var commentsCancellable: AnyCancellable?
    private let route: ReaderContentRoute
    private let transcriptLoader: YouTubeTranscriptLoader

    // MARK: - Init

    public convenience init(url: URL, title: String, focusHighlightID: String? = nil) {
        self.init(url: url, title: title, focusHighlightID: focusHighlightID, statsRecorder: nil)
    }

    /// `statsRecorder` `nil` uses `ReadingStatsRecorder.shared`. Tests pass their own so they
    /// never write to the real reading log.
    init(url: URL, title: String, focusHighlightID: String? = nil,
         statsRecorder: ReadingStatsRecorder?, fitsOnScreenDwell: Duration = .seconds(4),
         transcriptLoader: YouTubeTranscriptLoader? = nil,
         makeTranscriptCleanup: ((String, [String]) -> TranscriptCleanupSession)? = nil,
         makeChapterTitler: ((String, [String], [TranscriptHeading]) -> TranscriptChapterTitler)? = nil) {
        self.makeTranscriptCleanup = makeTranscriptCleanup ?? { TranscriptCleanupSession(videoID: $0, originals: $1) }
        self.makeChapterTitler = makeChapterTitler ?? { TranscriptChapterTitler(videoID: $0, paragraphs: $1, headings: $2) }
        self.route = ReaderContentRoute.route(for: url)
        self.transcriptLoader = transcriptLoader ?? .live
        self.url = url
        self.title = title
        self.focusHighlightID = focusHighlightID
        self.statsRecorder = statsRecorder ?? .shared
        self.fitsOnScreenDwell = fitsOnScreenDwell
        self.readerSettings = settingsStore.settings
        settingsCancellable = settingsStore.$settings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.readerSettings = $0 }
        commentsCancellable = ReaderCommentThreads.shared.$threadsByHighlightID
            .receive(on: DispatchQueue.main)
            .sink { [weak self] threads in
                let open = Set(threads.filter { $0.value.state == .open }.keys)
                if self?.commentedHighlightIDs != open { self?.commentedHighlightIDs = open }
            }
    }

    /// Called from `ReaderView.onAppear` — safe to record history side-effects here.
    public func loadInitialState() {
        LastOpenedStore.shared.recordOpened(url: url, title: title)
        // Fresh and finished articles open at the top; part-read ones resume (`ReaderOpenPosition`).
        // The stored value is left as is until the reader actually scrolls.
        scrollProgress = ReaderOpenPosition.start(savedProgress: progressStore.progress(for: url))
        lastPersistedProgress = scrollProgress
        refreshRing()
        readSession = ReadSession(startProgress: scrollProgress)
        statsRecorder.beginReading(url: url, savedProgress: scrollProgress)
        highlights = highlightStore.highlights(for: url)
        ReaderCommentThreads.shared.load(highlights)

        // Instant load if the article is already in memory; the disk tier is read
        // off the main thread in `extractIfNeeded`.
        if case .idle = loadState, let cached = accepted(articleCache.memoryArticle(for: url)) {
            loadState = .loaded(cached)
            refreshQuietlyIfStale(cached)
        }
    }

    // MARK: - Extraction

    public func extractIfNeeded(force: Bool = false) async {
        if !force {
            if case .loaded = loadState { return }
            if let cached = accepted(await articleCache.loadArticle(for: url)) {
                if case .loaded = loadState { return }
                loadState = .loaded(cached)
                refreshQuietlyIfStale(cached)
                return
            }
            guard case .idle = loadState else { return }
        }

        loadState = .extracting
        do {
            let article = try await loadArticle()
            articleCache.save(article)
            articleWordCount = nil
            dailyGoal = nil  // hide, not jump back, until the fresh word count reloads it
            wordCountTask?.cancel()
            wordCountTask = nil
            loadState = .loaded(article)
        } catch {
            loadState = .failed(error)
        }
    }

    private var quietRefreshTask: Task<Void, Never>?

    /// A cached article older than a day opens at once, then is re-fetched in the background and
    /// the cache updated for the NEXT open. The open article is never swapped, so the reading
    /// position cannot jump. Offline, failed or much-shorter results (paywall teaser) change nothing.
    private func refreshQuietlyIfStale(_ cached: ReaderArticle) {
        guard quietRefreshTask == nil, url != ReaderSampleArticle.url,
              articleCache.needsRefresh(cached) else { return }
        quietRefreshTask = Task { [weak self] in
            guard let self else { return }
            defer { quietRefreshTask = nil }
            guard let fresh = try? await loadArticle(),
                  ReaderArticleCache.shouldAcceptRefresh(old: cached, new: fresh) else { return }
            articleCache.save(fresh)
        }
    }

    private func loadArticle() async throws -> ReaderArticle {
        switch route {
        case .article:
            if url == ReaderSampleArticle.url, let sample = ReaderSampleArticle.article() { return sample }
            return try await ReaderExtractor.shared.extract(url: url)
        case .youtubeTranscript(let videoID):
            do {
                return try await transcriptLoader.article(url: url, videoID: videoID, title: title)
            } catch {
                throw TranscriptReaderError(error)
            }
        }
    }

    /// The cache entry, unless it came from the other pipeline (a Readability page cached
    /// for a YouTube link before transcripts existed).
    private func accepted(_ cached: ReaderArticle?) -> ReaderArticle? {
        // The guide's sample (saved to Saved, or opened again later) always shows the
        // bundled article, never an extraction of the live home page at the same URL.
        if url == ReaderSampleArticle.url, let sample = ReaderSampleArticle.article() { return sample }
        guard let cached else { return nil }
        let isTranscriptRoute = route != .article
        return (cached.youtubeVideoID != nil) == isTranscriptRoute ? cached : nil
    }

    // MARK: - Transcript clean-up

    /// A new transcript (first load or reload) gets a fresh session; the same one keeps it.
    private func setUpTranscriptCleanup(for article: ReaderArticle) {
        guard let videoID = article.youtubeVideoID else { return }
        let originals = TranscriptArticleBuilder.paragraphTexts(fromHTML: article.content)
        if let current = transcriptCleanup, current.videoID == videoID, current.originals == originals { return }
        setUpChapterTitler(videoID: videoID, originals: originals, html: article.content)
        transcriptCleanup?.close()
        let session = makeTranscriptCleanup(videoID, originals)
        transcriptCleanup = session
        transcriptCleanupCancellable = session.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
        if isReaderOpen { session.open() }
    }

    private func setUpChapterTitler(videoID: String, originals: [String], html: String) {
        chapterTitler?.close()
        let headings = TranscriptArticleBuilder.headings(fromHTML: html)
        guard headings.contains(where: { $0.source == .numbered }) else {
            chapterTitler = nil
            chapterTitlerCancellable = nil
            return
        }
        let titler = makeChapterTitler(videoID, originals, headings)
        chapterTitler = titler
        chapterTitlerCancellable = titler.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
        if isReaderOpen { titler.open() }
    }

    private var isReaderOpen = false

    /// The reader is on screen: clean-up runs (and resumes when the app comes back to front).
    func readerDidOpen() {
        isReaderOpen = true
        transcriptCleanup?.open()
        chapterTitler?.open()
    }

    func readerDidClose() {
        isReaderOpen = false
        transcriptCleanup?.close()
        chapterTitler?.close()
    }

    func transcriptParagraphsVisible(first: Int, last: Int) {
        guard first <= last else { return }
        transcriptCleanup?.paragraphsVisible(first...last)
    }

    func videoVisibilityChanged(_ visible: Bool) {
        if isVideoVisible != visible { isVideoVisible = visible }
    }

    func videoSizeChanged(large: Bool) {
        isVideoLarge = large
        UserDefaults.standard.set(large, forKey: Self.videoLargeKey)
    }

    /// Forces re-extraction of the article from the web, updating the cache.
    public func reloadArticle() async {
        await extractIfNeeded(force: true)
    }

    // MARK: - Scroll Progress

    private var pendingPersistTask: Task<Void, Never>?
    /// Scrolling persists progress at most this often (trailing write of the latest value).
    /// Each persist rewrites the progress store, the recents and the FastTab List, publishes
    /// the list (re-rendering the reader) and queues a CloudKit send — per 300 ms debounce or
    /// per finished flick that kept the phone busy (and warm) for a whole reading session.
    /// Leaving the reader or the app still flushes immediately.
    var progressPersistInterval: Duration = .seconds(3)

    /// Progress written by the last persist; unchanged values are never rewritten.
    private var lastPersistedProgress: Double?
    /// Writes that reached the stores (tests count them).
    private(set) var persistCount = 0

    public func updateScrollProgress(_ progress: Double, immediate: Bool = false) {
        scrollProgress = progress
        if readSession.record(progress: progress) {
            ReaderReadCounts.shared.increment(url, announce: false)   // told on close
            SavedOnIPhoneStore.shared.recordFinishedRead(url: url, announce: false)   // told on close
        }
        if immediate && progress >= 0.999 {
            // Reached the end: record it now, once. The page reports a finished gesture
            // (scrollend) every time the user flicks near the bottom; those repeats carry the
            // same value and are skipped in `persistProgressNow`.
            persistProgressNow(statsFlush: false)
        } else {
            schedulePersist()
        }
    }

    /// Throttle, not debounce: a pending write is kept (it persists the newest `scrollProgress`
    /// when it fires), so continuous scrolling still saves every `progressPersistInterval`.
    private func schedulePersist() {
        guard pendingPersistTask == nil else { return }
        let interval = progressPersistInterval
        pendingPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, let self else { return }
            self.persistProgressNow(statsFlush: false)
        }
    }

    /// Waits for the pending throttled write, if any, to run. Lets tests check the throttle
    /// without racing a wall-clock sleep against a busy main actor.
    func waitForPendingPersist() async {
        await pendingPersistTask?.value
    }

    /// Flushes any pending progress persistence immediately (e.g. on view dismiss/disappear)
    public func flushPendingProgress() {
        cancelFitsOnScreenDwell()
        persistProgressNow(statsFlush: true)
        // Saves made while reading were quiet (no re-render of the feed/widget under the
        // reader); the reader is leaving, so the app-wide stores tell their screens once now.
        progressStore.announcePendingChanges()
        LastOpenedStore.shared.announcePendingChanges()
        SavedOnIPhoneStore.shared.announcePendingChanges()
        ReaderReadCounts.shared.announcePendingChanges()
    }

    /// Reported by the reader page whenever its content starts or stops fitting the viewport
    /// (load, images, font changes, back from background). Fitting for `fitsOnScreenDwell`
    /// counts as reading to the end.
    public func contentFitsViewportChanged(_ fits: Bool) {
        cancelFitsOnScreenDwell()
        guard fits else { return }
        let dwell = fitsOnScreenDwell
        fitsOnScreenDwellTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: dwell)
            guard !Task.isCancelled, let self else { return }
            self.fitsOnScreenDwellTask = nil
            self.updateScrollProgress(1, immediate: true)
        }
    }

    private func cancelFitsOnScreenDwell() {
        fitsOnScreenDwellTask?.cancel()
        fitsOnScreenDwellTask = nil
    }

    private func persistProgressNow(statsFlush: Bool) {
        let signpost = ReaderScrollSignpost.begin("persistProgress")
        defer { ReaderScrollSignpost.end("persistProgress", signpost) }
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        // Same value as the last write: nothing to store. Leaving the reader still flushes
        // the stats ledger.
        if lastPersistedProgress == scrollProgress {
            if statsFlush { recordReadingStats(progress: scrollProgress, isFlush: true) }
            return
        }
        lastPersistedProgress = scrollProgress
        persistCount += 1
        refreshRing()
        // Quiet while the reader is open: announcing re-rendered the whole Read feed and
        // rebuilt the widget snapshot on main at every scroll stop (45-90 ms, xctrace on the
        // 16e, 2026-12-12). `flushPendingProgress` announces once when the reader leaves.
        progressStore.set(progress: scrollProgress, for: url, title: title, announce: false)
        LastOpenedStore.shared.updateProgress(url: url, progress: scrollProgress, announce: false)
        SavedOnIPhoneStore.shared.recordProgress(url: url, progress: scrollProgress, announce: false)
        recordReadingStats(progress: scrollProgress, isFlush: statsFlush)
    }

    /// Stats only count once the article is on screen: before that, progress is a restored
    /// position, not reading. Until the word count lands nothing is recorded, and the ledger
    /// keeps the unrecorded ground for the next update.
    private func recordReadingStats(progress: Double, isFlush: Bool) {
        guard case .loaded(let article) = loadState, statsRecorder.isTracked(url) else { return }
        guard let wordCount = articleWordCount else {
            startWordCountIfNeeded(article)
            return
        }
        statsRecorder.recordProgress(url: url, title: title, progress: progress, wordCount: wordCount, isFlush: isFlush)
    }

    private func startWordCountIfNeeded(_ article: ReaderArticle) {
        guard wordCountTask == nil else { return }
        wordCountTask = Task { [weak self] in
            let wordCount = await Task.detached(priority: .utility) { article.readingWordCount }.value
            guard !Task.isCancelled, let self else { return }
            self.articleWordCount = wordCount
            self.recordReadingStats(progress: self.scrollProgress, isFlush: false)
            self.loadDailyGoal(articleWords: wordCount)
        }
    }

    /// After the page reloads (content process killed): hide the bar, re-take today's snapshot.
    func reloadDailyGoal() {
        dailyGoal = nil
        loadDailyGoal(articleWords: statsRecorder.isTracked(url) ? (articleWordCount ?? 0) : 0)
    }

    private func loadDailyGoal(articleWords: Int) {
        dailyGoalTask?.cancel()
        dailyGoalTask = Task { [weak self] in
            guard let self else { return }
            let today = await self.statsRecorder.todayProgress(for: self.url)
            guard !Task.isCancelled else { return }
            self.dailyGoal = ReaderDailyGoal(
                wordsToday: today.wordsToday, articleWords: articleWords,
                highWater: today.highWater, goal: ReadingGoal.dailyWords,
                wordsThisWeek: today.wordsThisWeek
            )
            self.refreshRing()
        }
    }

    // MARK: - Highlights

    public func commitHighlight(selectedText: String, serializedRange: String, color: HighlightColor) {
        let h = ReaderHighlight(
            urlKey: url.readerCanonicalKey,
            selectedText: selectedText,
            color: color,
            serializedRange: serializedRange,
            title: highlightTitle,
            urlString: url.absoluteString
        )
        highlightStore.add(h)
        statsRecorder.recordHighlight(url: url, title: title)
        highlights = highlightStore.highlights(for: url)
        pendingHighlightToApply = h
    }

    /// The opening title can be a bare host (`x.com`); the extracted article's title is the real one.
    private var highlightTitle: String {
        guard ReaderHighlightTitleResolver.isPlaceholder(title, for: url),
              case .loaded(let article) = loadState,
              !ReaderHighlightTitleResolver.isPlaceholder(article.title, for: url) else { return title }
        return article.title
    }

    public func removeHighlight(id: String) {
        highlightStore.remove(id: id, url: url)
        highlights = highlightStore.highlights(for: url)
        highlightToRemoveID = id
    }

    public func clearAllHighlights() {
        highlightStore.removeAll(for: url)
        highlights = []
        pendingClearAllHighlights = true
    }

    // MARK: - Reading Settings (persisted + iCloud-synced via the store)

    public func increaseFontSize() { settingsStore.setFontSize(fontSize + 2) }
    public func decreaseFontSize() { settingsStore.setFontSize(fontSize - 2) }
}

