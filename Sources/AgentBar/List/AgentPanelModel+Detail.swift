import Foundation

/// Detail screens (a card or the peek): reading space. The page strip, search box and board note are
/// hidden (`AgentPanelChrome`); "‹ Back" or Esc returns to the list, whose search text and selection
/// live in the model and so come back unchanged.
extension AgentPanelModel {
    /// A card or the peek owns the panel (the saved-view editor is a form, not a detail screen).
    var isDetailScreen: Bool {
        AgentPanelChrome.isDetail(isCardOpen: isCardOpen, isPeeking: peek != nil, isEditingView: pages.editor != nil)
    }

    /// The header's "‹ Back": straight to the list. A card takes Esc until it closes (a footer notice,
    /// typing → choices, a pending "Allow always" each take one); a send in flight ignores it, as Esc does.
    func backToList() {
        if isCardOpen {
            for _ in 0..<4 where isCardOpen { _ = backOutOfButtons() }
        } else if peek != nil {
            closePeek()
        }
    }

    /// A plain key typed while the peek shows and its box lacks the keyboard: goes to the box.
    func typeIntoPeek(_ text: String) {
        guard let peek, !isCardOpen else { return }
        peekTyped = PeekTyped(agentID: peek.agentID, text: text, serial: (peekTyped?.serial ?? 0) + 1)
    }
}

/// What surrounds the panel body. Pure, so it is tested headlessly (`AgentPanelChromeTests`).
enum AgentPanelChrome {
    struct Visible: Equatable {
        var pageStrip: Bool
        var searchField: Bool
        var boardNote: Bool
    }

    /// Where a card's "‹ Back" (and Esc) goes. The panel: its list. The corner card: the full panel on
    /// its list, the corner card put away (the same as its expand).
    enum BackTarget: Equatable { case panelList, openPanelList }

    static func backTarget(isCorner: Bool) -> BackTarget { isCorner ? .openPanelList : .panelList }

    static func isDetail(isCardOpen: Bool, isPeeking: Bool, isEditingView: Bool) -> Bool {
        !isEditingView && (isCardOpen || isPeeking)
    }

    /// Detail = no strip, no search box (it stays mounted at zero height: it owns the card keys),
    /// no board note. The corner card never shows strip / search / note.
    static func visible(isDetail: Bool, isCorner: Bool, hasPageStrip: Bool, hasBoardNote: Bool) -> Visible {
        let list = !isDetail && !isCorner
        return Visible(pageStrip: list && hasPageStrip, searchField: list, boardNote: list && hasBoardNote)
    }
}
