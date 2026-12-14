import AppKit
import Combine

/// Observable state behind the message card: opens it on a live agent, holds the draft, and
/// sends it once per press. Rules for the draft and the card's phases live in the pure
/// `MessageDraftValidator` / `MessageCard`.
///
/// Safety rules: nothing is sent unless the pane was read just before and shows neither a
/// question picker nor a permission box (typed text would answer or deny it); a message goes out
/// only from a press that means "send", one at a time per agent. A card send (`pressSend`) is
/// never retried on its own (a timeout says it may have gone through); a busy agent's message
/// needs a second press. A headless send (`sendDirect` — Jev routing, Tab-tag compose, quick
/// commands) is different: its caller sees every outcome via `onDirectSendOutcome` and, for a
/// `.failed` one (nothing reached the agent), retries it a few times before giving up — an
/// `.uncertain` one is still never retried, same double-send reason as the card.
@MainActor
final class MessageCardModel: ObservableObject {
    static let noSourceMessage = "No status dashboard to send the message to."
    static let sendingLabel = "Sending message…"
    /// How long the row says "Message sent" / "Message queued" in place of its buttons.
    static let sentLabelSeconds: TimeInterval = 6

    @Published private(set) var card: MessageCard?
    /// A "typing" row's unsent draft (Submit draft / Replace & send), or a "suggested" row's offer (Send suggestion /
    /// Edit & send), shown in place of the message box.
    let draft: DraftCardModel
    private var draftChanges: AnyCancellable?

    /// Where messages go; set by the host, replaced with the dashboard address.
    var statusSource: (any AgentStatusSource)?
    /// A sentence for the panel's footer (a message that never reached the agent, said after the card is gone).
    var onNotice: (String) -> Void = { _ in }
    /// Esc pressed inside the card's text field: the host may use it to close a failure notice first
    /// (true = used up, the card stays as it is).
    var consumeEscape: () -> Bool = { false }
    /// The card's text field lost the keyboard: the host gives it back to the search field.
    var onReleaseKeyboard: () -> Void = {}
    /// Every `sendDirect` outcome (never a card send), so the host can drive its own retry —
    /// `sendDirect` only reports whether an attempt *started*, not how it landed.
    var onDirectSendOutcome: (_ agentID: String, _ label: String, _ text: String, _ outcome: MessageSendOutcome) -> Void = { _, _, _, _ in }

    private let loadSessionContext: AnswerCardModel.SessionContextLoad
    private let contextLoader = LatestResultLoader<SessionContext>()
    private let now: () -> Date
    private let sentLabelSeconds: TimeInterval
    /// Agents whose message is on its way (the row shows a spinner; the card, if open, is busy).
    private var inFlight: Set<String> = []
    private var sentLabels: [String: (text: String, until: Date)] = [:]
    /// Bumped when the dashboard changes: replies from the old one are dropped.
    private var epoch = 0
    /// The open card's `/compact` job (Claude panes only): one per card, stopped when the card closes.
    private var compactFollower: CompactJobFollower?
    private let makeCompactFollower: @MainActor (String, any AgentStatusSource) -> CompactJobFollower

    init(
        now: @escaping () -> Date = Date.init,
        sentLabelSeconds: TimeInterval = MessageCardModel.sentLabelSeconds,
        loadSessionContext: @escaping AnswerCardModel.SessionContextLoad = AnswerCardModel.readTranscript,
        makeCompactFollower: @escaping @MainActor (String, any AgentStatusSource) -> CompactJobFollower = { CompactJobFollower(rowId: $0, source: $1) }
    ) {
        self.now = now
        self.sentLabelSeconds = sentLabelSeconds
        self.loadSessionContext = loadSessionContext
        self.makeCompactFollower = makeCompactFollower
        self.draft = DraftCardModel()
        draftChanges = draft.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        draft.onSent = { [weak self] agentID in self?.draftWasSent(agentID: agentID) }
    }

    var isOpen: Bool { card != nil }

    // MARK: - Opening and closing

    /// Opens the card on `agent`. False when the row does not offer Message, or (with a reason for
    /// the footer, when there is one) when there is nowhere to send to.
    @discardableResult
    func open(_ agent: AgentSnapshot) -> Bool {
        guard RowButtons.usableButtons(for: agent).contains(.message),
              let route = MessageRoute(agent: agent), let rowId = agent.rowId, !inFlight.contains(agent.id)
        else { return false }
        guard statusSource != nil else {
            onNotice(Self.noSourceMessage)
            return false
        }
        close()
        card = MessageCard(agent: agent, route: route, rowId: rowId)
        if let source = statusSource, agent.answersWithDraftCard {
            draft.open(agent, send: { await source.sendDraft($0) })
        }
        loadContext()
        followCompact(rowId: rowId, route: route)
        return true
    }

    /// Closes the card. A message already on its way carries on: its result still reaches the row or the footer.
    /// A compact job runs on in the dashboard; the card just stops watching it.
    func close() {
        contextLoader.cancel()
        compactFollower?.stop()
        compactFollower = nil
        cardCompactPress = nil
        followUpPutBack = false
        draft.close()
        card = nil
    }

    /// Forgets everything about the old dashboard's agents (compact jobs run on there, unwatched).
    func reset() {
        epoch += 1
        close()
        inFlight = []
        sentLabels = [:]
        directCompacts.values.forEach { $0.stop() }
        directCompacts = [:]
        draft.reset()
    }

    // MARK: - Keys and clicks

    /// Every edit of the text field.
    func setDraft(_ text: String) {
        guard var card else { return }
        card.setDraft(text)
        self.card = card
    }

    /// A paste or drop of images into the text box. Sized down here (on the main actor: a few
    /// images at most, and AppKit image drawing wants it).
    func addImages(_ images: [NSImage]) {
        guard var card else { return }
        card.addImages(images.map(MessageImage.prepare))
        self.card = card
    }

    func removeImage(_ id: UUID) {
        guard var card else { return }
        card.removeImage(id)
        self.card = card
    }

    /// Esc: a failure notice goes first, then the card closes (not while its message is on its way).
    func handleEscape() {
        guard let card, !consumeEscape(), card.phase == .editing, compactProgress != .starting,
              !draft.isSending(rowId: card.rowId) else { return }
        if card.canGoBackToChoices {
            showChoices()   // the box over an open question: Esc goes back to its buttons first
            return
        }
        close()
        onReleaseKeyboard()
    }

    /// "Message" on the question's buttons pane: swap the buttons for the box.
    func showComposer() {
        guard var card else { return }
        card.showComposer()
        self.card = card
    }

    /// "Back to choices": swap the box for the question's buttons (the draft is kept).
    func showChoices() {
        guard var card else { return }
        card.showChoices()
        self.card = card
    }

    /// Return in the text field, Enter in the list, the Send button.
    func pressSend() { pressSend(isWrapUpAnswer: false) }

    private func pressSend(isWrapUpAnswer: Bool) {
        // A wrap_up action whose message is a `/compact` (Claude pane only) is a compact job too.
        if let compactDraft = card?.compactDraft {
            pressCompact(compactDraft)
            return
        }
        guard var card, let statusSource, let text = card.sendableText else { return }
        let confirmed = card.isConfirming
        guard card.beginSending() else { return }
        self.card = card
        inFlight.insert(card.agentID)
        objectWillChange.send()
        let request = Request(agentID: card.agentID, label: card.label, route: card.route, rowId: card.rowId, text: text, confirmed: confirmed, isDirect: false, images: isWrapUpAnswer ? [] : card.images, isWrapUpAnswer: isWrapUpAnswer)
        let epoch = epoch
        Task { [weak self] in
            let outcome = await Self.deliver(request, via: statusSource)
            self?.finishSend(outcome, of: request, epoch: epoch)
        }
    }

    /// A wrap_up action button on the card: sends that action's message, exactly like typing it and pressing Send
    /// (same one-send-per-press, outcome on the card, card closes once sent). Replaces any typed draft.
    func pressWrapUpAction(_ action: WrapUpQuestion.Action) {
        guard let card, card.phase == .editing, card.wrapUpQuestion?.actions.contains(action) == true else { return }
        setDraft(action.message)
        pressSend(isWrapUpAnswer: true)
    }

    /// Sends `text` straight to `agent`, with no card ever opened (Shift+Return routing, Tab-tag
    /// compose). Same pre-send pane guard, one-flight-per-agent tracking, and row spinner/"Message
    /// sent" label as `pressSend()` — `finishSend` already treats "no card open for this agent" as
    /// the normal case (every outcome reaches `onDirectSendOutcome` instead of a card). False when the row
    /// cannot take a message right now (same eligibility as `open(_:)`, but never opens anything).
    ///
    /// Always sent `confirmed: true`: unlike the card, there is no UI here to show a "the agent is
    /// mid-turn, send anyway?" prompt and wait for a second press, so a busy agent must just queue
    /// on the first attempt rather than dead-end with "not sent, open Message again." The pre-send
    /// pane guard above (open question/permission box) still applies regardless of `confirmed`.
    @discardableResult
    func sendDirect(to agent: AgentSnapshot, text: String) -> Bool {
        guard RowButtons.usableButtons(for: agent).contains(.message),
              let statusSource, let route = MessageRoute(agent: agent), let rowId = agent.rowId,
              !inFlight.contains(agent.id)
        else { return false }
        inFlight.insert(agent.id)
        objectWillChange.send()
        let request = Request(agentID: agent.id, label: agent.label, route: route, rowId: rowId, text: text, confirmed: true, isDirect: true)
        let epoch = epoch
        Task { [weak self] in
            let outcome = await Self.deliver(request, via: statusSource)
            self?.finishSend(outcome, of: request, epoch: epoch)
        }
        return true
    }

    // MARK: - Compact

    /// Where the open card's `/compact` job has got to (`.idle` with no card, or on a route without compact).
    var compactProgress: CompactProgress { compactFollower?.progress ?? .idle }

    /// Send is on: the draft can go, and a `/compact` draft waits while a compact is already starting or running.
    var canSend: Bool {
        guard let card, card.canSend else { return false }
        return card.compactDraft == nil || !compactProgress.isBusy
    }

    /// A `/compact` draft: the dashboard runs the whole job (wait for idle, Sonnet, compact, restore,
    /// follow-up); the card shows its progress. No pane read first: the job does its own before every step.
    private func pressCompact(_ draft: CompactDraft) {
        guard let card, card.phase == .editing, card.compactRefusal == nil, let compactFollower else { return }
        guard compactFollower.start(draft) else { return }
        cardCompactPress = CardCompactPress(agentID: card.agentID, typed: card.draft, followUp: draft.followUp)
        followUpPutBack = false
    }

    /// The card's last `/compact` press, until its job settles: lets the card clear the draft once the
    /// job is known to be this press's, and put an unsent follow-up back.
    private struct CardCompactPress {
        let agentID: String
        let typed: String
        let followUp: String?
    }
    private var cardCompactPress: CardCompactPress?

    private func followCompact(rowId: String, route: MessageRoute) {
        guard route.allowsQuickCommands, let statusSource else { return }
        let follower = makeCompactFollower(rowId, statusSource)
        follower.onChange = { [weak self] in self?.cardCompactChanged() }
        compactFollower = follower
        follower.resume()
    }

    /// The card's job moved. Once it is this press's job (a 202, or found by the look-up after a
    /// timeout; never an adopted one) the typed text is in it, so the draft goes — a second press
    /// must not start another. When it ends with the queued message NOT sent, that message goes
    /// back into the (empty) box so the user can send it again; text typed since is never replaced.
    private func cardCompactChanged() {
        objectWillChange.send()
        guard let press = cardCompactPress, card?.agentID == press.agentID,
              case .tracking(let tracking) = compactProgress, !tracking.adopted else { return }
        if card?.draft == press.typed { setDraft("") }
        guard tracking.job.isTerminal else { return }
        cardCompactPress = nil
        if tracking.job.followUpSent == false, let followUp = press.followUp,
           card?.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
            setDraft(followUp)
            followUpPutBack = true
        }
    }

    static let followUpPutBackNote = "\(CompactJob.followUpNotSentNote) — it's back in the box to send again"

    /// The unsent follow-up went back into the box (the card's notes say so).
    private var followUpPutBack = false

    /// The notes under the card's compact line (`CompactProgress.detail`), saying where an unsent
    /// queued message went.
    var compactDetail: String? {
        guard let detail = compactProgress.detail else { return nil }
        return followUpPutBack ? detail.replacingOccurrences(of: CompactJob.followUpNotSentNote, with: Self.followUpPutBackNote) : detail
    }

    // MARK: - Compact with no card (compose, the row's ⋯ Compact, Park)

    static let compactedLabel = "Compacted ✓"
    static let compactStartingLabel = "Starting compact…"

    /// Compact jobs started with no card, by agent id, until they settle (the row shows their progress).
    private var directCompacts: [String: CompactJobFollower] = [:]

    /// A compact started with no card is still running for this agent.
    func isCompacting(_ agentID: String) -> Bool { directCompacts[agentID] != nil }

    /// Starts the dashboard's compact job for `agent` with no card: the row shows the job's progress
    /// line in place of its buttons, then "Compacted ✓" for a clean finish. `onAccepted` hears, once,
    /// that the dashboard has a job for this press (a 202, a job found by the look-up after an
    /// uncertain start, or the job already running on a 409 `job-active`): only then may the caller
    /// clear the box the draft came from. `onSettle` hears the end (done, failed, not started, lost)
    /// once; the caller reports anything but a clean finish. Never re-posted: a timed-out start is
    /// looked up by row. False (nothing started) when the row can't take a compact job, a message or
    /// compact is already on its way to it, or there is no dashboard.
    @discardableResult
    func startCompactDirect(
        to agent: AgentSnapshot, draft: CompactDraft, onAccepted: @escaping () -> Void = {},
        onSettle: @escaping (CompactProgress) -> Void
    ) -> Bool {
        guard RowButtons.takesCompactJob(agent), let statusSource, let rowId = agent.rowId,
              !inFlight.contains(agent.id), directCompacts[agent.id] == nil, draft.refusal == nil
        else { return false }
        let agentID = agent.id
        let epoch = epoch
        let follower = makeCompactFollower(rowId, statusSource)
        var accepted = false
        follower.onChange = { [weak self, weak follower] in
            self?.objectWillChange.send()
            guard !accepted, case .tracking = follower?.progress else { return }
            accepted = true
            onAccepted()
        }
        follower.onSettle = { [weak self] progress in
            self?.finishDirectCompact(agentID: agentID, progress: progress, epoch: epoch, onSettle: onSettle)
        }
        directCompacts[agentID] = follower
        guard follower.start(draft) else {
            directCompacts[agentID] = nil
            return false
        }
        objectWillChange.send()
        return true
    }

    private func finishDirectCompact(agentID: String, progress: CompactProgress, epoch: Int, onSettle: (CompactProgress) -> Void) {
        guard epoch == self.epoch, let follower = directCompacts.removeValue(forKey: agentID) else { return }
        follower.stop()
        if progress.isCleanDone {
            sentLabels[agentID] = (Self.compactedLabel, now().addingTimeInterval(sentLabelSeconds))
            scheduleRefresh(after: sentLabelSeconds)
        }
        objectWillChange.send()
        onSettle(progress)
    }

    // MARK: - Sending

    private struct Request: Sendable {
        let agentID: String
        let label: String
        let route: MessageRoute
        let rowId: String
        let text: String
        let confirmed: Bool
        /// True only for a `sendDirect` request: `finishSend` reports its outcome via `onDirectSendOutcome`.
        let isDirect: Bool
        /// Card sends only: uploaded right before the message, after the pane check.
        var images: [MessageImage] = []
        /// A wrap_up button press (`pressWrapUpAction`): sent with `sendWrapUpAnswer`, never with images.
        var isWrapUpAnswer = false
    }

    /// Reads the pane first: typed text would answer a question picker or a permission box. An inbox
    /// route has no pane to read (the dashboard refuses while the session shows a prompt) and never
    /// carries a slash command (e.g. Park's `/compact`): that fails here, nothing is sent.
    private static func deliver(_ request: Request, via source: any AgentStatusSource) async -> MessageSendOutcome {
        let paneId: String
        switch request.route {
        case .inbox, .wake:
            if MessageDraftValidator.check(request.text, allowsQuickCommands: false) == .slashCommand {
                return .failed(request.route.commandHint)
            }
            return await sendWithImages(request, via: source)
        case .pane(let id):
            paneId = id
        case .toolPane(let id, _):
            if MessageDraftValidator.check(request.text, allowsQuickCommands: false, refusesShellPrefix: true) == .slashCommand {
                return .failed(MessageRoute.toolPaneCommandHint)
            }
            paneId = id
        }
        switch await source.paneScreen(paneId: paneId) {
        case .failure(let reason):
            return .failed("Couldn't check the terminal first (\(reason)). Nothing was sent.")
        case .screen(let lines, _):
            // A picker with an option already ticked is not one the panel can answer (`question` is nil for it), but
            // typed text would still land in it: the guard asks whether any picker is open.
            if PaneQuestionReader.identity(in: lines) != nil || PanePermissionReader.prompt(in: lines) != nil {
                return .failed(MessageCard.waitingOnYouText)
            }
        }
        return await sendWithImages(request, via: source)
    }

    /// Uploads the request's images (none: straight to the plain send), then sends the text with their ids.
    /// A failed upload sends nothing; images already stored just expire on the dashboard.
    private static func sendWithImages(_ request: Request, via source: any AgentStatusSource) async -> MessageSendOutcome {
        if request.isWrapUpAnswer {
            return await source.sendWrapUpAnswer(rowId: request.rowId, text: request.text, confirmed: request.confirmed)
        }
        guard !request.images.isEmpty else {
            return await source.sendMessage(rowId: request.rowId, text: request.text, confirmed: request.confirmed)
        }
        var ids: [String] = []
        for image in request.images {
            switch await source.uploadImage(image) {
            case .success(let id): ids.append(id)
            case .failure(let failure): return .failed("Image not uploaded: \(failure.reason) Nothing was sent.")
            }
        }
        return await source.sendMessage(rowId: request.rowId, text: request.text, confirmed: request.confirmed, attachments: ids)
    }

    private func finishSend(_ outcome: MessageSendOutcome, of request: Request, epoch: Int) {
        guard epoch == self.epoch else { return }
        inFlight.remove(request.agentID)
        var showing = card?.agentID == request.agentID ? card : nil
        switch outcome {
        case .sent(let queued):
            sentLabels[request.agentID] = (queued ? "Message queued" : "Message sent", now().addingTimeInterval(sentLabelSeconds))
            scheduleRefresh(after: sentLabelSeconds)
            if showing != nil { close() }
            showing = nil
        case .needsConfirmation:
            showing?.stopSendingNeedingConfirmation()
            if showing == nil, !request.isDirect {
                onNotice("Message to \(request.label) not sent: the agent is mid-turn. Open Message again to queue it.")
            }
        case .failed(let reason):
            showing?.stopSending(error: reason)
            if showing == nil, !request.isDirect {
                onNotice("Message to \(request.label) not sent: \(reason)")
            }
        case .uncertain(let reason):
            showing?.stopSendingUncertain(reason)
            if showing == nil, !request.isDirect {
                onNotice("Message to \(request.label): \(reason)")
            }
        case .compactRunning:
            // Nothing was typed; the card keeps the draft to send once the compact is over.
            showing?.stopSending(error: MessageSendOutcome.compactRunningWords)
            if showing == nil, !request.isDirect {
                onNotice(MessageSendOutcome.compactRunningWords)
            }
        }
        // Headless sends report every outcome to the caller instead — it owns the retry policy
        // (see `onDirectSendOutcome`'s doc comment) and, unlike a card send, there is never a
        // `showing` card here for it to fall back to notifying through.
        if request.isDirect {
            onDirectSendOutcome(request.agentID, request.label, request.text, outcome)
        }
        if let showing { card = showing }
        objectWillChange.send()
    }

    /// Redraws once the row's "Message sent" has run its time.
    private func scheduleRefresh(after seconds: TimeInterval) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds + 0.1))
            self?.objectWillChange.send()
        }
    }

    // MARK: - Rows

    /// What the row says in place of its buttons while its message is on its way, or while a compact
    /// started with no card runs (the job's progress line: "Waiting for agent…", "Compacting…", …).
    /// Exception (QA #2): a row blocked on the user (a question or permission box) keeps its
    /// Answer / Review buttons while the job runs, except while the job may have the `/model` picker
    /// open (`CompactProgress.mayHavePickerOpen`, when the dashboard refuses answers): the job
    /// waits for the agent to go idle, and answering is what lets it.
    func sendingLabel(for agent: AgentSnapshot) -> String? {
        if let follower = directCompacts[agent.id],
           agent.blockedOnYou == nil || follower.progress.mayHavePickerOpen {
            return follower.progress.line ?? Self.compactStartingLabel
        }
        if let rowId = agent.rowId, let sending = draft.sendingText(rowId: rowId) { return sending }
        return inFlight.contains(agent.id) ? Self.sendingLabel : nil
    }

    /// A draft press came back sent: the row says so for a few seconds and the card closes.
    private func draftWasSent(agentID: String) {
        sentLabels[agentID] = (draft.lastSentText, now().addingTimeInterval(sentLabelSeconds))
        scheduleRefresh(after: sentLabelSeconds)
        if card?.agentID == agentID { close() }
        objectWillChange.send()
    }

    /// What the row says for a few seconds after its message went ("Message sent" / "Message queued")
    /// or its compact finished cleanly ("Compacted ✓").
    func sentLabel(for agent: AgentSnapshot) -> String? {
        guard let note = sentLabels[agent.id], now() < note.until else { return nil }
        return note.text
    }

    // MARK: - Following the dashboard

    /// Every status update: closes the card when its agent has gone or ended. A blocked agent
    /// keeps the card (the dashboard's view flaps); the pane read before each send decides.
    func reconcile(with agents: [AgentSnapshot]) {
        guard var card else { return }
        guard let agent = agents.first(where: { $0.id == card.agentID }), agent.section != .ended, agent.canFocus else {
            close()
            return
        }
        draft.reconcile(with: agent)
        // While a send is out the question stays as the press saw it; the next update catches up.
        guard card.phase == .editing, card.wrapUpQuestion != agent.wrapUpQuestion else { return }
        card.updateQuestion(agent.wrapUpQuestion)
        self.card = card
    }

    // MARK: - Transcript

    private func loadContext() {
        guard let sessionId = card?.sessionId, let agentID = card?.agentID, let source = card?.messageSource else { return }
        let load = loadSessionContext
        let status = statusSource
        contextLoader.load({ await LatestMessageSource.read(source, sessionId: sessionId, readLocal: load, status: status) }) { [weak self] context in
            guard self?.card?.agentID == agentID else { return }
            self?.card?.sessionContext = context
        }
    }
}
