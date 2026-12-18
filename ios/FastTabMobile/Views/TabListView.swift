import SwiftUI
import TipKit
import IndieMotion
import FastTabSync

public enum TabSortMode: String, CaseIterable, Identifiable {
    case recent = "Recent"
    case domain = "Domain"
    case windows = "Windows"

    public var id: String { rawValue }
}

public struct TabListView: View {
    @ObservedObject var localCache = LocalCache.shared
    public let device: SyncedDevice?

    @State private var searchText: String = ""
    @State private var searchResults = SearchResults()
    @State private var sortMode: TabSortMode = .recent
    @State private var selectedBrowserURL: URL?
    /// Search shows a URL under Tabs, Bookmarks and History at once: each section is its own
    /// zoom scope, and the browser/reader zooms out of the row actually tapped.
    @State private var browserZoomScope: String?
    private static let bookmarksZoomScope = "search-bookmarks"
    private static let historyZoomScope = "search-history"
    @State private var readerItem: ReaderNavigationItem?
    /// Tabs the user asked to close, each tied to the command that carries the
    /// request. View-local because the association is view-local; every *outcome*
    /// is read back from `LocalCache` so a row is only ever hidden while the
    /// close is genuinely still on its way or genuinely done.
    @State private var pendingCloses: [PendingTabClose] = []
    private let swipeToCloseTabTip = SwipeToCloseTabTip()
    @State private var toast: String?
    /// The tab awaiting a "save as bookmark" destination. Drives the same
    /// `BookmarkMovePicker` the bookmarks tree uses; on confirm the tab's URL
    /// is saved into the picked folder on the tab's own Mac.
    @State private var tabSaveRequest: TabSaveRequest?
    /// The tab that was just saved (folder bookmark or FastTab list) and now
    /// awaits the always-asked "Also close this tab?" answer.
    @State private var closeOfferTab: SyncedTab?
    /// Set by the folder picker while it is still closing; promoted to `closeOfferTab` on dismiss.
    @State private var tabAwaitingCloseOffer: SyncedTab?
    /// Organize mode: rows show an inline recommended folder + Bookmark button.
    @State private var isOrganizeMode = false
    @ObservedObject private var folderRecommender = TabFolderRecommender.shared

    public init(device: SyncedDevice? = nil) {
        self.device = device
    }

    private var activeDevice: SyncedDevice? {
        device ?? localCache.state.connectedMac
    }

    private var visibleTabs: [SyncedTab] {
        let allTabs = localCache.state.tabs
        let filteredByDevice: [SyncedTab]
        if let targetDevice = activeDevice {
            filteredByDevice = allTabs.filter { $0.deviceID == targetDevice.id }
        } else {
            filteredByDevice = allTabs
        }
        return filteredByDevice.filter { !hiddenTabIDs.contains($0.id) }
    }

    // MARK: - Close requests in flight

    /// The live outcome of one close request, or `nil` if its command is no
    /// longer on record (cancelled, or aged out of the history) — in which case
    /// nothing is known and nothing may stay hidden.
    private func progress(for pending: PendingTabClose) -> CommandProgress? {
        guard let command = localCache.state.sentCommands.first(where: { $0.id == pending.commandID }) else {
            return nil
        }
        return CommandProgress.of(
            command: command,
            delivery: localCache.delivery(forCommandID: pending.commandID)
        )
    }

    private var trackedCloses: [TrackedTabClose] {
        pendingCloses.compactMap { pending in
            guard let progress = progress(for: pending) else { return nil }
            return TrackedTabClose(close: pending, progress: progress)
        }
    }

    /// A row disappears only while the close is still travelling or has actually
    /// happened. A failure — refused, expired, or a tab the Mac could not find —
    /// puts it straight back, because the tab is still open over there.
    private var hiddenTabIDs: Set<String> {
        Set(trackedCloses.filter { !$0.progress.isFailure }.map(\.close.tabID))
    }

    /// Drops requests nothing can display any more: the Mac confirmed the close
    /// and the tab has since left the synced list, or the command itself is gone.
    private func pruneFinishedCloses() {
        let liveTabIDs = Set(localCache.state.tabs.map(\.id))
        pendingCloses.removeAll { pending in
            guard let progress = progress(for: pending) else { return true }
            return progress.stage == .succeeded && !liveTabIDs.contains(pending.tabID)
        }
    }

    // Combined search results
    //
    // Folding every title/URL across all tabs, bookmarks and history is too heavy
    // for the main thread (it used to run several times per keystroke), so matching
    // happens once per query, off-main, after a short typing pause. The body only
    // reads the finished `searchResults`.
    private struct SearchResults: Sendable {
        var tabs: [SyncedTab] = []
        var bookmarks: [(blob: SyncedBookmarkBlob, item: SyncedBookmarkItem)] = []
        var history: [(slice: SyncedHistorySlice, entry: SyncedHistoryEntry)] = []
    }

    private struct SearchKey: Equatable {
        let text: String
        let syncedAt: Date?
        let deviceID: String?
    }

    private var searchKey: SearchKey {
        SearchKey(
            text: searchText.trimmingCharacters(in: .whitespacesAndNewlines),
            syncedAt: localCache.state.lastSyncedAt,
            deviceID: activeDevice?.id
        )
    }

    private nonisolated static func computeSearch(
        _ q: String, state: CachedSyncState, deviceID: String?
    ) -> SearchResults {
        guard !q.isEmpty else { return SearchResults() }
        let search = SyncSearchQuery(q)
        var out = SearchResults()
        out.tabs = state.tabs.filter { tab in
            (deviceID == nil || tab.deviceID == deviceID) && search.matches(title: tab.title, url: tab.url)
        }
        for blob in state.bookmarkBlobs where deviceID == nil || blob.deviceID == deviceID {
            for bm in blob.bookmarks where search.matches(title: bm.title, url: bm.url) {
                out.bookmarks.append((blob, bm))
            }
        }
        for slice in state.historySlices where deviceID == nil || slice.deviceID == deviceID {
            for entry in slice.entries where search.matches(title: entry.title, url: entry.url) {
                out.history.append((slice, entry))
            }
        }
        return out
    }

    private func refreshSearchResults(for key: SearchKey) async {
        guard !key.text.isEmpty else { searchResults = SearchResults(); return }
        // Typing pause: a newer keystroke cancels this task before any work starts.
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }
        let state = localCache.state
        let found = await Task.detached(priority: .userInitiated) {
            Self.computeSearch(key.text, state: state, deviceID: key.deviceID)
        }.value
        guard !Task.isCancelled else { return }
        searchResults = found
    }

    private var matchingTabs: [SyncedTab] {
        let hidden = hiddenTabIDs
        return hidden.isEmpty ? searchResults.tabs : searchResults.tabs.filter { !hidden.contains($0.id) }
    }

    private var matchingBookmarks: [(blob: SyncedBookmarkBlob, item: SyncedBookmarkItem)] {
        searchResults.bookmarks
    }

    private var matchingHistory: [(slice: SyncedHistorySlice, entry: SyncedHistoryEntry)] {
        searchResults.history
    }

    /// A tab awaiting a "save as bookmark" destination. Wraps the tab so the
    /// destination picker can be presented as an `Identifiable` sheet item.
    private struct TabSaveRequest: Identifiable {
        let tab: SyncedTab
        var id: String { tab.id }
    }

    // Grouping for Windows mode
    private struct WindowTabGroup: Identifiable {
        let id: String
        let browser: String
        let window: String
        let tabs: [SyncedTab]
    }

    private var tabsByBrowserAndWindow: [WindowTabGroup] {
        var groups: [String: [SyncedTab]] = [:]
        for tab in visibleTabs {
            let winName = tab.windowName ?? ""
            let winLabel = winName.isEmpty ? "Window \(tab.windowIndex ?? 1)" : winName
            let key = "\(tab.browserName) — \(winLabel)"
            groups[key, default: []].append(tab)
        }

        return groups.map { key, tabs in
            let parts = key.split(separator: "—", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            let browser = parts.first ?? "Browser"
            let window = parts.count > 1 ? parts[1] : "Window"
            let sortedTabs = tabs.sorted { ($0.tabIndex ?? 0) < ($1.tabIndex ?? 0) }
            return WindowTabGroup(id: key, browser: browser, window: window, tabs: sortedTabs)
        }.sorted { ($0.browser, $0.window) < ($1.browser, $1.window) }
    }

    // Grouping for Domain mode
    private struct DomainTabGroup: Identifiable {
        let id: String
        let domain: String
        let tabs: [SyncedTab]
    }

    private var tabsByDomain: [DomainTabGroup] {
        var groups: [String: [SyncedTab]] = [:]
        for tab in visibleTabs {
            let host = URL(string: tab.url)?.host() ?? "other"
            groups[host, default: []].append(tab)
        }

        return groups.map { domain, tabs in
            let sortedTabs = tabs.sorted {
                ($0.title.isEmpty ? $0.url : $0.title).localizedCaseInsensitiveCompare(
                    $1.title.isEmpty ? $1.url : $1.title
                ) == .orderedAscending
            }
            return DomainTabGroup(id: domain, domain: domain, tabs: sortedTabs)
        }.sorted {
            $0.domain.localizedCaseInsensitiveCompare($1.domain) == .orderedAscending
        }
    }

    public var body: some View {
        Group {
            if !searchText.isEmpty {
                combinedSearchResultsView
            } else {
                tabListMainView
            }
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search tabs, bookmarks, history…")
        .safeAreaInset(edge: .top, spacing: 0) {
            // Root Tabs tab only: a per-Mac list pushed from Devices is already scoped.
            if device == nil {
                SyncWarningBanner()
            }
        }
        .safeAreaInset(edge: .bottom) {
            if searchText.isEmpty && !visibleTabs.isEmpty {
                FloatingTabSortBar(sortMode: $sortMode)
                    .padding(.bottom, DS.Space.sm)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(isOrganizeMode ? "Done" : "Organize") {
                    withAnimation { isOrganizeMode.toggle() }
                }
                .foregroundStyle(DS.Tint.action)
            }
        }
        .task(id: searchKey) { await refreshSearchResults(for: searchKey) }
        .onChange(of: localCache.state.tabs.count) {
            pruneFinishedCloses()
        }
        .fullScreenCover(item: $selectedBrowserURL) { url in
            InAppBrowserView(url: url)
                .readerZoomDestination(url: url, scope: browserZoomScope)
                .ignoresSafeArea()
        }
        .readerPresentation(item: $readerItem) { item in
            ReaderView(url: item.url, title: item.title, focusHighlightID: item.focusHighlightID)
        }
        .sheet(item: $tabSaveRequest, onDismiss: {
            // Offer only once the picker has finished closing; a dialog raised
            // while a sheet is dismissing is silently dropped by SwiftUI.
            closeOfferTab = tabAwaitingCloseOffer
            tabAwaitingCloseOffer = nil
        }) { request in
            BookmarkMovePicker(sourceDeviceID: request.tab.deviceID, title: "Save to…") { destination in
                saveTabAsBookmark(request.tab, to: destination)
                tabAwaitingCloseOffer = request.tab
            }
        }
        .confirmationDialog(
            "Also close this tab?",
            isPresented: Binding(get: { closeOfferTab != nil }, set: { if !$0 { closeOfferTab = nil } }),
            titleVisibility: .visible,
            presenting: closeOfferTab
        ) { tab in
            Button("Close Tab on Mac", role: .destructive) { requestClose(of: tab) }
            Button("Keep Open", role: .cancel) {}
        } message: { tab in
            Text(Self.displayTitle(for: tab))
        }
        .dsToast($toast, bottomInset: DS.Space.floatingBarClearance)
    }

    @ViewBuilder
    private var tabListMainView: some View {
        if visibleTabs.isEmpty {
            ScrollView {
                DSEmptyState(
                    "No Open Tabs",
                    systemImage: "macwindow.on.rectangle",
                    message: "Open tabs on your Mac browsers will sync here automatically."
                ) {
                    if localCache.state.connectedMac == nil {
                        OnboardingShortcutButton(shortcut: .connectMac)
                    }
                }
                .padding(.top, 60)
            }
            .dsCanvas()
            .refreshable {
                await SyncConsumer.shared.refreshNow()
            }
        } else {
            List {
                if !trackedCloses.isEmpty {
                    Section {
                        PendingTabCloseStrip(tracked: trackedCloses) { close in
                            pendingCloses.removeAll { $0.tabID == close.tabID }
                        }
                        .listRowInsets(EdgeInsets(top: DS.Space.sm, leading: DS.Space.gutter, bottom: DS.Space.sm, trailing: DS.Space.gutter))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }

                TipView(swipeToCloseTabTip)
                    .fastTabTipStyle()
                    .listRowInsets(EdgeInsets(top: DS.Space.sm, leading: 0, bottom: DS.Space.sm, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                SearchEveryMacTipRow()

                switch sortMode {
                case .recent:
                    ForEach(visibleTabs) { tab in
                        tabRow(tab)
                    }
                    .dsListRow()
                case .domain:
                    ForEach(tabsByDomain) { group in
                        Section(header: HStack {
                            Text(group.domain)
                                .font(DS.Font.cardTitle)
                            Spacer()
                            DSCountPill(group.tabs.count)
                        }) {
                            ForEach(group.tabs) { tab in
                                tabRow(tab)
                            }
                        }
                        .dsListRow()
                    }
                case .windows:
                    ForEach(tabsByBrowserAndWindow) { group in
                        Section(header: HStack {
                            Text(group.browser)
                                .font(DS.Font.cardTitle)
                            Spacer()
                            Text(group.window)
                                .font(DS.Font.meta)
                                .foregroundStyle(DS.Style.secondary)
                        }) {
                            ForEach(group.tabs) { tab in
                                tabRow(tab)
                            }
                        }
                        .dsListRow()
                    }
                }
            }
            .listStyle(.insetGrouped)
            .dsListStyle()
            .refreshable {
                await SyncConsumer.shared.refreshNow()
            }
        }
    }

    @ViewBuilder
    private var combinedSearchResultsView: some View {
        let matchingTabs = self.matchingTabs
        let matchingBookmarks = self.matchingBookmarks
        let matchingHistory = self.matchingHistory
        if matchingTabs.isEmpty && matchingBookmarks.isEmpty && matchingHistory.isEmpty {
            ScrollView {
                MotionCard(
                    .emptyState,
                    title: String(localized: "No Matches for \"\(searchText)\""),
                    message: String(localized: "Check spelling or broaden your search keywords.")
                ) { size in
                    NoMatchesMotionArt(size: size)
                }
                .padding(.top, DS.Space.xl)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .dsCanvas()
        } else {
            List {
                if !matchingTabs.isEmpty {
                    Section(header: HStack {
                        Text("Open Tabs")
                            .font(DS.Font.cardTitle)
                        Spacer()
                        DSCountPill(matchingTabs.count)
                    }) {
                        ForEach(matchingTabs) { tab in
                            tabRow(tab, showTypeTag: "Tab")
                        }
                    }
                    .dsListRow()
                }

                if !matchingBookmarks.isEmpty {
                    Section(header: HStack {
                        Text("Bookmarks")
                            .font(DS.Font.cardTitle)
                        Spacer()
                        DSCountPill(matchingBookmarks.count)
                    }) {
                        ForEach(matchingBookmarks, id: \.item.id) { entry in
                            HStack(spacing: DS.Space.md) {
                                Image(systemName: "bookmark.fill")
                                    .foregroundStyle(DS.Tint.bookmark)
                                    .font(.system(size: DS.IconSize.row))

                                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                                    Text(entry.item.title.isEmpty ? entry.item.url : entry.item.title)
                                        .font(.body)
                                        .lineLimit(1)

                                    HStack(spacing: 6) {
                                        if let folder = entry.item.folderPath, !folder.isEmpty {
                                            Text(folder)
                                                .font(.caption2)
                                                .foregroundStyle(DS.Style.secondary)
                                        }
                                        Text(entry.item.url)
                                            .font(DS.Font.meta)
                                            .foregroundStyle(DS.Style.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                            }
                            .readerZoomSource(url: URL(string: entry.item.url))
                            .readerZoomScope(Self.bookmarksZoomScope)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if let url = URL(string: entry.item.url) {
                                    browserZoomScope = Self.bookmarksZoomScope
                                    selectedBrowserURL = url
                                }
                            }
                            .contextMenu {
                                if let url = URL(string: entry.item.url) {
                                    Button {
                                        readerItem = ReaderNavigationItem(url: url, title: entry.item.title,
                                                                          zoomScope: Self.bookmarksZoomScope)
                                    } label: {
                                        Label("Open in Reader", systemImage: "doc.plaintext")
                                    }

                                    Link(destination: url) {
                                        Label("Open in Safari", systemImage: "safari")
                                    }

                                    ShareLink(item: url) {
                                        Label("Share Link", systemImage: "square.and.arrow.up")
                                    }

                                    Button {
                                        UIPasteboard.general.string = entry.item.url
                                        showToastHUD(message: "URL Copied")
                                    } label: {
                                        Label("Copy URL", systemImage: "doc.on.doc")
                                    }

                                    Button {
                                        SyncConsumer.shared.sendOpenOnMac(url: entry.item.url, title: entry.item.title.isEmpty ? nil : entry.item.title)
                                        showToastHUD(message: "Sent to Mac")
                                    } label: {
                                        Label("Open on Mac", systemImage: "laptopcomputer")
                                    }
                                }
                            }
                        }
                    }
                    .dsListRow()
                }

                if !matchingHistory.isEmpty {
                    Section(header: HStack {
                        Text("Recent History")
                            .font(DS.Font.cardTitle)
                        Spacer()
                        DSCountPill(matchingHistory.count)
                    }) {
                        ForEach(matchingHistory, id: \.entry.id) { item in
                            HStack(spacing: DS.Space.md) {
                                Image(systemName: "clock")
                                    .foregroundStyle(DS.Style.secondary)
                                    .font(.system(size: DS.IconSize.row))

                                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                                    Text(item.entry.title.isEmpty ? item.entry.url : item.entry.title)
                                        .font(.body)
                                        .lineLimit(1)

                                    Text(item.entry.url)
                                        .font(DS.Font.meta)
                                        .foregroundStyle(DS.Style.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                            .readerZoomSource(url: URL(string: item.entry.url))
                            .readerZoomScope(Self.historyZoomScope)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if let url = URL(string: item.entry.url) {
                                    browserZoomScope = Self.historyZoomScope
                                    selectedBrowserURL = url
                                }
                            }
                            .contextMenu {
                                if let url = URL(string: item.entry.url) {
                                    Button {
                                        readerItem = ReaderNavigationItem(url: url, title: item.entry.title,
                                                                          zoomScope: Self.historyZoomScope)
                                    } label: {
                                        Label("Open in Reader", systemImage: "doc.plaintext")
                                    }

                                    Link(destination: url) {
                                        Label("Open in Safari", systemImage: "safari")
                                    }

                                    ShareLink(item: url) {
                                        Label("Share Link", systemImage: "square.and.arrow.up")
                                    }

                                    Button {
                                        UIPasteboard.general.string = item.entry.url
                                        showToastHUD(message: "URL Copied")
                                    } label: {
                                        Label("Copy URL", systemImage: "doc.on.doc")
                                    }

                                    Button {
                                        SyncConsumer.shared.sendOpenOnMac(url: item.entry.url, title: item.entry.title.isEmpty ? nil : item.entry.title)
                                        showToastHUD(message: "Sent to Mac")
                                    } label: {
                                        Label("Open on Mac", systemImage: "laptopcomputer")
                                    }
                                }
                            }
                        }
                    }
                    .dsListRow()
                }
            }
            .listStyle(.insetGrouped)
            .dsListStyle()
        }
    }

    @ViewBuilder
    private func tabRow(_ tab: SyncedTab, showTypeTag: String? = nil) -> some View {
        HStack(spacing: DS.Space.md) {
            FaviconView(url: tab.url)

            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                HStack(spacing: 6) {
                    Text(tab.title.isEmpty ? tab.url : tab.title)
                        .font(.body)
                        .lineLimit(1)

                    if tab.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(DS.Tint.pinned)
                    }

                    if tab.isAudible {
                        Image(systemName: tab.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.caption2)
                            .foregroundStyle(DS.Tint.audible)
                    }
                }

                HStack(spacing: 6) {
                    Text(tab.browserName)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(DS.Style.secondary)

                    Text("•")
                        .font(.caption2)
                        .foregroundStyle(DS.Style.secondary)

                    Text(URL(string: tab.url)?.host() ?? tab.url)
                        .font(DS.Font.meta)
                        .foregroundStyle(DS.Style.secondary)
                        .lineLimit(1)
                }

                if isOrganizeMode, let recommendation = folderRecommender.recommendation(for: tab) {
                    TabFolderRecommendationChip(recommendation: recommendation) {
                        bookmarkRecommended(tab, into: recommendation)
                    }
                }
            }
            Spacer()
        }
        .task(id: isOrganizeMode) {
            if isOrganizeMode { folderRecommender.requestIfNeeded(for: tab, state: localCache.state) }
        }
        .readerZoomSource(url: URL(string: tab.url))
        .contentShape(Rectangle())
        .onTapGesture {
            if let url = URL(string: tab.url) {
                browserZoomScope = nil
                selectedBrowserURL = url
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                requestClose(of: tab)
            } label: {
                Label("Close", systemImage: "xmark")
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                tabSaveRequest = TabSaveRequest(tab: tab)
            } label: {
                Label("Save to Folder", systemImage: "folder")
            }
            .tint(DS.Tint.action)

            Button {
                addToFastTabList(tab)
            } label: {
                Label("Add to List", systemImage: "text.badge.plus")
            }
            .tint(DS.Tint.swipeAdd)

            Button {
                UIPasteboard.general.string = tab.url
                showToastHUD(message: "URL Copied")
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }
            .tint(DS.Tint.action)
        }
        .contextMenu {
            if let url = URL(string: tab.url) {
                Button {
                    readerItem = ReaderNavigationItem(url: url, title: tab.title)
                } label: {
                    Label("Open in Reader", systemImage: "doc.plaintext")
                }

                Link(destination: url) {
                    Label("Open in Safari", systemImage: "safari")
                }

                ShareLink(item: url) {
                    Label("Share Link", systemImage: "square.and.arrow.up")
                }

                Button {
                    UIPasteboard.general.string = tab.url
                    showToastHUD(message: "URL Copied")
                } label: {
                    Label("Copy URL", systemImage: "doc.on.doc")
                }

                Button {
                    SyncConsumer.shared.sendOpenOnMac(url: tab.url, title: tab.title.isEmpty ? nil : tab.title)
                    showToastHUD(message: "Sent to Mac")
                } label: {
                    Label("Open on Mac", systemImage: "laptopcomputer")
                }

                Button {
                    tabSaveRequest = TabSaveRequest(tab: tab)
                } label: {
                    Label("Save to Folder", systemImage: "folder")
                }

                Button {
                    addToFastTabList(tab)
                } label: {
                    Label("Add to FastTab List", systemImage: "text.badge.plus")
                }

                Divider()

                Button(role: .destructive) {
                    requestClose(of: tab)
                } label: {
                    Label("Close Tab on Mac", systemImage: "xmark.circle")
                }
            }
        }
    }

    /// Asks the Mac to close a tab, and hides the row only for as long as that
    /// request is genuinely travelling or genuinely done.
    ///
    /// `SyncConsumer.sendCloseTab` returns nothing, so the issued command is
    /// identified by diffing the recorded-command list around the call. Both
    /// sides are on the main actor and the recording is synchronous, so exactly
    /// one new command can appear — or none, when the payload could not be
    /// encoded, which is why the row is never hidden before an id is in hand.
    private func requestClose(of tab: SyncedTab) {
        swipeToCloseTabTip.invalidate(reason: .actionPerformed)
        #if DEMO_MODE
        if AppStoreDemo.isEnabled {
            withAnimation(.easeInOut(duration: 0.2)) { AppStoreDemo.closeTabOnDemoMac(id: tab.id) }
            showToastHUD(message: AppStoreDemo.macResult(.closeTab))
            return
        }
        #endif
        let knownCommandIDs = Set(localCache.state.sentCommands.map(\.id))
        SyncConsumer.shared.sendCloseTab(tab)

        guard let issued = localCache.state.sentCommands.first(where: { !knownCommandIDs.contains($0.id) }) else {
            showToastHUD(message: "Couldn't queue that close — the tab is still open")
            return
        }

        withAnimation(.easeInOut(duration: 0.2)) {
            pendingCloses.removeAll { $0.tabID == tab.id }
            pendingCloses.append(PendingTabClose(
                tabID: tab.id,
                commandID: issued.id,
                tabTitle: Self.displayTitle(for: tab)
            ))
        }
        showToastHUD(message: closeAcknowledgement)
    }

    /// The only thing that is true the instant the request is made: it is
    /// written down on this phone, and it has not reached the Mac yet.
    private var closeAcknowledgement: String {
        if SyncConsumer.shared.syncHealth.isBlocked {
            return "Saved on this iPhone — sync is off, so your Mac hasn't been told"
        }
        return "Close queued for \(activeDevice?.name ?? "your Mac")"
    }

    /// Asks the tab's Mac to save the tab's URL as a new bookmark into the
    /// picked folder. Unlike the bookmark-tree Move (which relocates an existing
    /// bookmark), there is no source node to remove — the tab stays open and a
    /// new bookmark is inserted. Runs immediately on the Mac, no approval step.
    private func saveTabAsBookmark(_ tab: SyncedTab, to destination: BookmarkMoveDestination) {
        SyncConsumer.shared.sendAddBookmark(
            title: Self.displayTitle(for: tab),
            url: tab.url,
            destinationBrowserName: destination.browserName,
            destinationProfileName: destination.profileName,
            destinationFolderPath: destination.folderPath,
            targetDeviceID: tab.deviceID
        )
        showToastHUD(message: saveAcknowledgement(for: tab))
    }

    private func bookmarkRecommended(_ tab: SyncedTab, into recommendation: TabFolderRecommendation) {
        saveTabAsBookmark(tab, to: recommendation.destination)
        folderRecommender.markBookmarked(tab)
        closeOfferTab = tab
    }

    /// Same destination as the share sheet's "Save to iPhone": the local-only
    /// FastTab reading list. Never synced, so it works with sync off.
    private func addToFastTabList(_ tab: SyncedTab) {
        SavedOnIPhoneStore.shared.add([SavedOnIPhoneLink(url: tab.url, title: Self.displayTitle(for: tab))])
        showToastHUD(message: "Added to FastTab list")
        closeOfferTab = tab
    }

    private func saveAcknowledgement(for tab: SyncedTab) -> String {
        if SyncConsumer.shared.syncHealth.isBlocked {
            return "Saved on this iPhone — sync is off, so your Mac hasn't been told"
        }
        let deviceName = localCache.state.devices.first { $0.id == tab.deviceID }?.name ?? "your Mac"
        return "Save queued for \(deviceName)"
    }

    private static func displayTitle(for tab: SyncedTab) -> String {
        if !tab.title.isEmpty { return tab.title }
        return URL(string: tab.url)?.host() ?? tab.url
    }

    private func showToastHUD(message: String) {
        toast = message
    }
}

public struct FloatingTabSortBar: View {
    @Binding var sortMode: TabSortMode

    public init(sortMode: Binding<TabSortMode>) {
        self._sortMode = sortMode
    }

    public var body: some View {
        FloatingSubTabBar(
            selection: $sortMode,
            iconProvider: { mode in
                switch mode {
                case .recent: return "clock"
                case .domain: return "globe"
                case .windows: return "macwindow.on.rectangle"
                }
            },
            titleProvider: { $0.rawValue }
        )
    }
}


