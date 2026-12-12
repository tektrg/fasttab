import Foundation

/// Outcome of asking the status backend to switch to an agent.
struct FocusResult: Equatable, Sendable {
    let succeeded: Bool
    /// Plain-English failure reason when `succeeded` is false.
    let errorMessage: String?

    static let success = FocusResult(succeeded: true, errorMessage: nil)
    static func failure(_ message: String) -> FocusResult {
        FocusResult(succeeded: false, errorMessage: message)
    }
}

/// Outcome of reading a pane's current screen (for the peek).
enum PaneScreenResult: Equatable, Sendable {
    case screen(lines: [String], readAt: Date)
    case failure(String)
}

/// Where AgentBar gets agent status from and how it acts on it. It acts only
/// on the user's explicit action: switching, Stop / Close (Done), and sending
/// the answer the user picked to an agent's open question. Today that is
/// the SideApp chief dashboard (`DashboardStatusSource`); a standalone status
/// service can replace it without touching the UI.
protocol AgentStatusSource: ParkletChiefsSource {
    /// Every refresh, in order. Includes `.down` snapshots when the backend is
    /// unreachable or unhealthy. Single consumer.
    var updates: AsyncStream<StatusSnapshot> { get }

    /// Brings the agent's terminal tab to the front.
    func focus(paneId: String) async -> FocusResult

    /// Current screen text of a pane. Slow (~2.5s): call on demand, never poll.
    func paneScreen(paneId: String) async -> PaneScreenResult

    /// Sends the user's answer to the question open in the pane. `question` is the
    /// one the user was shown: the dashboard refuses when the pane no longer
    /// shows it. Never call twice for one decision: a slow reply may still have
    /// landed, and a repeat could answer the next question.
    func answer(paneId: String, choice: AnswerChoice, question: QuestionIdentity) async -> AnswerResult

    /// Sends the user's decision on the permission box open in the pane. `permission` is
    /// the box exactly as the pane reads now: the dashboard refuses (and presses nothing)
    /// unless the box in the pane still equals it. Never call twice for one decision.
    func permission(paneId: String, choice: PermissionChoice, permission: PermissionPrompt) async -> PermissionResult

    /// Picks row `index` (1-based) of the plan-approval box open in the pane. `text` goes only with the
    /// feedback row ("Tell Claude what to change"). `permission` is the box as the pane reads now, option
    /// labels included: the dashboard refuses unless the box it reads still equals it. Never call twice for one decision.
    func selectPlanOption(paneId: String, index: Int, text: String?, permission: PermissionPrompt) async -> PermissionResult

    /// Answers a status-only session's prompt held by the dashboard's hook bridge (`HookRequest`), by its id.
    /// No pane is read or typed into. Never call twice for one decision.
    func answerHookRequest(requestId: String, answer: HookAnswer) async -> HookAnswerOutcome

    /// Stops the agent or closes its pane (the dashboard's ladder). Destructive:
    /// call only for an explicit user press. `confirmed` is true only for the
    /// second press after `.needsConfirmation`.
    func perform(_ kind: SessionActionKind, rowId: String, confirmed: Bool) async -> SessionActionOutcome

    /// Types `text` (already one line, no leading "/") into the agent's input and submits it.
    /// `confirmed` is true only for the second press after `.needsConfirmation`. Never call
    /// twice for one message: a slow reply may still have landed.
    func sendMessage(rowId: String, text: String, confirmed: Bool) async -> MessageSendOutcome

    /// Stores one image on the dashboard for a later `sendMessage(…attachments:)`: its id, or why not.
    func uploadImage(_ image: MessageImage) async -> Result<String, ImageUploadFailure>

    /// `sendMessage` with uploaded image ids; the dashboard appends each image's file path to the text.
    func sendMessage(rowId: String, text: String, confirmed: Bool, attachments: [String]) async -> MessageSendOutcome

    /// A wrap_up button answer: like `sendMessage`, flagged so the dashboard tags the text as the user's
    /// answer (`session_inbox.WRAP_UP_ANSWER_PREFIX`).
    func sendWrapUpAnswer(rowId: String, text: String, confirmed: Bool) async -> MessageSendOutcome

    /// The user's yes to the paid fallback account `id` (`PendingFallbackApproval`). Never call twice for one press.
    func approveFallback(id: String) async -> AccountActionOutcome

    /// Stops the walled Claude in `paneId` and resumes its session on the next login account.
    func resumeOnNextAccount(paneId: String) async -> AccountActionOutcome

    /// Parks (or unparks) rows on the dashboard's shared park list, by `AgentSnapshot.pinKey`.
    func setParked(_ parked: Bool, pinKeys: [String]) async -> AccountActionOutcome

    /// Pins (or unpins) one row on the dashboard's shared pin list (`POST /api/pins`), by `pinKey`.
    /// `name` is the row label, shown while the session is gone. Idempotent on the server.
    func setPinned(_ pinned: Bool, key: String, name: String) async -> PinWriteOutcome

    /// The full latest assistant message of a row's session, read by the dashboard (the only way to
    /// reach a row on another machine). Nil on any failure: the caller falls back to its short copy.
    func latestMessage(rowId: String) async -> String?

    /// The multi-question AskUserQuestion form a row's agent is waiting on, read by the dashboard from the
    /// session's transcript (same `GET /api/session/latest`; the only way to reach a row on another machine).
    /// Nil when there is none, or on any failure: the card then stays on its scraped single question.
    func pendingForm(rowId: String) async -> PendingQuestionForm?

    /// `POST /api/session/compact`: starts the dashboard's compact job for a row (switch to Sonnet for this
    /// session, compact, restore the model, send `followUp`). Never call twice for one press: an
    /// `.uncertain` reply is looked up with `compactJob(rowId:)`, not re-posted.
    func startCompact(rowId: String, actor: String, instructions: String?, followUp: String?) async -> CompactStartOutcome

    /// `GET /api/session/compact?rowId=`: the row's running job, else its last one finished < 30 min ago.
    func compactJob(rowId: String) async -> CompactJobRead

    /// `GET /api/session/compact/<id>`: one job, polled while it runs.
    func compactJob(id: String) async -> CompactJobRead

    /// `POST /api/session/draft`: submits or replaces a "typing" row's unsent draft (`DraftCard`). Never call twice
    /// for one press: an `.uncertain` reply may have sent it.
    func sendDraft(_ request: DraftActionRequest) async -> DraftActionOutcome
}

/// Why an image didn't upload, in words. Nothing was sent.
struct ImageUploadFailure: Error, Equatable, Sendable {
    let reason: String
}

extension AgentStatusSource {
    func latestMessage(rowId: String) async -> String? { nil }

    func pendingForm(rowId: String) async -> PendingQuestionForm? { nil }

    func startCompact(rowId: String, actor: String, instructions: String?, followUp: String?) async -> CompactStartOutcome {
        .failed("This status source cannot compact an agent.")
    }

    /// Sources without compact jobs have none to show.
    func compactJob(rowId: String) async -> CompactJobRead { .none }

    func compactJob(id: String) async -> CompactJobRead { .none }

    func sendDraft(_ request: DraftActionRequest) async -> DraftActionOutcome {
        .refused(error: "This status source cannot send drafts.", code: nil)
    }

    func sendWrapUpAnswer(rowId: String, text: String, confirmed: Bool) async -> MessageSendOutcome {
        await sendMessage(rowId: rowId, text: text, confirmed: confirmed)
    }

    func uploadImage(_ image: MessageImage) async -> Result<String, ImageUploadFailure> {
        .failure(ImageUploadFailure(reason: "This status source cannot take images."))
    }

    func sendMessage(rowId: String, text: String, confirmed: Bool, attachments: [String]) async -> MessageSendOutcome {
        guard attachments.isEmpty else { return .failed("This status source cannot send images.") }
        return await sendMessage(rowId: rowId, text: text, confirmed: confirmed)
    }

    /// Sources that cannot message an agent refuse, in words.
    func sendMessage(rowId: String, text: String, confirmed: Bool) async -> MessageSendOutcome {
        .failed("This status source cannot send messages.")
    }

    /// Sources that cannot decide permission boxes refuse, in words.
    func permission(paneId: String, choice: PermissionChoice, permission: PermissionPrompt) async -> PermissionResult {
        .unsupported("This status source cannot approve or deny from here.")
    }

    func selectPlanOption(paneId: String, index: Int, text: String?, permission: PermissionPrompt) async -> PermissionResult {
        .unsupported("This status source cannot answer a plan from here.")
    }

    func answerHookRequest(requestId: String, answer: HookAnswer) async -> HookAnswerOutcome {
        .failed("This status source cannot answer Claude sessions outside herdr.")
    }

    func approveFallback(id: String) async -> AccountActionOutcome {
        .failed("This status source cannot switch Claude accounts.")
    }

    func resumeOnNextAccount(paneId: String) async -> AccountActionOutcome {
        .failed("This status source cannot switch Claude accounts.")
    }

    func setParked(_ parked: Bool, pinKeys: [String]) async -> AccountActionOutcome {
        .failed("This status source has no shared park list.")
    }

    func setPinned(_ pinned: Bool, key: String, name: String) async -> PinWriteOutcome {
        .failed("This status source has no pins.", pins: nil)
    }
}
