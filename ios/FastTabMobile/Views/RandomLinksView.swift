import SwiftUI
import TipKit
import FastTabSync

/// Where a `RandomCardItem` came from — shown as the small badge on each card,
/// used to build the card's skip id (a bookmark and an open tab pointing at
/// the same URL are tracked separately), and carries what a long-press action
/// (delete/close/move) needs to build the matching `SyncConsumer` command.
enum RandomCardSource: Hashable {
    case bookmark(item: SyncedBookmarkItem, source: BookmarkSource)
    case openTab(tab: SyncedTab)
    case highlight(ReaderHighlight)
    /// A link saved on this iPhone (share sheet "Save to iPhone"); the whole pool on a reader-only phone.
    case savedLink(SavedOnIPhoneLink)

    /// Highlights and saved links have no folder to move to: swiping right opens them.
    var opensOnSwipeRight: Bool {
        switch self {
        case .highlight, .savedLink: return true
        case .bookmark, .openTab: return false
        }
    }

    var badgeText: String {
        switch self {
        case .bookmark(let item, _):
            guard let folderPath = item.folderPath, !folderPath.isEmpty else { return "Bookmark" }
            return folderPath
        case .openTab(let tab):
            return "Open tab · \(tab.browserName)"
        case .highlight:
            return "Highlight"
        case .savedLink:
            return "FastTab List"
        }
    }

    /// Key of the bookmark folder this card lives in, for "Don't surface this folder".
    /// Nil for tabs, highlights and top-level bookmarks (hiding the root would hide everything).
    var hiddenFolderKey: String? {
        guard case .bookmark(let item, let source) = self,
              let path = item.folderPath, !BookmarkTreeBuilder.splitPath(path).isEmpty else { return nil }
        return RandomFeedHiddenStore.folderKey(browserName: source.browserName, profileName: source.profileName, folderPath: path)
    }

    /// Safari bookmarks are never writable — same gate `BookmarkNodeRow` uses
    /// to hide its own Delete/Move swipe actions and context-menu items.
    var isWritableBookmark: Bool {
        guard case .bookmark(_, let source) = self else { return false }
        return !source.browserName.lowercased().contains("safari")
    }
}

struct RandomCardItem: Identifiable, Hashable {
    let id: String
    let title: String
    let url: URL
    let source: RandomCardSource
}

/// How Shuffle deals its deck. Read Again links (FastTab List items with the flag) are
/// always dealt — up to `maxReadAgain` of them — in both modes, so a few rereads aren't lost
/// among thousands of bookmarks; the rest of the deck is a random draw from the pool.
/// A Read Again card replaces any other card for the same link.
enum ShuffleDeck {
    static let maxReadAgain = 10

    /// One card per live Read Again link (id `saved|<item id>`, same as reader-only cards,
    /// so a skip carries over), minus today's skips.
    static func readAgainCards(_ links: [SavedOnIPhoneLink], isSkipped: (String) -> Bool) -> [RandomCardItem] {
        links.compactMap { link in
            guard link.isReadAgain, !link.isTrashed,
                  let url = URL(string: link.url), url.scheme?.hasPrefix("http") == true else { return nil }
            let id = "saved|\(link.id)"
            guard !isSkipped(id) else { return nil }
            return RandomCardItem(id: id, title: link.title ?? url.host ?? link.url, url: url, source: .savedLink(link))
        }
    }

    static func build(
        pool: [RandomCardItem],
        readAgain: [RandomCardItem],
        maxSize: Int,
        shuffle: ([RandomCardItem]) -> [RandomCardItem] = { $0.shuffled() }
    ) -> [RandomCardItem] {
        let dealt = Array(shuffle(readAgain).prefix(min(maxReadAgain, maxSize)))
        let readAgainKeys = Set(readAgain.map(\.url.readerCanonicalKey))
        let rest = shuffle(pool.filter { !readAgainKeys.contains($0.url.readerCanonicalKey) })
            .prefix(maxSize - dealt.count)
        return shuffle(dealt + rest)
    }

    /// The Highlights screen's deck: one card per highlight in `entries` (the ones the screen
    /// shows), shuffled, no Read Again links and no cap. Deliberately no skip or "Don't Surface"
    /// filter: every visible highlight is dealt. Card id as in Home's Mac deck (`highlight|<id>`).
    static func buildHighlights<G: RandomNumberGenerator>(
        _ entries: [HighlightFeedEntry],
        using generator: inout G
    ) -> [RandomCardItem] {
        var seen = Set<String>()
        var cards: [RandomCardItem] = entries.compactMap { entry in
            let highlight = entry.highlight
            let id = "highlight|\(highlight.id)"
            guard let url = highlight.articleURL, seen.insert(id).inserted else { return nil }
            return RandomCardItem(id: id, title: entry.articleTitle, url: url, source: .highlight(highlight))
        }
        cards.shuffle(using: &generator)
        return cards
    }

    static func buildHighlights(_ entries: [HighlightFeedEntry]) -> [RandomCardItem] {
        var generator = SystemRandomNumberGenerator()
        return buildHighlights(entries, using: &generator)
    }
}

enum RandomCardDecision {
    case moveTo
    case skip
}

/// A long-press action on a card. Delete/close fire immediately; move opens
/// `BookmarkMovePicker` first, so it's handled as a separate `moveRequest`
/// rather than a case here.
enum RandomCardMenuAction {
    case deleteBookmark
    case moveBookmark
    case closeTab
    case openOnMac
    case openInReader
    case copyURL
    case copyHighlightText
    case deleteHighlight
    case deleteSavedLink
    case hideLink
    case hideFolder
    case toggleReadAgain
}

/// The Shuffle deck: one card at a time, swipe left to skip (Home: until tomorrow), right (or tap) to
/// move/save a bookmark or tab, or open a link or highlight in the reader; long-press for more.
/// `ShuffleSource` picks the pool: Read's Shuffle button pushes the Home deck (kept for the
/// session by the app), the Highlights screen's pushes a highlights-only deck.
struct RandomLinksView: View {
    @ObservedObject private var localCache = LocalCache.shared
    @ObservedObject private var skipStore = RandomFeedSkipStore.shared
    @ObservedObject private var highlightStore = ReaderHighlightStore.shared
    @ObservedObject private var hiddenStore = RandomFeedHiddenStore.shared
    @ObservedObject private var savedStore = SavedOnIPhoneStore.shared
    @ObservedObject private var appMode = AppModeModel.shared
    private let shuffleSwipeTip = ShuffleSwipeTip()

    @StateObject private var deck: ShuffleDeckModel
    @State private var readerItem: ReaderNavigationItem?
    @State private var moveRequest: RandomCardItem?
    @State private var toast: String?
    @State private var expandingItemID: String?
    @State private var isExpanding = false
    /// The top card's horizontal drag; the cards behind rise with it (header-card look).
    @State private var topDragWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let maxDeckSize = 40
    private static let visibleCardCount = 3

    /// `deck` is read once per view identity: the app's Home deck, or a fresh Highlights deck.
    init(deck: @autoclosure @escaping () -> ShuffleDeckModel) {
        _deck = StateObject(wrappedValue: deck())
    }

    private var source: ShuffleSource { deck.source }

    var body: some View {
        VStack {
            if deck.cards.isEmpty {
                emptyState
            } else {
                if source.showsSwipeTip {
                    TipView(shuffleSwipeTip)
                        .fastTabTipStyle()
                        .padding([.horizontal, .top], DS.Space.gutter)
                }
                deckStack
                    .padding(DS.Space.gutter)
            }
        }
        .dsCanvas()
        .navigationTitle(navigationTitle)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    reshuffle()
                } label: {
                    Image(systemName: "shuffle")
                }
                .disabled(!hasAnySourceData)
            }
        }
        // First visit deals; coming back continues the same deck (Home keeps it for the session),
        // minus any highlight deleted meanwhile.
        .onAppear {
            deck.dealIfNeeded(context: dealContext, makeDeck)
            deck.pruneHighlights(existing: savedHighlightIDs)
        }
        // A highlight deleted while the deck is open (e.g. in the reader opened from a card).
        .onChange(of: savedHighlightIDs) { _, ids in deck.pruneHighlights(existing: ids) }
        // Reader only and Mac draw from different Home pools.
        .onChange(of: appMode.mode) { _, _ in
            if case .home = source { reshuffle() }
        }
        .readerPresentation(item: $readerItem) { item in
            ReaderView(url: item.url, title: item.title, focusHighlightID: item.focusHighlightID)
        }
        .sheet(item: $moveRequest) { item in
            switch item.source {
            case .bookmark(let bookmark, let source):
                BookmarkMovePicker(
                    sourceDeviceID: source.deviceID,
                    folderMoveExclusion: item.source.isWritableBookmark ? FolderMoveExclusion(
                        path: BookmarkTreeBuilder.splitPath(bookmark.folderPath ?? ""),
                        profileKeys: ["\(source.browserName)|\(source.profileName)"],
                        includeSubpaths: false
                    ) : nil,
                    title: item.source.isWritableBookmark ? "Move to…" : "Save to…"
                ) { destination in
                    if item.source.isWritableBookmark {
                        performMove(item, bookmark: bookmark, source: source, to: destination)
                    } else {
                        performSave(item, title: bookmark.title, url: bookmark.url, deviceID: source.deviceID, to: destination)
                    }
                }
            case .openTab(let tab):
                BookmarkMovePicker(
                    sourceDeviceID: tab.deviceID,
                    title: "Save to…"
                ) { destination in
                    performSave(item, title: tab.title, url: tab.url, deviceID: tab.deviceID, to: destination)
                }
            case .highlight, .savedLink:
                EmptyView()
            }
        }
        .dsToast($toast)
    }

    private var navigationTitle: String {
        switch source {
        case .home: return "Shuffle"
        case .highlights: return "Shuffle Highlights"
        }
    }

    @ViewBuilder
    private var deckStack: some View {
        if DS.Shuffle.headerCards { headerCardStack } else { legacyDeckStack }
    }

    /// Shared look: the cards behind peek out above the top card and rise as it is dragged away.
    private var headerCardStack: some View {
        GeometryReader { geometry in
            let peekRoom = ShuffleStackLayout.peekStep * CGFloat(Self.visibleCardCount - 1)
            let cardSize = CGSize(width: geometry.size.width,
                                  height: min(geometry.size.height - peekRoom, geometry.size.width * 1.7))
            let progress = ShuffleSwipe.progress(dragWidth: topDragWidth)
            ZStack(alignment: .top) {
                ForEach(Array(deck.cards.prefix(Self.visibleCardCount).enumerated()).reversed(), id: \.element.id) { index, item in
                    let isTarget = expandingItemID == item.id
                    let isTop = index == 0
                    let pose = ShuffleStackLayout.pose(depth: index, dragProgress: progress)
                    card(item, isTop: isTop, cardSize: cardSize, isExpanding: isTarget && isExpanding, dim: pose.dim)
                        .scaleEffect(pose.scale, anchor: .top)
                        .offset(y: peekRoom + pose.yOffset)
                        .opacity(isExpanding && !isTarget ? 0 : 1)
                        .zIndex(isTarget ? 999 : Double(Self.visibleCardCount - index))
                        .allowsHitTesting(isTop && !isExpanding)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .animation(reduceMotion ? DS.Motion.settleReduced : DS.Motion.settle, value: deck.cards.first?.id)
        }
    }

    private func card(_ item: RandomCardItem, isTop: Bool, cardSize: CGSize, isExpanding: Bool, dim: Double = 0) -> some View {
        RandomCardView(
            item: item,
            isReadAgain: savedStore.isReadAgain(item.url),
            offersDontSurface: source.offersDontSurface,
            isTop: isTop,
            cardSize: cardSize,
            isExpanding: isExpanding,
            dim: dim,
            onTap: { animateCardOpen(item) },
            onDecision: { decision in handle(decision, for: item) },
            onMenuAction: { action in handleMenuAction(action, for: item) },
            onDrag: { width in if isTop { topDragWidth = width } }
        )
    }

    private var legacyDeckStack: some View {
        GeometryReader { geometry in
            let cardSize = Self.cardSize(fitting: geometry.size)
            let deckWidth = geometry.size.width
            let deckHeight = geometry.size.height
            ZStack {
                ForEach(Array(deck.cards.prefix(Self.visibleCardCount).enumerated()).reversed(), id: \.element.id) { index, item in
                    let isTarget = expandingItemID == item.id
                    let isTop = index == 0
                    let scaleTarget = (isTarget && isExpanding)
                        ? max(deckWidth / cardSize.width, deckHeight / cardSize.height)
                        : (1 - CGFloat(index) * 0.04)
                    let yTarget = (isTarget && isExpanding) ? 0 : CGFloat(index) * 10
                    let opacityTarget: Double = isExpanding
                        ? (isTarget ? 1.0 : 0.0)
                        : 1.0

                    card(item, isTop: isTop, cardSize: cardSize, isExpanding: isTarget && isExpanding)
                    .scaleEffect(scaleTarget)
                    .offset(y: yTarget)
                    .opacity(opacityTarget)
                    .zIndex(isTarget ? 999 : Double(Self.visibleCardCount - index))
                    .allowsHitTesting(isTop && !isExpanding)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    private func animateCardOpen(_ item: RandomCardItem) {
        guard !isExpanding else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // Reduce Motion: no grow-into-the-reader morph, the reader just opens.
        if reduceMotion {
            readerItem = readerNavigationItem(for: item)
            return
        }
        expandingItemID = item.id
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
            isExpanding = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) {
            readerItem = readerNavigationItem(for: item)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                isExpanding = false
                expandingItemID = nil
            }
        }
    }

    /// Largest 3:4 rectangle that fits inside the space the tab has to offer.
    /// Cards get an explicit, bounded size rather than relying on `aspectRatio`
    /// alone — an unconstrained card would size itself off the fetched preview
    /// image's own pixel dimensions instead of the screen, pushing its title
    /// text off the bottom of the visible area.
    private static func cardSize(fitting available: CGSize) -> CGSize {
        let widthLimited = CGSize(width: available.width, height: available.width * 4 / 3)
        if widthLimited.height <= available.height {
            return widthLimited
        }
        return CGSize(width: available.height * 3 / 4, height: available.height)
    }

    private var hasAnySourceData: Bool {
        if case .highlights(let entries) = source { return !liveHighlights(entries).isEmpty }
        if appMode.isStandalone { return !savedStore.items.isEmpty }
        return !localCache.state.bookmarkBlobs.isEmpty || !localCache.state.tabs.isEmpty
            || !highlightStore.allHighlightsNewestFirst().isEmpty || !savedStore.readAgainItems.isEmpty
    }

    /// A highlight card opens its article scrolled to that highlight.
    private func readerNavigationItem(for item: RandomCardItem) -> ReaderNavigationItem {
        if case .highlight(let highlight) = item.source {
            LastOpenedStore.shared.recordOpened(url: item.url, title: item.title)
            return ReaderNavigationItem(url: item.url, title: item.title, focusHighlightID: highlight.id)
        }
        return ReaderNavigationItem(url: item.url, title: item.title)
    }

    private var emptyState: some View {
        Group {
            if hasAnySourceData {
                DSEmptyState(
                    isHighlightsDeck ? "You've been through these highlights" : "You've been through today's picks",
                    systemImage: "checkmark.circle",
                    message: isHighlightsDeck
                        ? "Shuffle again to go through them once more."
                        : "Skipped links come back tomorrow — or right now."
                ) {
                    Button("Shuffle again") {
                        deck.shuffleAgain(context: dealContext, makeDeck)
                    }
                    .buttonStyle(.dsPrimary)
                }
            } else if isHighlightsDeck {
                DSEmptyState(
                    "No highlights to shuffle",
                    systemImage: "highlighter",
                    message: "Long-press any text in the article reader to add a highlight."
                )
            } else {
                DSEmptyState(
                    "Nothing to shuffle yet",
                    systemImage: "shuffle",
                    message: appMode.isStandalone
                        ? "Links you save from the share sheet will show up here."
                        : "Bookmarks and open tabs from your Mac, and your reader highlights, will show up here."
                ) {
                    if appMode.isStandalone {
                        OnboardingShortcutButton(shortcut: .addToShareSheet)
                    } else if localCache.state.connectedMac == nil {
                        OnboardingShortcutButton(shortcut: .connectMac)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handle(_ decision: RandomCardDecision, for item: RandomCardItem) {
        topDragWidth = 0
        // The tip is Home's; a Highlights swipe must not retire it unseen.
        if source.showsSwipeTip { shuffleSwipeTip.invalidate(reason: .actionPerformed) }
        switch decision {
        case .moveTo:
            if item.source.opensOnSwipeRight {
                readerItem = readerNavigationItem(for: item)
            } else {
                moveRequest = item
            }
        case .skip:
            deck.skip(item)
        }
    }

    /// Delete/close are fire-and-forget from this view's perspective: the
    /// command is queued the same way the Bookmarks/Tabs tabs queue theirs,
    /// a toast confirms it, and the card leaves the deck immediately — same
    /// as a skip. No pending-action tracking here (see plan increment 2):
    /// those tabs are the authoritative place a failure surfaces, and a
    /// failed delete simply means the item can legitimately reappear on a
    /// future reshuffle, because the pool always rebuilds fresh from
    /// `LocalCache`.
    private func handleMenuAction(_ action: RandomCardMenuAction, for item: RandomCardItem) {
        switch action {
        case .deleteBookmark:
            guard case .bookmark(let bookmark, let source) = item.source else { return }
            SyncConsumer.shared.sendDeleteBookmark(
                bookmark: bookmark,
                browserName: source.browserName,
                profileName: source.profileName,
                targetDeviceID: source.deviceID
            )
            presentToast("Queued delete — confirm on your Mac")
            deck.remove { $0.id == item.id }
        case .closeTab:
            guard case .openTab(let tab) = item.source else { return }
            SyncConsumer.shared.sendCloseTab(tab)
            presentToast("Queued close — confirm on your Mac")
            deck.remove { $0.id == item.id }
        case .openOnMac:
            guard case .openTab(let tab) = item.source else { return }
            SyncConsumer.shared.sendOpenOnMac(url: tab.url, title: tab.title.isEmpty ? nil : tab.title)
            presentToast("Sent to Mac")
        case .moveBookmark:
            moveRequest = item
        case .openInReader:
            readerItem = readerNavigationItem(for: item)
        case .copyURL:
            UIPasteboard.general.string = item.url.absoluteString
            presentToast("URL Copied")
        case .copyHighlightText:
            guard case .highlight(let highlight) = item.source else { return }
            UIPasteboard.general.string = highlight.selectedText
            presentToast("Highlight Copied")
        case .hideLink:
            hiddenStore.hide(url: item.url)
            presentToast("Won't surface this link again")
            deck.remove { hiddenStore.isHidden(url: $0.url) }
        case .hideFolder:
            guard let key = item.source.hiddenFolderKey else { return }
            hiddenStore.hide(folderKey: key)
            presentToast("Won't surface this folder again")
            deck.remove { $0.source.hiddenFolderKey.map(hiddenStore.isHidden(folderKey:)) ?? false }
        case .toggleReadAgain:
            presentToast(LinkReadState(saved: savedStore).toggleReadAgain(url: item.url, title: item.title))
        case .deleteSavedLink:
            guard case .savedLink(let link) = item.source else { return }
            savedStore.remove(id: link.id)
            presentToast("Moved to Trash")
            deck.remove { $0.id == item.id }
        case .deleteHighlight:
            guard case .highlight(let highlight) = item.source else { return }
            highlightStore.remove(highlight)
            presentToast("Highlight deleted")
            deck.remove { $0.id == item.id }
        }
    }

    private func performMove(
        _ item: RandomCardItem,
        bookmark: SyncedBookmarkItem,
        source: BookmarkSource,
        to destination: BookmarkMoveDestination
    ) {
        SyncConsumer.shared.sendMoveBookmark(
            bookmark: bookmark,
            sourceBrowserName: source.browserName,
            sourceProfileName: source.profileName,
            destinationBrowserName: destination.browserName,
            destinationProfileName: destination.profileName,
            destinationFolderPath: destination.folderPath,
            targetDeviceID: source.deviceID
        )
        presentToast("Queued move — confirm on your Mac")
        deck.remove { $0.id == item.id }
    }

    private func performSave(
        _ item: RandomCardItem,
        title: String,
        url: String,
        deviceID: String,
        to destination: BookmarkMoveDestination
    ) {
        let finalTitle = title.isEmpty ? (URL(string: url)?.host ?? url) : title
        SyncConsumer.shared.sendAddBookmark(
            title: finalTitle,
            url: url,
            destinationBrowserName: destination.browserName,
            destinationProfileName: destination.profileName,
            destinationFolderPath: destination.folderPath,
            targetDeviceID: deviceID
        )
        let deviceName = localCache.state.devices.first { $0.id == deviceID }?.name ?? "your Mac"
        presentToast("Save queued for \(deviceName)")
        deck.remove { $0.id == item.id }
    }

    private func presentToast(_ message: String) {
        toast = message
    }

    private var savedHighlightIDs: Set<String> {
        Set(highlightStore.allHighlightsNewestFirst().map(\.id))
    }

    private var isHighlightsDeck: Bool {
        if case .highlights = source { return true }
        return false
    }

    /// Home re-deals when the app mode changes; a Highlights deck never needs to.
    private var dealContext: AnyHashable {
        switch source {
        case .home: return AnyHashable(appMode.mode)
        case .highlights: return AnyHashable("highlights")
        }
    }

    private func reshuffle() {
        deck.deal(makeDeck(), context: dealContext)
    }

    private func makeDeck() -> [RandomCardItem] {
        switch source {
        case .home:
            let readAgain = ShuffleDeck.readAgainCards(savedStore.readAgainItems, isSkipped: skipStore.isSkipped)
                .filter(isSurfaceable)
            return ShuffleDeck.build(pool: buildPool(), readAgain: readAgain, maxSize: Self.maxDeckSize)
        case .highlights(let entries):
            return ShuffleDeck.buildHighlights(liveHighlights(entries))
        }
    }

    /// The Highlights screen's pool minus any deleted since (here or elsewhere), for a reshuffle.
    private func liveHighlights(_ entries: [HighlightFeedEntry]) -> [HighlightFeedEntry] {
        let liveIDs = savedHighlightIDs
        return entries.filter { liveIDs.contains($0.highlight.id) }
    }

    private func buildPool() -> [RandomCardItem] {
        collectPool().filter(isSurfaceable)
    }

    /// Not hidden with "Don't Surface…" (the link, or its bookmark folder).
    private func isSurfaceable(_ item: RandomCardItem) -> Bool {
        !hiddenStore.isHidden(url: item.url)
            && !(item.source.hiddenFolderKey.map(hiddenStore.isHidden(folderKey:)) ?? false)
    }

    private func collectPool() -> [RandomCardItem] {
        appMode.isStandalone ? collectSavedLinks() : collectMacAndHighlightPool()
    }

    /// Reader-only phones shuffle their own saved links, nothing else.
    private func collectSavedLinks() -> [RandomCardItem] {
        savedStore.items.compactMap { link in
            guard let url = URL(string: link.url), url.scheme?.hasPrefix("http") == true else { return nil }
            let id = "saved|\(link.id)"
            guard !skipStore.isSkipped(id) else { return nil }
            return RandomCardItem(id: id, title: link.title ?? url.host ?? link.url, url: url, source: .savedLink(link))
        }
    }

    private func collectMacAndHighlightPool() -> [RandomCardItem] {
        var items: [RandomCardItem] = []

        for blob in localCache.state.bookmarkBlobs {
            let source = BookmarkSource(deviceID: blob.deviceID, browserName: blob.browserName, profileName: blob.profileName)
            for bookmark in blob.bookmarks {
                guard let url = URL(string: bookmark.url), url.scheme?.hasPrefix("http") == true else { continue }
                let id = "bookmark|\(source.blobID)#\(bookmark.id)"
                guard !skipStore.isSkipped(id) else { continue }
                items.append(RandomCardItem(
                    id: id,
                    title: bookmark.title.isEmpty ? (url.host ?? bookmark.url) : bookmark.title,
                    url: url,
                    source: .bookmark(item: bookmark, source: source)
                ))
            }
        }

        for tab in localCache.state.tabs {
            guard let url = URL(string: tab.url), url.scheme?.hasPrefix("http") == true else { continue }
            let id = "tab|\(tab.id)"
            guard !skipStore.isSkipped(id) else { continue }
            items.append(RandomCardItem(
                id: id,
                title: tab.title.isEmpty ? (url.host ?? tab.url) : tab.title,
                url: url,
                source: .openTab(tab: tab)
            ))
        }

        for highlight in highlightStore.allHighlightsNewestFirst() {
            guard let url = highlight.articleURL else { continue }
            let id = "highlight|\(highlight.id)"
            guard !skipStore.isSkipped(id) else { continue }
            items.append(RandomCardItem(
                id: id,
                title: ReaderHighlightTitleResolver.resolve(for: highlight),
                url: url,
                source: .highlight(highlight)
            ))
        }

        return items
    }
}

/// One swipeable card. Only the top card of the deck reacts to drag gestures;
/// the rest are visible purely for the stacked-deck depth effect.
private struct RandomCardView: View {
    let item: RandomCardItem
    /// Marked Read Again (live): badge says so, menu offers "Remove from Read Again".
    let isReadAgain: Bool
    /// "Don't Surface…" in the menu: off on a Highlights deck, which ignores it.
    let offersDontSurface: Bool
    let isTop: Bool
    let cardSize: CGSize
    let isExpanding: Bool
    /// Header-card look: how far a card behind the top one fades into the canvas.
    var dim: Double = 0
    let onTap: () -> Void
    let onDecision: (RandomCardDecision) -> Void
    let onMenuAction: (RandomCardMenuAction) -> Void
    /// The top card's horizontal drag, so the cards behind can rise with it.
    var onDrag: (CGFloat) -> Void = { _ in }

    @State private var dragOffset: CGSize = .zero
    @State private var exitOpacity: Double = 1
    @State private var preview: LinkPreview?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let stampFadeDistance: CGFloat = 80

    var body: some View {
        face
            .overlay {
                if !isExpanding { stampOverlay }
            }
            .opacity(exitOpacity)
            .rotationEffect(.degrees((isTop && !isExpanding) ? ShuffleSwipe.tiltDegrees(dragWidth: dragOffset.width, reduceMotion: reduceMotion) : 0))
            .offset((isTop && !isExpanding) ? dragOffset : .zero)
            .gesture((isTop && !isExpanding) ? dragGesture : nil)
            .contextMenu {
                if isTop && !isExpanding {
                    menuContent
                }
            }
            #if DEBUG
            .onAppear {
                // App Store screenshots: the `swipe` screen freezes the top card mid-swipe.
                if isTop, AppStoreDemo.isEnabled, AppStoreDemo.screen == .swipe { dragOffset = AppStoreDemo.swipeOffset }
            }
            #endif
            .task(id: item.id) {
                guard !isHighlight else { return }
                preview = await LinkPreviewLoader.shared.preview(for: item.url)
            }
    }

    @ViewBuilder
    private var face: some View {
        if DS.Shuffle.headerCards { headerFace } else { legacyFace }
    }

    // MARK: Header-card look

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: isExpanding ? 0 : DS.Radius.xl, style: .continuous)
    }

    /// Header (site, source, action button) · bold title · inset picture with a recap line.
    private var headerFace: some View {
        VStack(alignment: .leading, spacing: DS.Space.md) {
            HStack(spacing: DS.Space.sm) {
                headerAvatar
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(headerName)
                        .font(DS.Font.cardTitle)
                        .foregroundStyle(DS.Style.primary)
                        .lineLimit(1)
                    Text(isReadAgain ? ReadAgainLabel.badge : item.source.badgeText)
                        .font(DS.Font.meta)
                        .foregroundStyle(DS.Style.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: DS.Space.sm)
                actionButton
            }
            Text(item.title)
                .font(DS.Font.sectionTitle)
                .foregroundStyle(DS.Style.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            insetPicture
        }
        .padding(DS.Space.md)
        .frame(width: cardSize.width, height: cardSize.height, alignment: .topLeading)
        .background(DS.Palette.surface, in: cardShape)
        .overlay(cardShape.strokeBorder(DS.Palette.hairline))
        .overlay(cardShape.fill(DS.Palette.canvasTop.opacity(dim)).allowsHitTesting(false))
        .clipShape(cardShape)
        .dsShadow(.floating)
    }

    private var headerName: String {
        if let name = preview?.authorName, !name.isEmpty { return name }
        return item.url.host ?? item.url.absoluteString
    }

    @ViewBuilder
    private var headerAvatar: some View {
        Group {
            if isHighlight {
                Image(systemName: "highlighter")
                    .font(.system(size: DS.IconSize.row))
                    .foregroundStyle(DS.Tint.action)
            } else if let preview, preview.avatar != nil {
                LinkCardAvatarView(preview: preview, diameter: DS.Shuffle.avatar)
            } else {
                FaviconView(url: item.url.absoluteString, fallbackSystemName: "link")
            }
        }
        .frame(width: DS.Shuffle.avatar, height: DS.Shuffle.avatar)
        .background(DS.Palette.surfaceMuted, in: Circle())
        .clipShape(Circle())
    }

    /// The right-swipe action as a button: open (highlight, saved link), else move or save.
    private var actionButton: some View {
        let opens = item.source.opensOnSwipeRight
        return Button {
            animateOff(.moveTo)
        } label: {
            Image(systemName: opens ? "arrow.up.right" : "plus")
                .font(DS.Font.control)
                .foregroundStyle(DS.Palette.toastText)
                .frame(width: DS.Shuffle.actionButton, height: DS.Shuffle.actionButton)
                .background(DS.Palette.toastBackground, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(opens ? "Open" : (item.source.isWritableBookmark ? "Move to folder" : "Save to folder"))
    }

    private var recapText: String? {
        if isHighlight { return nil }
        if let snippet = preview?.snippetText, !snippet.isEmpty, preview?.image != nil { return snippet }
        if let subtitle = preview?.siteSubtitle, !subtitle.isEmpty { return subtitle }
        return nil
    }

    private var insetPicture: some View {
        ZStack(alignment: .bottomLeading) {
            if case .highlight(let highlight) = item.source {
                DS.Palette.deckTop
                highlightQuote(highlight)
            } else {
                LinkThumbnailContent(preview: preview, isLoading: preview == nil, domain: item.url.host ?? "")
            }
            if let recapText {
                LinearGradient(colors: [.clear, DS.Palette.imageScrimStrong], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    Label(item.url.host ?? "", systemImage: "text.alignleft")
                        .font(DS.Font.meta)
                        .foregroundStyle(DS.Palette.onImage.opacity(0.8))
                    Text(recapText)
                        .font(DS.Font.articleSummary)
                        .foregroundStyle(DS.Palette.onImage)
                        .lineLimit(3)
                }
                .padding(DS.Space.lg)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
    }

    // MARK: 1.0.0 look

    private var legacyFace: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: isExpanding ? 0 : DS.Radius.xl, style: .continuous)
                .fill(
                    isHighlight ? DS.Palette.deckTop :
                    // Text-only tweets sit on the always-dark deck color so the white snippet reads.
                    (preview?.isTweet == true && preview?.image == nil)
                        ? DS.Palette.deckTop
                        : DS.Palette.surfaceMuted
                )

            if case .highlight(let highlight) = item.source {
                highlightQuote(highlight)
            } else if let preview, let image = preview.image {
                LinkCardImageView(image: image, preview: preview, compact: false)
                    .frame(width: cardSize.width, height: cardSize.height)
                    .clipped()
            } else if let preview, preview.isTweet, let snippet = preview.snippetText, !snippet.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.md) {
                    HStack(spacing: DS.Space.sm) {
                        LinkCardAvatarView(preview: preview, diameter: 32, glyphColor: DS.Palette.deckText)
                        VStack(alignment: .leading, spacing: 1) {
                            if let name = preview.authorName, !name.isEmpty {
                                Text(name)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(DS.Palette.deckText)
                                    .lineLimit(1)
                            }
                            if let handle = preview.authorHandle {
                                Text(handle)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(DS.Palette.deckText.opacity(0.75))
                                    .lineLimit(1)
                            }
                        }
                    }
                    Text(snippet)
                        .font(DS.Font.body)
                        .foregroundStyle(DS.Palette.deckText.opacity(0.95))
                        .lineLimit(5)
                        .multilineTextAlignment(.leading)
                    Spacer()
                }
                .padding(DS.Space.xl)
                .frame(width: cardSize.width, height: cardSize.height, alignment: .topLeading)
            } else {
                Image(systemName: "link")
                    .font(.system(size: DS.IconSize.hero))
                    .foregroundStyle(DS.Style.secondary)
            }

            LinearGradient(
                colors: [.clear, .black.opacity(0.8)],
                startPoint: .center,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: DS.Space.sm) {
                Text(isReadAgain ? ReadAgainLabel.badge : item.source.badgeText)
                    .font(DS.Font.tag)
                    .padding(.horizontal, DS.Space.sm)
                    .padding(.vertical, 3)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.xs, style: .continuous))
                Text(item.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(DS.Palette.onImage)
                    .lineLimit(2)
                Text(item.url.host ?? item.url.absoluteString)
                    .font(DS.Font.meta)
                    .foregroundStyle(DS.Palette.onImage.opacity(0.85))
                    .lineLimit(1)
            }
            .padding(DS.Space.xl)
            .opacity(isExpanding ? 0 : 1)
        }
        .frame(width: cardSize.width, height: cardSize.height)
        .clipShape(RoundedRectangle(cornerRadius: isExpanding ? 0 : DS.Radius.xl, style: .continuous))
    }

    /// Delete/move for a writable bookmark, close for an open tab. Empty for
    /// a Safari-sourced bookmark — nothing to offer, same as `BookmarkNodeRow`
    /// leaving its own swipe actions off a read-only row.
    @ViewBuilder
    private var menuContent: some View {
        Button {
            onMenuAction(.openInReader)
        } label: {
            Label("Open in Reader", systemImage: "doc.plaintext")
        }

        Link(destination: item.url) {
            Label("Open in Safari", systemImage: "safari")
        }

        ShareLink(item: item.url) {
            Label("Share Link", systemImage: "square.and.arrow.up")
        }

        Button {
            onMenuAction(.copyURL)
        } label: {
            Label("Copy URL", systemImage: "doc.on.doc")
        }

        Button {
            onMenuAction(.toggleReadAgain)
        } label: {
            Label(ReadAgainLabel.title(isReadAgain: isReadAgain), systemImage: ReadAgainLabel.icon(isReadAgain: isReadAgain))
        }

        if offersDontSurface {
            Menu {
                Button {
                    onMenuAction(.hideLink)
                } label: {
                    Label(isHighlight ? "This Article" : "This Link", systemImage: "link")
                }
                if let folderPath = (item.source.hiddenFolderKey != nil) ? item.source.badgeText : nil {
                    Button {
                        onMenuAction(.hideFolder)
                    } label: {
                        Label("Folder “\(folderPath)”", systemImage: "folder")
                    }
                }
            } label: {
                Label("Don't Surface…", systemImage: "eye.slash")
            }
        }

        switch item.source {
        case .highlight:
            Button {
                onMenuAction(.copyHighlightText)
            } label: {
                Label("Copy Highlight", systemImage: "text.quote")
            }
            Button(role: .destructive) {
                onMenuAction(.deleteHighlight)
            } label: {
                Label("Delete Highlight", systemImage: "trash")
            }
        case .bookmark:
            if item.source.isWritableBookmark {
                Button {
                    onMenuAction(.moveBookmark)
                } label: {
                    Label("Move to Folder", systemImage: "folder")
                }
                Button(role: .destructive) {
                    onMenuAction(.deleteBookmark)
                } label: {
                    Label("Delete Bookmark", systemImage: "trash")
                }
            }
        case .savedLink:
            Button(role: .destructive) {
                onMenuAction(.deleteSavedLink)
            } label: {
                Label("Delete Link", systemImage: "trash")
            }
        case .openTab:
            Button {
                onMenuAction(.moveBookmark)
            } label: {
                Label("Save to Folder", systemImage: "folder")
            }
            Button {
                onMenuAction(.openOnMac)
            } label: {
                Label("Open on Mac", systemImage: "laptopcomputer")
            }
            Button(role: .destructive) {
                onMenuAction(.closeTab)
            } label: {
                Label("Close Tab on Mac", systemImage: "xmark.circle")
            }
        }
    }

    private var isHighlight: Bool {
        if case .highlight = item.source { return true }
        return false
    }

    /// The highlighted passage as a pull quote, with a bar in the highlight's own colour.
    private func highlightQuote(_ highlight: ReaderHighlight) -> some View {
        HStack(alignment: .top, spacing: DS.Space.md) {
            RoundedRectangle(cornerRadius: DS.Radius.mark)
                .fill(Color(uiColor: highlight.color.uiColor.withAlphaComponent(1)))
                .frame(width: 4)
            Text(highlight.selectedText)
                .font(.title3.weight(.medium))
                .foregroundStyle(DS.Palette.deckText.opacity(0.95))
                .lineLimit(9)
                .multilineTextAlignment(.leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(DS.Space.xl)
        .padding(.top, DS.Space.xl)
        .frame(maxWidth: DS.Shuffle.headerCards ? .infinity : cardSize.width,
               maxHeight: DS.Shuffle.headerCards ? .infinity : cardSize.height, alignment: .topLeading)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard !isExpanding else { return }
                dragOffset = value.translation
                onDrag(value.translation.width)
            }
            .onEnded { value in
                guard !isExpanding else { return }
                switch ShuffleSwipe.outcome(translation: value.translation, predictedEnd: value.predictedEndTranslation) {
                case .tap:
                    onTap()
                    snapBack()
                case .cancel:
                    snapBack()
                case .commit(let decision):
                    animateOff(decision)
                }
            }
    }

    private func snapBack() {
        onDrag(0)
        withAnimation(reduceMotion ? DS.Motion.settleReduced : DS.Motion.settle) {
            dragOffset = .zero
        }
    }

    private func animateOff(_ decision: RandomCardDecision) {
        let exit = ShuffleSwipe.exit(decision, from: dragOffset, reduceMotion: reduceMotion)
        // The cards behind finish rising while this one leaves.
        withAnimation(.easeOut(duration: 0.25)) {
            onDrag(ShuffleSwipe.threshold * (decision == .skip ? -1 : 1))
            dragOffset = exit.offset
            exitOpacity = exit.opacity
        }
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            onDecision(decision)
            if case .moveTo = decision {
                // Move/save opens a picker and open shows the reader: the card stays in the deck.
                try? await Task.sleep(for: .milliseconds(200))
                dragOffset = .zero
                exitOpacity = 1
            }
        }
    }

    @ViewBuilder
    private var stampOverlay: some View {
        if dragOffset.width > 40 {
            stampLabel(item.source.opensOnSwipeRight ? "OPEN" : "MOVE TO", color: DS.Tint.action)
                .opacity(min(1, (dragOffset.width - 40) / Self.stampFadeDistance))
                .rotationEffect(.degrees(-15))
                .padding(DS.Space.xl)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if dragOffset.width < -40 {
            stampLabel("SKIP", color: DS.Tint.destructive)
                .opacity(min(1, (-dragOffset.width - 40) / Self.stampFadeDistance))
                .rotationEffect(.degrees(15))
                .padding(DS.Space.xl)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }

    private func stampLabel(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.title.bold())
            .foregroundColor(color)
            .padding(.horizontal, DS.Space.md)
            .padding(.vertical, 6)
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous).stroke(color, lineWidth: 3))
    }
}
