import CoreGraphics
import IndieDesignTokens

/// Sizes shared by the views and the window. The panel's window frame is
/// computed from these (it is NOT auto-sized), so every view must fit the
/// heights declared here or it clips.
enum AgentPanelMetrics {
    static let width: CGFloat = 660
    static let searchFieldHeight: CGFloat = 54
    static let dividerHeight: CGFloat = 1
    /// One-line list row (live, sleeping, pinned, not running, slash command): the 24pt compact
    /// controls plus a 4pt token gap above and below = 32pt (owner 2026-12-11; was 46 with two lines).
    static let rowHeight: CGFloat = IndieTokens.ControlHeight.compact + 2 * IndieTokens.Space.s1
    /// A two-line row (name + subtitle): the new-worker folder picker only.
    static let twoLineRowHeight: CGFloat = 46
    /// Section title ("NEEDS YOU", "WORKING"…): 11pt caps sitting on the bottom with a small gap above.
    static let headerHeight: CGFloat = IndieTokens.Space.s6
    static let listVerticalPadding: CGFloat = 8
    /// Rows shown before the list scrolls, out of the box (a user setting).
    static let defaultMaxVisibleRows = 9
    /// Section headers assumed when turning a row count into a height: the
    /// list has up to four sections, three is the usual busy case.
    private static let typicalHeaderCount = 3
    /// Default height beyond which the list scrolls (376pt: nine rows + three headers).
    static let maxListHeight: CGFloat = maxListHeight(visibleRows: defaultMaxVisibleRows)
    static let noteHeight: CGFloat = 30
    static let messageHeight: CGFloat = 170
    /// The always-present footer: hints, any notice (failed switch / shortcut
    /// problem) and the settings button.
    static let footerHeight: CGFloat = 30
    /// The saved-view page strip above the list (`AgentPageStripView`), shown unless composing.
    static let pageStripHeight: CGFloat = 44

    /// Tab-tagged: the icon + `TagChipView` get their own row above the field (`SearchFieldView`),
    /// instead of sharing the field's row — a long agent name would otherwise squeeze the field's
    /// real width well under what `searchFieldLineCount`'s `charactersPerLine` assumes, under-reserving
    /// height and clipping a long typed message. The field's own row then gets the rest of
    /// `searchFieldHeight(forLineCount:)` at the field's full width, same as the untagged case.
    static let tagRowHeight: CGFloat = 22
    /// Breathing room above the chip row: added to the window's reserved height (`height(for:...)`,
    /// `isComposing` case) rather than taken out of `tagRowHeight`/the field row's own budget — the
    /// field row is already tight at 4 lines (see `SearchFieldView`), so this must not shrink it further.
    static let tagChipTopPadding: CGFloat = 6

    /// Search field growth (Task: routing composes a longer message than a plain search). The field
    /// grows vertically with its content (`TextField(axis: .vertical)`, capped at this many lines) and
    /// the routing state (Jev thinking / confirming) gets its own row underneath rather than squeezed
    /// beside the field. Neither grows the window: `height(for:searchFieldLineCount:showsRoutingRow:)`
    /// subtracts the growth from the content area's height (list OR a flat message state) so the total
    /// stays put, whether or not the list happens to already be clamped at `maxListHeight`.
    static let searchFieldMaxLines = 4
    /// Extra height per line beyond the first.
    static let searchFieldLineHeight: CGFloat = 20
    /// The routing-state row (spinner + "Asking Jev…", or "→ target agent").
    static let routingRowHeight: CGFloat = 20

    /// Rough estimate of how many lines `text` wraps into at the field's width and font — good
    /// enough to reserve height for, not exact text layout. Newlines come from a paste or, in Tab-tag
    /// compose only, Shift/Option+Return (`AgentPanelKeys.returnAction(isComposing:)`); each source
    /// line counts as at least one wrapped line. Past `searchFieldMaxLines` the field scrolls.
    static func searchFieldLineCount(for text: String, charactersPerLine: Int = 46) -> Int {
        guard !text.isEmpty else { return 1 }
        let lines = text.components(separatedBy: .newlines).reduce(0) { total, line in
            total + max(1, Int((Double(line.count) / Double(charactersPerLine)).rounded(.up)))
        }
        return min(max(lines, 1), searchFieldMaxLines)
    }

    /// `searchFieldLineCount` for a panel `width` points wide (dragged, `AgentPanelResize`).
    static func searchFieldLineCount(for text: String, width: CGFloat) -> Int {
        searchFieldLineCount(for: text, charactersPerLine: AgentPanelResize.searchCharactersPerLine(width: width))
    }

    /// The field's own height for `lineCount` lines of content (1 = the original single-line height).
    static func searchFieldHeight(forLineCount lineCount: Int) -> CGFloat {
        searchFieldHeight + CGFloat(max(0, min(lineCount, searchFieldMaxLines) - 1)) * searchFieldLineHeight
    }

    /// Peek (Space): header, then the screen text, then the "read at" line.
    static let peekHeaderHeight: CGFloat = 40
    static let peekTextLineHeight: CGFloat = 14
    static let peekTextVerticalPadding: CGFloat = 6
    static let peekReadLineHeight: CGFloat = 26

    /// Answer card: the header and the bar with the Send button; the message,
    /// question and options share what is left.
    static let answerHeaderHeight: CGFloat = 40
    static let answerBottomBarHeight: CGFloat = 44

    /// The list height beyond which it scrolls, for a "rows before scrolling" choice.
    static func maxListHeight(visibleRows: Int) -> CGFloat {
        CGFloat(visibleRows) * rowHeight + CGFloat(typicalHeaderCount) * headerHeight + listVerticalPadding * 2
    }

    /// Total window height for what is being shown. `searchFieldLineCount` > 1 and/or
    /// `showsRoutingRow` grow the top of the panel; both are subtracted from the content area's
    /// height below (the list OR a flat message state) so the total stays put (see the doc comment
    /// above `searchFieldMaxLines`). This must hold whether the content area's natural height is
    /// already at `maxListHeight` (a long, scrolling list) or well under it (a short list, or any of
    /// the flat message states) — a `min(natural, reducedCap)` clamp only fixes the former, so the
    /// growth is subtracted from the content area's own (unclamped) height instead, uniformly.
    static func height(
        for presentation: AgentListPresentation,
        maxListHeight: CGFloat = maxListHeight,
        isPeeking: Bool = false,
        isAnswering: Bool = false,
        /// Tab-tagged (`AgentPanelModel.taggedAgentID`): the tag shows as a chip on its own row above
        /// the field (`tagRowHeight`, carved out of `searchFieldHeight(forLineCount:)` — the total is
        /// unchanged, so this parameter needs no separate accounting for it, except for the chip row's
        /// own top padding, `tagChipTopPadding`, which IS extra and added below), and the list/status
        /// message below is hidden entirely — nothing to pick from while composing a message to an
        /// already-chosen agent. The window
        /// shrinks to just the search field (which still grows with a longer typed message) plus the
        /// footer.
        isComposing: Bool = false,
        searchFieldLineCount: Int = 1,
        showsRoutingRow: Bool = false,
        showsPageStrip: Bool = false,
        /// False ("Fixed height" in Settings › Appearance): the list area is always `maxListHeight`.
        fitsContent: Bool = true,
        /// Slash-command rows showing in place of the list (`AgentPanelModel.commandRows`).
        commandRowCount: Int = 0,
        /// A card or the peek (`AgentPanelChrome.isDetail`): just the detail body and the footer.
        isDetail: Bool = false
    ) -> CGFloat {
        if isDetail { return detailBodyHeight(maxListHeight: maxListHeight) + footerHeight }
        let note = (presentation.showsBoardNote && !isComposing) ? noteHeight : 0
        let fieldHeight = searchFieldHeight(forLineCount: searchFieldLineCount)
        let routingRow = showsRoutingRow ? routingRowHeight : 0
        let growth = (fieldHeight - searchFieldHeight) + routingRow
        let naturalBody: CGFloat = isComposing
            ? 0
            : isPeeking || isAnswering
                ? fullBodyHeight(maxListHeight: maxListHeight)
                : commandRowCount > 0 && fitsContent
                    ? CGFloat(commandRowCount) * rowHeight + listVerticalPadding * 2
                    : fitsContent ? bodyHeight(for: presentation, maxListHeight: maxListHeight) : fullBodyHeight(maxListHeight: maxListHeight)
        let body = max(0, naturalBody - growth)
        // The chip row's own top padding (`tagChipTopPadding`) is extra, on top of the field
        // area's usual budget — not carved out of it, unlike `tagRowHeight` — so it must be added
        // here explicitly or the window falls a few points short and the field's bottom clips.
        let tagChipPadding = isComposing ? tagChipTopPadding : 0
        let strip = showsPageStrip ? pageStripHeight : 0
        return strip + fieldHeight + routingRow + dividerHeight + body + note + footerHeight + tagChipPadding
    }

    /// A peek or an answer card replaces the list at the list's full height, so
    /// a short list still gives the screen text or the question room.
    static func fullBodyHeight(maxListHeight: CGFloat = maxListHeight) -> CGFloat {
        maxListHeight
    }

    static func peekBodyHeight(maxListHeight: CGFloat = maxListHeight) -> CGFloat {
        detailBodyHeight(maxListHeight: maxListHeight)
    }

    /// A detail screen (card or peek, `AgentPanelChrome`): no page strip, no search box, so the body
    /// takes their room too. Fixed (whether or not a strip exists) so the panel keeps one height.
    static func detailBodyHeight(maxListHeight: CGFloat = maxListHeight) -> CGFloat {
        fullBodyHeight(maxListHeight: maxListHeight) + pageStripHeight + dividerHeight + searchFieldHeight
    }

    /// Whole screen-text lines that fit in a peek of `bodyHeight`.
    static func peekVisibleLineCount(bodyHeight: CGFloat) -> Int {
        let textHeight = bodyHeight - peekHeaderHeight - peekReadLineHeight - 2 * peekTextVerticalPadding
        return max(0, Int(textHeight / peekTextLineHeight))
    }

    static func bodyHeight(for presentation: AgentListPresentation, maxListHeight: CGFloat = maxListHeight) -> CGFloat {
        switch presentation.state {
        case .list: min(listContentHeight(for: presentation.rows), maxListHeight)
        case .connecting, .feedDown, .noAgents, .noMatches, .newWorkerCommand: messageHeight
        }
    }

    /// Every row is one line, `rowHeight` tall (the status text lives in the detail screen, not the row).
    static func listContentHeight(for rows: [AgentListRow]) -> CGFloat {
        let content = rows.reduce(CGFloat(0)) { total, row in
            switch row {
            case .header, .groupHeader: total + headerHeight
            case .agent, .chiefPlaceholder, .pinnedOff: total + rowHeight
            }
        }
        return content + listVerticalPadding * 2
    }
}
