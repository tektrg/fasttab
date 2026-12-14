import Foundation

/// A button on an agent row. Done and Close pane talk to the dashboard
/// (`sessionAction`); Park and Unpark go to the dashboard's shared park list (`TriageState` shows them at once); Answer opens
/// the answer card of a blocked question, Review opens the card of a permission box
/// (approve or deny), and Open terminal switches to the
/// agent (the way out for a blocker the panel cannot answer). Message opens the card
/// that types a line into a Claude agent that is not asking anything. Compact starts the
/// dashboard's compact job (Sonnet → `/compact` → model restored, `MessageCardModel.startCompactDirect`);
/// Clear types `/clear` straight through the Message pipeline (no card, no validator —
/// see `RowButtons.menuItems`). Done, Close pane, Compact and Clear never appear as their own
/// capsule; they live inside the `.moreActions` (⋯) menu (`RowMoreMenuView`), which is what
/// actually shows in the row's button strip and the ←/→ keyboard order.
enum RowButton: Hashable, Sendable {
    case answer
    case review
    case openTerminal
    case done
    case park
    case unpark
    /// Opens/closes the pane peek for this row — the button form of the old Space shortcut
    /// (which only fired with an empty search box; this works regardless).
    case peek
    case closePane
    case message
    /// A Claude Desktop row: opens that session in Claude.app (same path as Enter on the row).
    case openInClaude
    /// An Antigravity row: opens that session in Antigravity.app (same path as Enter on the row).
    case openInAntigravity
    case compact
    case clear
    /// Attaches this row to a chief — the ⋯ menu's equivalent of ⌘] (`AgentTreeModel.indentSelected`):
    /// nearest chief above in display order, or a picker if ambiguous. See `TreeRowActions`.
    case reportTo
    /// Detaches this row to Unassigned — the ⋯ menu's equivalent of ⌘[ / ⌘⌫.
    case stopReporting
    /// A herdr pane stuck on a Claude account wall: stop it and resume the session on the next
    /// login account (`POST /api/accounts/resume`). ⋯ menu only.
    case resumeOnNextAccount
    /// Pin / Unpin: the dashboard's shared pin list (`/api/pins`, same as Agent Bar web). ⋯ menu only;
    /// a Not running pin has its own Unpin button (`PinnedOffRowView`).
    case pin
    case unpin
    /// The ⋯ trigger that opens the overflow menu (Done / Close pane / Compact / Clear / Report to… / Stop reporting).
    case moreActions

    var title: String {
        switch self {
        case .answer: "Answer"
        case .review: "Review"
        case .openTerminal: "Open terminal"
        case .done: "Done"
        case .park: "Park"
        case .unpark: "Unpark"
        case .peek: "Peek"
        case .closePane: "Close pane"
        case .message: "Message"
        case .openInClaude: "Open in Claude"
        case .openInAntigravity: "Open in Antigravity"
        case .compact: "Compact"
        case .clear: "Clear"
        case .reportTo: "Report to…"
        case .stopReporting: "Stop reporting"
        case .resumeOnNextAccount: "Resume on next account"
        case .pin: "Pin"
        case .unpin: "Unpin"
        case .moreActions: "More actions"
        }
    }

    /// The dashboard request behind the button; nil for the local ones.
    /// The way out of a blocked agent: drawn red, the colour of "needs you".
    var isBlockedAction: Bool {
        self == .answer || self == .review || self == .openTerminal
    }

    var sessionAction: SessionActionKind? {
        switch self {
        case .done: .stop
        case .closePane: .close
        case .answer, .review, .openTerminal, .park, .unpark, .peek, .message, .openInClaude, .openInAntigravity, .compact, .clear, .reportTo,
             .stopReporting, .resumeOnNextAccount, .pin, .unpin, .moreActions: nil
        }
    }
}

/// One button as a row offers it: shown always, usable unless it has a reason not to be.
struct RowButtonSpec: Equatable, Sendable {
    let button: RowButton
    /// Why the button cannot be pressed (the dashboard's words); nil when usable.
    let disabledReason: String?
    /// The tooltip of a usable button, when it has something to add (e.g. how a message travels).
    var hint: String? = nil
    /// A Message button on a row whose turn ended on a question (Claude Desktop wrap_up): drawn as a red
    /// "Answer", always visible like a blocker's button; it still opens the message card (with the question).
    var answersWrapUp = false
    /// An Open in Antigravity button on a blocked Antigravity row, or an Open in Claude button on a Claude
    /// Desktop row waiting on a prompt no hook holds: drawn red and always visible like Open terminal.
    var opensBlockedApp = false
    /// A Message button on a "typing" row (`AgentSnapshot.isTypingDraft`): drawn as a red "Draft", always visible;
    /// it opens the message card on the unsent draft (Submit draft / Replace & send, `DraftCard`).
    var answersDraft = false
    /// A Message button on a "suggested" row (`AgentSnapshot.isSuggestion`): "Suggestion", always visible but NOT
    /// red (an offer, not a question); it opens the message card on Claude's suggestion (Send suggestion / Edit & send).
    var answersSuggestion = false

    var isEnabled: Bool { disabledReason == nil }

    /// Red, and shown on the row even when it is not selected.
    var isBlockedAction: Bool { button.isBlockedAction || answersWrapUp || opensBlockedApp || answersDraft }

    /// Shown on the row even when it is not selected, at its far right: every red button, and a Suggested row's
    /// plain "Suggestion".
    var isLeadAction: Bool { isBlockedAction || answersSuggestion }

    static let draftLabel = "Draft"
    static let suggestionLabel = "Suggestion"

    /// The label on the row: an Answer that cannot be pressed yet says why in one word.
    var label: String {
        if answersSuggestion { return Self.suggestionLabel }
        if answersDraft { return Self.draftLabel }
        if answersWrapUp { return RowButton.answer.title }
        if opensBlockedApp, button == .openInClaude { return "Answer in Claude" }
        return button == .answer && disabledReason == RowButtons.readingOptionsReason ? "Reading…" : button.title
    }
}

/// Which buttons a row shows, in left-to-right order, and what its overflow menu holds. Pure.
enum RowButtons {
    static let missingRowIdReason = "The dashboard did not identify this agent."
    static let refusedFallbackReason = "The dashboard refuses this right now."
    static let readingOptionsReason = "The agent's options are still being read (a few seconds). Open its terminal meanwhile."

    /// The row's capsule strip, left to right, ending in the ⋯ trigger when it has anything to
    /// show. Done and Close pane are never in this list — see `menuItems(for:)`.
    static func available(for agent: AgentSnapshot) -> [RowButtonSpec] {
        let buttons = sectionButtons(for: agent)
        guard !(accountItems(for: agent) + pinItems(for: agent)).isEmpty,
              !buttons.contains(where: { $0.button == .moreActions }) else { return buttons }
        return buttons + [RowButtonSpec(button: .moreActions, disabledReason: nil)]
    }

    private static func sectionButtons(for agent: AgentSnapshot) -> [RowButtonSpec] {
        switch agent.section {
        case .needsYou, .olderQuestions, .finished:
            needsYouButtons(for: agent)
        case .suggested:
            suggestedButtons(for: agent)
        case .parked:
            [RowButtonSpec(button: .unpark, disabledReason: nil), RowButtonSpec(button: .peek, disabledReason: nil)]
                + openInClaudeButton(for: agent) + messageButton(for: agent) + moreActionsButton(for: agent)
        case .ended where agent.actions.close.isEnabled:
            moreActionsButton(for: agent)
        case .working:
            openInClaudeButton(for: agent) + messageButton(for: agent) + moreActionsButton(for: agent)
        case .sleeping:
            openInClaudeButton(for: agent)   // wakes it, same as Enter; nothing else runs until it does
        case .ended:
            []
        }
    }

    /// The ⋯ menu's own items for this row: Done, or Close pane where Stop is refused but Close is not
    /// (`endItem`; an ended row with an open pane gets Close pane) plus Compact/Clear when the row is
    /// message-eligible. Independent of `available(for:)` so a menu-item press (`AgentPanelModel.press`)
    /// can be authorized even though the item itself never appears in the capsule strip.
    static func menuItems(for agent: AgentSnapshot) -> [RowButtonSpec] {
        sectionMenuItems(for: agent) + accountItems(for: agent) + pinItems(for: agent)
    }

    /// Pin / Unpin, last in the menu, on every row the dashboard can pin (a `pinKey`, a dashboard with pins).
    /// At the limit Pin stays, greyed, saying why (`AgentPins.maxPins`).
    private static func pinItems(for agent: AgentSnapshot) -> [RowButtonSpec] {
        switch agent.pinStatus {
        case .unavailable: []
        case .unpinned: [RowButtonSpec(button: .pin, disabledReason: nil, hint: "Keep at the top of the list, on every device")]
        case .unpinnedFull: [RowButtonSpec(button: .pin, disabledReason: AgentPins.limitMessage)]
        case .pinned: [RowButtonSpec(button: .unpin, disabledReason: nil)]
        }
    }

    /// "Resume on next account": a herdr pane showing a Claude account wall, whatever its section.
    private static func accountItems(for agent: AgentSnapshot) -> [RowButtonSpec] {
        guard agent.limitWall, agent.host.isHerdr, agent.paneId != nil else { return [] }
        return [RowButtonSpec(button: .resumeOnNextAccount, disabledReason: nil)]
    }

    private static func sectionMenuItems(for agent: AgentSnapshot) -> [RowButtonSpec] {
        switch agent.section {
        case .needsYou where agent.blockedOnYou == nil, .olderQuestions where agent.blockedOnYou == nil, .finished, .suggested:
            [endItem(for: agent)] + quickCommandItems(for: agent)
        case .parked:
            [endItem(for: agent)] + quickCommandItems(for: agent)
        case .ended where agent.actions.close.isEnabled:
            [spec(.closePane, for: agent)]
        case .working:
            quickCommandItems(for: agent)
        default:
            []
        }
    }

    /// The menu's way to end the session, as the web remote's `resolveEndStage`: Done (Stop) when the dashboard
    /// allows it, else Close pane when that is allowed (a remote row: Stop only kills this Mac's own processes,
    /// so the dashboard refuses it on oracle/Air panes but closes their tab), else the greyed Done with its reason.
    private static func endItem(for agent: AgentSnapshot) -> RowButtonSpec {
        let done = spec(.done, for: agent)
        guard !done.isEnabled, agent.rowId != nil, agent.actions.close.isEnabled else { return done }
        return spec(.closePane, for: agent)
    }

    /// Whether `button` is one this row currently allows pressing right now — whichever list it
    /// lives in, the capsule strip (`available`) or the ⋯ menu (`menuItems`). `AgentPanelModel.press`
    /// gates every press through this, so a menu selection is authorized the same way a capsule tap is.
    static func isPressable(_ button: RowButton, on agent: AgentSnapshot) -> Bool {
        if let spec = available(for: agent).first(where: { $0.button == button }) { return spec.isEnabled }
        if let spec = menuItems(for: agent).first(where: { $0.button == button }) { return spec.isEnabled }
        return false
    }

    /// Message, last so the existing keyboard order (→ lands on the ⋯ trigger) is unchanged. Only a live
    /// agent whose prompts the dashboard can see (Claude, or an OpenCode / Codex row with fresh exact
    /// status; a best-guess row has no hook data, and the dashboard's `messageRefusal` has the last word)
    /// that the dashboard can address by row, and that is not asking anything (a parked row that is
    /// still blocked stays "just parked").
    /// A status-only Claude session gets it too when its inbox can take the message (`MessageRoute`).
    private static func messageButton(for agent: AgentSnapshot) -> [RowButtonSpec] {
        guard let route = messageRoute(for: agent) else { return [] }
        if let question = agent.wrapUpQuestion {
            return [RowButtonSpec(button: .message, disabledReason: nil, hint: question.ask, answersWrapUp: true)]
        }
        return [RowButtonSpec(button: .message, disabledReason: nil, hint: route.caption)]
    }

    /// A "typing" row's way to its draft. Not gated on `messageRoute`: a plain message is refused while the box
    /// holds a draft, and the draft endpoint has its own server-side gates (its refusal is shown on the card).
    private static func draftButton(for agent: AgentSnapshot) -> [RowButtonSpec] {
        guard agent.isTypingDraft, agent.blocker == nil, agent.rowId != nil, agent.canFocus,
              agent.host.isHerdr, agent.paneId != nil else { return [] }
        return [RowButtonSpec(button: .message, disabledReason: nil, hint: "Unsent text in its input box", answersDraft: true)]
    }

    /// A "suggested" row's way to Claude's suggestion: same gates as the Typing row's Draft (the draft endpoint has
    /// its own server-side gates; a refusal shows on the card).
    private static func suggestionButton(for agent: AgentSnapshot) -> [RowButtonSpec] {
        guard agent.isSuggestion, agent.blocker == nil, agent.rowId != nil, agent.canFocus,
              agent.host.isHerdr, agent.paneId != nil else { return [] }
        return [RowButtonSpec(button: .message, disabledReason: nil, hint: "Claude suggests a next message", answersSuggestion: true)]
    }

    /// A Suggested row (a done turn with Claude's suggested next message): its plain Suggestion leads; without one
    /// (an older card-less read) it is a finished row with the usual Message.
    private static func suggestedButtons(for agent: AgentSnapshot) -> [RowButtonSpec] {
        let park = RowButtonSpec(button: .park, disabledReason: nil)
        let peek = RowButtonSpec(button: .peek, disabledReason: nil)
        let lead = suggestionButton(for: agent)
        guard lead.isEmpty else { return lead + [peek, park] + moreActionsButton(for: agent) }
        return [peek, park] + messageButton(for: agent) + moreActionsButton(for: agent)
    }

    /// A Claude Desktop row in Needs you because its session is `waiting` on a prompt (the dashboard's needs-you
    /// entry; a hook-held prompt is a blocker and never gets here), not because its turn ended on a wrap_up question.
    private static func waitsInClaudeDesktop(_ agent: AgentSnapshot) -> Bool {
        guard case .claudeDesktop = agent.host else { return false }
        return agent.section.asksTheUser && agent.awaitsPrompt && agent.hookRequest == nil && agent.wrapUpQuestion == nil
    }

    /// A desktop-app row's way into its session in Claude.app or Antigravity.app (Enter does the same).
    private static func openInClaudeButton(for agent: AgentSnapshot) -> [RowButtonSpec] {
        switch agent.host {
        case .claudeDesktop:
            return [RowButtonSpec(button: .openInClaude, disabledReason: nil)]
        case .antigravity:
            return [RowButtonSpec(button: .openInAntigravity, disabledReason: nil)]
        case .herdr, .claudeCLI:
            return []
        }
    }

    /// Same eligibility gate as `messageButton` — Compact/Clear are typed through the same
    /// Message pipeline (`MessageCardModel.sendDirect`), so a row that cannot take a message
    /// cannot take these either. Mirrors the web remote's `canMessage`: hook data, or the
    /// dashboard's `messageVia: "pane"` (a remote Claude pane has no hook data), and no
    /// `messageRefusal` (the dashboard's blind-agent gate). The card still reads the pane before
    /// every send, and the dashboard re-reads it.
    private static func messageRoute(for agent: AgentSnapshot) -> MessageRoute? {
        guard agent.blocker == nil, agent.rowId != nil, agent.canFocus,
              agent.hasHookData || agent.messagesViaPane,
              agent.messageRefusal == nil else { return nil }
        return MessageRoute(agent: agent)
    }

    /// Whether `agent` can take `/compact` / `/clear` right now: message-eligible (not asking
    /// anything, a Claude agent the dashboard addresses) through a real terminal, never an inbox,
    /// and with hook data (as the web remote's `takesQuickCommands`: a remote pane without hooks
    /// takes free text only). The one gate for the ⋯ menu's Compact/Clear and Park's automatic `/compact`.
    static func takesQuickCommands(_ agent: AgentSnapshot) -> Bool {
        agent.hasHookData && messageRoute(for: agent)?.allowsQuickCommands == true
    }

    /// Whether the dashboard's compact job (`POST /api/session/compact`, gotcha 9) can serve `agent`:
    /// a message-eligible Claude pane (`MessageRoute.pane`; never an inbox, OpenCode/Codex pane or
    /// blocked row). Unlike `takesQuickCommands` it does NOT need hook data: the job reads the pane
    /// itself before every step and reaches a remote pane (`air-m1:…`) over ssh like a message, so
    /// a remote Claude pane is served too. The one gate for every compact in Agent Bar: the ⋯ menu's
    /// Compact, Park's compact and a `/compact` typed in Tab-tag / Jev / Peek compose.
    static func takesCompactJob(_ agent: AgentSnapshot) -> Bool {
        messageRoute(for: agent)?.allowsQuickCommands == true
    }

    /// Compact/Clear need a real terminal: never offered on an inbox route. Compact runs as the
    /// dashboard's compact job (`takesCompactJob`, remote panes too); Clear is still typed (`takesQuickCommands`).
    private static func quickCommandItems(for agent: AgentSnapshot) -> [RowButtonSpec] {
        (takesCompactJob(agent) ? [RowButtonSpec(button: .compact, disabledReason: nil)] : [])
            + (takesQuickCommands(agent) ? [RowButtonSpec(button: .clear, disabledReason: nil)] : [])
    }

    /// The ⋯ trigger itself: shown only while at least one of its items is actually usable (never a
    /// menu that opens onto nothing but a disabled row — the same rule `usableButtons` already
    /// applies to a disabled Done/Close pane today).
    private static func moreActionsButton(for agent: AgentSnapshot) -> [RowButtonSpec] {
        menuItems(for: agent).contains(where: \.isEnabled) ? [RowButtonSpec(button: .moreActions, disabledReason: nil)] : []
    }

    /// A blocked agent is cleared by answering it (or in its terminal), so it
    /// offers that in place of Done; Park stays for setting it aside.
    private static func needsYouButtons(for agent: AgentSnapshot) -> [RowButtonSpec] {
        let park = RowButtonSpec(button: .park, disabledReason: nil)
        let peek = RowButtonSpec(button: .peek, disabledReason: nil)
        switch agent.blockedOnYou {
        case .question?: return [RowButtonSpec(button: .answer, disabledReason: nil), peek, park]
        case .questionLoading?: return [RowButtonSpec(button: .answer, disabledReason: readingOptionsReason), peek, park]
        case .permissionReview?: return [RowButtonSpec(button: .review, disabledReason: nil), peek, park]
        case .questionNotAnswerable?, .permission?:
            if case .antigravity = agent.host {
                return [RowButtonSpec(button: .openInAntigravity, disabledReason: nil, opensBlockedApp: true), peek, park]
            }
            return [RowButtonSpec(button: .openTerminal, disabledReason: nil), peek, park]
        case nil where !draftButton(for: agent).isEmpty:
            // Unsent text in the input box: its red Draft (the message card on the draft) leads, like a blocker's.
            return draftButton(for: agent) + [peek, park] + moreActionsButton(for: agent)
        case nil where agent.wrapUpQuestion != nil && !messageButton(for: agent).isEmpty:
            // The turn ended on a question: its red Answer (the message card) leads, like a blocker's.
            return messageButton(for: agent) + [peek, park] + openInClaudeButton(for: agent) + moreActionsButton(for: agent)
        case nil where waitsInClaudeDesktop(agent):
            // Claude Desktop is showing a question / permission prompt no hook holds (hook not installed, past
            // its lifetime, or a prompt Claude never hands to hooks): it can only be answered there, so the
            // way there is the row's red chip.
            return [peek, park, RowButtonSpec(button: .openInClaude, disabledReason: nil, opensBlockedApp: true)]
                + messageButton(for: agent) + moreActionsButton(for: agent)
        case nil: return [peek, park] + openInClaudeButton(for: agent) + messageButton(for: agent) + moreActionsButton(for: agent)
        }
    }

    /// What the row actually draws as capsules, from the full `available` list: only the red
    /// blocker button (Answer / Review / Open terminal / a wrap-up's Answer) and the ⋯ trigger,
    /// plus any button in `keeping` — the one the keyboard is on, or one mid-press — so ←/→ + Enter
    /// never lands on something invisible. Everything else lives in the ⋯ menu (`movedIntoMenu`).
    static func stripSpecs(_ specs: [RowButtonSpec], keeping: Set<RowButton> = []) -> [RowButtonSpec] {
        specs.filter { $0.isLeadAction || $0.button == .moreActions || keeping.contains($0.button) }
    }

    /// What an UNSELECTED row draws: only its red buttons (a blocker's Answer / Review / Open terminal, a wrap-up's
    /// Answer, a blocked app's Open in …), so a row waiting on the user can never be missed. Keyed on the spec, not
    /// on `blockedOnYou`: a Desktop row waiting on a prompt no hook holds has no blocker but does have a red chip.
    /// A Suggested row's plain Suggestion shows too (`isLeadAction`), drawn neutral.
    static func unselectedStrip(_ specs: [RowButtonSpec]) -> [RowButtonSpec] {
        stripSpecs(specs).filter(\.isLeadAction)
    }

    /// Left-to-right drawing order of the strip: the red blocker button (Answer / Review / Open
    /// terminal) is always last, at the row's far right, so hover-only buttons appear to its left and
    /// it never moves when the row is hovered or selected.
    static func drawingOrder(_ specs: [RowButtonSpec]) -> [RowButtonSpec] {
        specs.filter { !$0.isLeadAction } + specs.filter(\.isLeadAction)
    }

    /// The text buttons that used to be capsules (Peek, Park/Unpark, Open in Claude, Message…) and
    /// now open from the ⋯ menu, in their old left-to-right order.
    static func movedIntoMenu(_ specs: [RowButtonSpec]) -> [RowButtonSpec] {
        specs.filter { !$0.isLeadAction && $0.button != .moreActions }
    }

    /// The buttons the keyboard can land on, in the strip's drawing order (`drawingOrder`), so ←/→
    /// move left/right on screen (the ⋯ trigger is a stop, not a way into its own items — see
    /// `RowMoreMenuView`'s doc comment for why).
    static func usableButtons(for agent: AgentSnapshot) -> [RowButton] {
        drawingOrder(available(for: agent)).filter(\.isEnabled).map(\.button)
    }

    private static func spec(_ button: RowButton, for agent: AgentSnapshot) -> RowButtonSpec {
        guard let kind = button.sessionAction else { return RowButtonSpec(button: button, disabledReason: nil) }
        guard agent.rowId != nil else { return RowButtonSpec(button: button, disabledReason: missingRowIdReason) }
        let availability = agent.actions.availability(of: kind)
        guard availability.isEnabled else {
            return RowButtonSpec(
                button: button,
                disabledReason: RowActionText.plainReason(availability.reason) ?? refusedFallbackReason
            )
        }
        return RowButtonSpec(button: button, disabledReason: nil)
    }
}

/// ←/→ across a row's buttons. Pure.
enum RowButtonHighlight {
    /// Moves one button (+1 right, -1 left) among `buttons`. From nothing
    /// highlighted, right lands on the first and left stays put; right at the
    /// last button stays there; left off the first un-highlights (nil).
    static func moved(from current: RowButton?, by step: Int, in buttons: [RowButton]) -> RowButton? {
        guard !buttons.isEmpty else { return nil }
        guard let current, let index = buttons.firstIndex(of: current) else {
            return step > 0 ? buttons.first : nil
        }
        let target = index + step
        if target < 0 { return nil }
        return buttons[min(target, buttons.count - 1)]
    }

    /// The highlight after the row's buttons changed under it: kept while that button still exists.
    static func reconciled(_ current: RowButton?, in buttons: [RowButton]) -> RowButton? {
        guard let current, buttons.contains(current) else { return nil }
        return current
    }
}
