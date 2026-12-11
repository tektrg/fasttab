import Foundation

/// Where one row's Done / Close pane press has got to. A row with no state is idle.
enum RowActionState: Equatable, Sendable {
    /// The request is in flight; the button is disabled.
    case busy(RowButton)
    /// The dashboard said something is at stake; one more press confirms.
    case confirming(RowButton, reason: String)
    /// The dashboard did it. The row is waiting for the next status update to
    /// show the result (Done: the stopped pane; Close pane: gone).
    case completed(RowButton)

    var button: RowButton {
        switch self {
        case .busy(let button), .confirming(let button, _), .completed(let button): button
        }
    }
}

/// What pressing a button should do, given where the row's action stands.
enum RowActionPlan: Equatable {
    case ignore
    case park
    case unpark
    /// Peek: opens/closes the pane peek for this row, whichever it currently is.
    case peek
    case openAnswer
    case openReview
    case openTerminal
    case openMessage
    /// Clear: straight to `MessageCardModel.sendDirect(to:text:)`, no card, no
    /// `MessageDraftValidator` (the exact string is pre-approved) and no confirm step.
    case sendQuickCommand(String)
    /// Compact: the dashboard's compact job with no instructions (`AgentPanelModel.startCompactJob`):
    /// no card, no confirm step; the row shows its progress, a failure goes to the footer.
    case startCompact
    case send(SessionActionKind, confirmed: Bool)
    /// Report to… / Stop reporting: straight to `AgentTreeModel.indentSelected()`/`outdentSelected()`
    /// (`AgentPanelModel.press`) — no card, no confirm step here (the model's own cross-project
    /// confirm dialog and ambiguous-chief picker, unchanged, still apply where they did before).
    case reportToNearestChief
    case stopReporting
    /// Pin / Unpin: the dashboard's shared pin list (`AgentPanelModel.setPinned`), shown at once.
    case setPinned(Bool)
    /// `AgentStatusSource.resumeOnNextAccount`: one request, its failure in the footer.
    case resumeOnNextAccount
}

/// The Done / Close pane press flow: press -> (confirm) -> done. Pure; the
/// panel model does the sending and the state bookkeeping.
enum RowActionMachine {
    static func plan(pressing button: RowButton, current: RowActionState?) -> RowActionPlan {
        switch current {
        case .busy?, .completed?:
            return .ignore   // one request at a time, and nothing more to do once it worked
        case .confirming?, nil:
            break
        }
        switch button {
        case .answer: return .openAnswer
        case .review: return .openReview
        case .openTerminal: return .openTerminal
        case .message: return .openMessage
        // Same as Enter on the row: `AgentSwitchCoordinator` opens a desktop session in its app.
        case .openInClaude, .openInAntigravity: return .openTerminal
        case .park: return .park
        case .unpark: return .unpark
        case .peek: return .peek
        case .compact: return .startCompact
        case .clear: return .sendQuickCommand("/clear")
        case .reportTo: return .reportToNearestChief
        case .stopReporting: return .stopReporting
        case .resumeOnNextAccount: return .resumeOnNextAccount
        case .pin: return .setPinned(true)
        case .unpin: return .setPinned(false)
        // The ⋯ trigger itself is never "pressed" (`RowMoreMenuView` opens natively on click; a
        // keyboard Enter on the highlighted trigger cannot pop a SwiftUI `Menu` programmatically —
        // see its doc comment). Its items reach `plan` as their own `RowButton`s instead.
        case .moreActions: return .ignore
        case .done, .closePane:
            guard let kind = button.sessionAction else { return .ignore }
            if case .confirming(let confirming, _)? = current, confirming == button {
                return .send(kind, confirmed: true)
            }
            return .send(kind, confirmed: false)
        }
    }

    /// The row's state once the dashboard has answered a press of `button`.
    /// A failure clears the state (never a stuck row) and hands back its message.
    static func state(after outcome: SessionActionOutcome, pressing button: RowButton) -> (state: RowActionState?, failure: String?) {
        switch outcome {
        case .succeeded: (.completed(button), nil)
        case .needsConfirmation(let reason): (.confirming(button, reason: reason), nil)
        case .failed(let message): (nil, message)
        }
    }
}
