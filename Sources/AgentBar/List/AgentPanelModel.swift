import AppKit
import Foundation
import Combine
import IndieCommandBar

/// Observable state behind the panel: the latest snapshot, the search text,
/// the selection, the user's frecency and parked agents, and the row buttons
/// (Done / Park / Close pane), the pane peek and the answer card (`answer`).
/// All derivation lives in the pure `AgentListBuilder` / `AgentSelection` /
/// `FrecencyStore` / `TriageState` / `RowActionMachine`.
@MainActor
final class AgentPanelModel: ObservableObject {
    @Published private(set) var snapshot: StatusSnapshot?
    @Published private(set) var presentation: AgentListPresentation = .connecting
    /// Moving the selection drops any keyboard-highlighted button, and follows into the hierarchy
    /// model so ⌘]/⌘[/⌘⌫ and a "Report to…"/"Stop reporting" menu press act on the same row.
    @Published private(set) var selectedAgentID: String? {
        didSet {
            if selectedAgentID != oldValue { highlightedButton = nil }
            treeModel.selectedNodeID = selectedAgentID
        }
    }
    /// Who reports to whom (`Tree/`), nested straight into this list — see `AgentListGrouping`.
    /// Republishes through this model (same shape as `answer`/`permission`/`message`) so the panel
    /// view needs only observe `AgentPanelModel`.
    let treeModel: AgentTreeModel
    /// The page strip above the list: All or a saved view, and the saved-view editor
    /// (`AgentPanelModel+Pages`).
    let pages: AgentPagesModel
    var pagesObservation: AnyCancellable?
    /// The row the mouse last hovered into selection. `AgentListView`
    /// skips auto-scroll then: the row is already under the cursor, and scrolling to a nested
    /// worker's chief anchor mid-scroll yanked the list back up ("scroll stuck", 2026-09-29).
    private(set) var hoverSelectedAgentID: String?
    /// The selected row's button the keyboard is on (←/→), if any; ↩ presses it.
    @Published private(set) var highlightedButton: RowButton?
    /// The peek's message box has the keyboard (footer hints only; set by `PanePeekView`).
    @Published var peekInputFocused = false
    /// A change the model asks of the peek's message box (the text is `PanePeekView`'s own state):
    /// `to` replaces the text only while the box still reads exactly `from` and shows `agentID`,
    /// so nothing typed since is ever overwritten. Used to clear a `/compact` draft once the
    /// dashboard has its job, and to put back a message refused because a compact is running.
    @Published private(set) var peekDraftEdit: PeekDraftEdit?
    struct PeekDraftEdit: Equatable {
        let agentID: String
        let from: String
        let to: String
        /// Makes two equal edits in a row still two changes.
        let serial: Int
    }
    private var peekDraftEditSerial = 0
    /// Text typed while the peek shows but its box does not have the keyboard: the search box is hidden
    /// on a detail screen (`AgentPanelChrome`), so the keys go into the peek's message box instead.
    @Published var peekTyped: PeekTyped?
    struct PeekTyped: Equatable {
        let agentID: String
        let text: String
        let serial: Int
    }
    /// Where each row's Done / Close pane press has got to (see `RowActionState`).
    @Published private(set) var rowActionStates: [String: RowActionState] = [:]
    /// The user's yes to the paid fallback account is on its way (`approvePendingFallback`).
    @Published private(set) var isApprovingFallback = false
    /// Bumped on every show so the search field re-grabs keyboard focus.
    @Published private(set) var focusRequest = 0
    /// Hands the keyboard back to the search box (e.g. after a click on a panel button).
    func refocusSearchField() { focusRequest += 1 }
    /// Typing re-filters and always jumps back to the first row.
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            if newWorker?.isComposing == false { newWorker?.selectedFolderName = nil }
            commandHighlightIndex = 0
            rebuild()
            selectedAgentID = presentation.selectableAgentIDs.first
            closePeek()
        }
    }

    /// Which slash-command row is highlighted (`AgentPanelModel+Commands`); back to the first on every keystroke.
    @Published var commandHighlightIndex = 0

    /// New worker mode (`NewWorker/NewWorkerMode`, driven by `AgentPanelModel+NewWorker`), or nil.
    /// Set only from that extension.
    @Published var newWorker: NewWorkerMode?

    /// The pane-screen peek (Space) on the shared preview slot (IndieCommandBar
    /// `CommandBarPreviewSlot`): which agent it belongs to, open/closed, Space/Esc rules.
    @Published private(set) var preview = CommandBarPreviewSlot<String, PanePeek>()

    /// The peek showing, or nil while the list shows.
    var peek: PanePeek? { preview.content }

    /// Where a peek reads the pane screen from; set by the host, and replaced
    /// when the user points AgentBar at another dashboard.
    var statusSource: (any AgentStatusSource)? {
        didSet {
            answer.statusSource = statusSource
            permission.statusSource = statusSource
            message.statusSource = statusSource
            blockerProbe.statusSource = statusSource
        }
    }

    /// Answering a blocked agent's question (replaces the list while open). Its
    /// changes republish through this model, so views need observe only this.
    let answer: AnswerCardModel

    /// Approving or denying a blocked agent's permission box (replaces the list while open).
    /// Same republishing as `answer`.
    let permission: PermissionCardModel

    /// Typing a line to a working / idle agent (replaces the list while open). Same republishing as `answer`.
    let message: MessageCardModel

    /// Copy of an agent's identifying text to the pasteboard, and the "Copied" feedback.
    let copier: IdentityCopier

    /// A card (answer, permission or message) is showing in place of the list.
    var isCardOpen: Bool { answer.isOpen || permission.isOpen || message.isOpen }

    /// A failed switch or row action (stays until the user dismisses or replaces it), else a shortcut problem.
    @Published private(set) var footerNotice: PanelFooterNotice?

    /// Shift+Return routing (see `Routing/`): Jev is picking a candidate, or has picked one and
    /// is waiting for a confirming Return (Settings > Routing > "After routing"). nil the rest
    /// of the time — a failure never lands here, it goes to `footerNotice` like a failed message
    /// send does, and clears back to nil at once.
    enum RoutingState: Equatable {
        case loading
        case confirming(agentID: String, label: String, confidence: Double)
        /// A persona pick, shown on the same confirm row (`→ <persona> · <effect text>`). Tab flips
        /// `PersonaPick.forcedStartNew` (`togglePersonaDeliveryOverride()`); Return delivers via
        /// `deliverPersonaPick(_:)`.
        case confirmingPersona(PersonaPick)
        /// `POST /api/persona/start` is in flight. Return is swallowed the same way `.loading` is.
        case startingPersona(name: String)
    }
    @Published private(set) var routingState: RoutingState?
    /// The exact text Jev was asked about, captured at Shift+Return. A route always acts on this,
    /// never on `query` again — the box is not locked while Jev thinks, so the user may keep
    /// typing; that must never let a confirmed send carry text Jev never saw.
    private var routingText = ""

    /// Where the OpenRouter key lives; set by the host. No key = routing always fails fast,
    /// telling the user where to set it up rather than guessing.
    var routingAPIKeyStore: (any RoutingAPIKeyStoring)?
    /// The dashboard's persona registry; set by the host, replaced on dashboard switch like
    /// `statusSource`. Nil, or any failure fetching from it, means routing falls back to
    /// sessions-only candidates — never a footer notice, since this runs on every route start.
    var personaSource: (any PersonaDirectorySource)?
    /// Model id + confirm-first/send-immediately + system prompt, from Settings > Routing; applied
    /// live by `apply(_:)`.
    private(set) var routingSettings = RoutingSettings.standard
    /// Test seam: the real client hits OpenRouter; tests inject a fake.
    var makeRoutingClient: (_ apiKey: String, _ model: String, _ systemPrompt: String) -> any JevRoutingClient = { apiKey, model, systemPrompt in
        OpenRouterJevClient(apiKey: apiKey, model: model, systemPrompt: systemPrompt)
    }
    /// Bumped on every route so a reply for a route the user already left behind is dropped.
    private var routingEpoch = 0

    /// A headless send (Jev routing, Tab-tag compose, quick commands) that failed with "nothing
    /// reached the agent" and is waiting on a retry, keyed by agent id. `attempt` is the attempt
    /// number just made (1 = the original try); it doubles as a lightweight guard against a stale
    /// scheduled retry firing after a fresh send (or `useDashboard()`) has already superseded it —
    /// see `retryDirectSend`. An `.uncertain` reply is never queued here (see `sendDirectMessage`'s
    /// doc comment): it might already be sitting typed in the agent's input box.
    private struct PendingDirectSend { let text: String; var attempt: Int; var origin: DraftOrigin = .none }
    /// Which box a headless send's text came from, so a reply that leaves it unsent (409
    /// `compact-running`) can put it back there. `.none` = no box (the ⋯ menu's Clear).
    private enum DraftOrigin { case none, searchBox, peek }
    private var pendingDirectSends: [String: PendingDirectSend] = [:]
    /// Attempts (including the first) before a headless send gives up; delay before each retry.
    /// Configurable only so tests don't have to wait out real time.
    private let directSendRetryDelays: [TimeInterval]
    private var maxDirectSendAttempts: Int { directSendRetryDelays.count + 1 }

    /// New routing settings from Settings > Routing; applies to the next route, never an in-flight one.
    /// Named apart from `apply(_ settings: AgentListSettings)`: overloading it made `.standard`
    /// ambiguous at every existing call site (both types have a static `standard`).
    func applyRouting(_ settings: RoutingSettings) {
        routingSettings = settings
    }

    /// Shift+Return with text in the box: asks Jev which shown, message-eligible agent should get
    /// it. No-op with an empty box, a card open, or a route already running (one at a time, like
    /// a message send). The box is not cleared: a failure leaves the text exactly as typed.
    /// `/new` enters New worker mode instead, same as a plain Return.
    func startRouting() {
        guard !isCardOpen, routingState == nil, taggedAgentID == nil, newWorker == nil else { return }
        if enterNewWorkerIfCommand() || beginNewViewIfCommand() { return }   // commands, never a message for Jev
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let apiKey = routingAPIKeyStore?.get(), !apiKey.isEmpty else {
            showAnswerNotice("Set an OpenRouter key in Settings > Routing first.")
            return
        }
        guard let snapshot else {
            showAnswerNotice("No agents to route to yet.")
            return
        }
        let agents = AgentListBuilder.shownAgents(in: snapshot, settings: listSettings, triage: triage)
        routingState = .loading
        routingText = text
        let client = makeRoutingClient(apiKey, routingSettings.modelID, routingSettings.systemPrompt)
        let epoch = routingEpoch
        let afterRouting = routingSettings.afterRouting
        let personaSource = personaSource
        Task { [weak self] in
            // Nil (unreachable dashboard, timeout, bad reply) reads as "no personas" — sessions-only
            // candidates, same as before personas existed; may also be empty (zero message-eligible
            // agents shown and no personas) — `OpenRouterJevClient.route` returns `.none` for that
            // without a network call.
            let personas = await personaSource?.fetchPersonas() ?? []
            let candidates = RouteCandidateBuilder.candidates(from: agents, personas: personas)
            let outcome = await client.route(text: text, candidates: candidates)
            self?.finishRouting(outcome, candidates: candidates, personas: personas, epoch: epoch, afterRouting: afterRouting)
        }
    }

    private func finishRouting(_ outcome: RouteOutcome, candidates: [RouteCandidate], personas: [Persona], epoch: Int, afterRouting: AfterRoutingBehavior) {
        guard epoch == routingEpoch, routingState == .loading else { return }
        switch outcome {
        case .none:
            routingState = nil
            showAnswerNotice("No agent can take a message right now.")
        case .failed(let reason):
            routingState = nil
            showAnswerNotice(reason)
        case .picked(let pickedID, let confidence):
            // Never act on Jev's raw echo: it must name one of the candidates this exact round
            // actually offered, not merely any agent/persona that happens to still exist.
            guard candidates.contains(where: { $0.agentID == pickedID }) else {
                routingState = nil
                showAnswerNotice("Jev picked an agent that is no longer shown.")
                return
            }
            if let personaName = RouteCandidateBuilder.personaName(fromCandidateID: pickedID) {
                resolvePersonaPick(named: personaName, personas: personas, confidence: confidence, afterRouting: afterRouting)
                return
            }
            guard let agent = presentation.agents.first(where: { $0.id == pickedID }) ?? snapshot?.agents.first(where: { $0.id == pickedID })
            else {
                routingState = nil
                showAnswerNotice("Jev picked an agent that is no longer shown.")
                return
            }
            if afterRouting == .sendImmediately {
                send(to: agent)
            } else {
                routingState = .confirming(agentID: pickedID, label: agent.label, confidence: confidence)
            }
        }
    }

    // MARK: - Persona picks

    /// `finishRouting` found a `persona:<name>` pick: resolves where its main session stands, then
    /// either shows the persona confirm row or, under "send immediately", delivers straight away.
    private func resolvePersonaPick(named name: String, personas: [Persona], confidence: Double, afterRouting: AfterRoutingBehavior) {
        guard let persona = personas.first(where: { $0.name == name }) else {
            routingState = nil
            showAnswerNotice("Jev picked a persona that is no longer offered.")
            return
        }
        let pick = PersonaPick(persona: persona, confidence: confidence, mainSession: mainSession(of: persona))
        if afterRouting == .sendImmediately {
            deliverPersonaPick(pick)
        } else {
            routingState = .confirmingPersona(pick)
        }
    }

    /// The persona's main session as shown right now — the same staleness window a plain session
    /// pick already tolerates at confirm time (`confirmRoutingIfPending`), just resolved up front
    /// here: a persona confirm row needs to know this to choose its effect text before the user
    /// ever presses Return. "Live" and "can take a message" are kept apart on purpose: a live main
    /// session that can't take one must not read as absent, or Return starts a duplicate beside it.
    /// `blocker`, not `blockedOnYou`: a parked row is still stuck on its question.
    private func mainSession(of persona: Persona) -> PersonaMainSession {
        guard let mainRowId = persona.mainRowId,
              let agent = presentation.agents.first(where: { $0.rowId == mainRowId }) ?? snapshot?.agents.first(where: { $0.rowId == mainRowId }),
              agent.section.isLive
        else { return .absent }
        if RowButtons.usableButtons(for: agent).contains(.message) { return .ready(agentID: agent.id) }
        return agent.blocker != nil ? .waitingOnYou(agentID: agent.id) : .unreachable(agentID: agent.id)
    }

    /// Tab while `.confirmingPersona` is showing: the smallest version of the spec's Tab-tag menu
    /// that fits a single confirm row — no existing "menu" mechanism was found (`tagSelected()` is a
    /// *different* Tab meaning: tagging a selected row as the send target, which doesn't apply here
    /// since a persona pick has no single row to tag). Flips between the persona's own default
    /// delivery and an explicit "start new session"; the effect text alone shows which one will
    /// happen. False when there was no persona confirm row to toggle.
    @discardableResult
    func togglePersonaDeliveryOverride() -> Bool {
        guard case .confirmingPersona(var pick) = routingState else { return false }
        // A New worker pick (e.g. its unreachable retry row) only ever starts fresh: Tab is swallowed.
        guard !pick.locksStartNew else { return true }
        dismissRefusalNotice(leaving: pick)
        if pick.unreachableHint != nil {
            pick.unreachableHint = nil
            dismissFooterNotice()
        }
        pick.forcedStartNew.toggle()
        routingState = .confirmingPersona(pick)
        return true
    }

    /// A refusal row's notice ("…waiting on you…") describes that row only: once the row changes
    /// (Tab, or a redraw at Return) it would be stale next to the new effect.
    private func dismissRefusalNotice(leaving pick: PersonaPick) {
        if pick.effect.refusesDelivery { dismissFooterNotice() }
    }

    /// Return while `.confirmingPersona`, or "send immediately" landing on a persona: sends to the
    /// live main session through the exact same pipeline a plain session pick uses, or starts/resumes
    /// the persona through the dashboard. The main session is re-read first: if the effect changed
    /// since the row was drawn, the row is redrawn and waits for another Return.
    private func deliverPersonaPick(_ shownPick: PersonaPick) {
        var pick = shownPick
        pick.mainSession = mainSession(of: pick.persona)
        guard pick.effect == shownPick.effect else {
            dismissRefusalNotice(leaving: shownPick)
            routingState = .confirmingPersona(pick)
            return
        }
        switch pick.effect {
        case .sendToMain:
            guard case .ready(let mainAgentID) = pick.mainSession,
                  let agent = presentation.agents.first(where: { $0.id == mainAgentID }) ?? snapshot?.agents.first(where: { $0.id == mainAgentID })
            else {
                routingEpoch += 1
                routingState = nil
                showAnswerNotice("\(pick.persona.name)'s main session is no longer shown.")
                return
            }
            send(to: agent)
        case .mainWaitingOnYou:
            refusePersonaDelivery(pick, "\(pick.persona.name)'s main session is waiting on you. Answer it first, or Tab to start a new session.")
        case .mainUnreachable:
            refusePersonaDelivery(pick, "\(pick.persona.name)'s main session can't take messages here. Tab to start a new session.")
        case .resumeLast:
            startPersonaSession(pick, fresh: false)
        case .startNew:
            startPersonaSession(pick, fresh: true)
        }
    }

    /// Starts nothing: keeps (or, under "send immediately", shows) the confirm row and the typed
    /// text, so Tab can still force a new session.
    private func refusePersonaDelivery(_ pick: PersonaPick, _ reason: String) {
        routingState = .confirmingPersona(pick)
        showAnswerNotice(reason)
    }

    /// `POST /api/persona/start`, reached only through `deliverPersonaPick`. Runs the exact same
    /// `MessageDraftValidator` check every other send does first — a persona start is not exempt
    /// from the empty/slash-command/too-long rules `send(to:)` and `sendToTaggedIfPending()` apply.
    private func startPersonaSession(_ pick: PersonaPick, fresh: Bool) {
        let persona = pick.persona
        routingEpoch += 1
        let verdict = MessageDraftValidator.check(routingText)
        guard case .ready(let text) = verdict else {
            routingState = nil
            return showAnswerNotice(MessageDraftValidator.headlessRefusal(for: verdict) ?? "Nothing to send.")
        }
        guard let personaSource else {
            routingState = nil
            showAnswerNotice("No status dashboard to start \(persona.name) on.")
            return
        }
        routingState = .startingPersona(name: persona.name)
        let epoch = routingEpoch
        let typedText = routingText
        Task { [weak self] in
            let outcome = await personaSource.startPersona(persona.name, text: text, fresh: fresh, machine: pick.startMachineID)
            self?.finishPersonaStart(outcome, pick: pick, typedText: typedText, epoch: epoch)
        }
    }

    /// New worker mode's Return (`AgentPanelModel+NewWorker`): the exact start path a Jev persona
    /// pick takes — same "Starting…" row, notices and unreachable retry — always fresh.
    func startFreshPersonaSession(_ pick: PersonaPick, typedText: String) {
        routingText = typedText
        startPersonaSession(pick, fresh: true)
    }

    /// The `POST /api/persona/start` reply: never auto-retried, whatever it says (spec) — a failure
    /// just shows the reason, the same as every other send failure. The outcome is always shown,
    /// even after Esc or a panel reopen (like a plain session send: the start happened either way).
    /// Only a reply to the route still on screen clears the row. A success clears the box too —
    /// after Esc only while it still holds the text that was sent (`typedText`), so a delivered
    /// message isn't left there inviting a re-send, and anything typed since is left alone.
    /// An `.unreachable` reply on the route still on screen puts the confirm row back with its chip
    /// on the dashboard's `retryOn` and the reason + "Return to start on <label>" in the footer —
    /// one more Return starts there; nothing is retried by itself.
    private func finishPersonaStart(_ outcome: PersonaStartOutcome, pick: PersonaPick, typedText: String, epoch: Int) {
        let personaName = pick.persona.name
        let isCurrentRoute = epoch == routingEpoch && routingState == .startingPersona(name: personaName)
        if isCurrentRoute { routingState = nil }
        let clearsSentText = isCurrentRoute || query.trimmingCharacters(in: .whitespacesAndNewlines) == typedText
        switch outcome {
        case .started:
            if clearsSentText { query = "" }
            showFailureNotice(.created("Started \(personaName)"))
        case .resumed:
            if clearsSentText { query = "" }
            showFailureNotice(.created("Resumed \(personaName)"))
        case .failed(let reason):
            showAnswerNotice(reason)
        case .unreachable(let reason, let retryOn):
            guard isCurrentRoute, let retryOn else { return showAnswerNotice(reason) }
            var retry = pick
            retry.offerRetry(on: retryOn, reason: reason)
            routingState = .confirmingPersona(retry)
            showAnswerNotice(retry.unreachableHint ?? reason)
        }
    }

    /// Up/Down while a persona confirm row (or New worker step 2) shows machine chips: moves the selected machine
    /// (`PersonaPick.moveMachine`). False otherwise, so the arrow keeps its usual job.
    @discardableResult
    func movePersonaMachine(by step: Int) -> Bool {
        if moveNewWorkerMachine(by: step) { return true }
        guard case .confirmingPersona(var pick) = routingState else { return false }
        let hadRetryHint = pick.unreachableHint != nil
        guard pick.moveMachine(by: step) else { return false }
        if hadRetryHint { dismissFooterNotice() }
        routingState = .confirmingPersona(pick)
        return true
    }

    /// Return while a route is `.confirming`: sends. Returns false so `activateSelected` falls
    /// through to its normal handling otherwise.
    private func confirmRoutingIfPending() -> Bool {
        switch routingState {
        case .confirming(let agentID, _, _):
            guard let agent = presentation.agents.first(where: { $0.id == agentID }) ?? snapshot?.agents.first(where: { $0.id == agentID })
            else { return false }
            send(to: agent)
            return true
        case .confirmingPersona(let pick):
            deliverPersonaPick(pick)
            return true
        case .loading, .startingPersona, nil:
            return false
        }
    }

    /// Return while a route is `.loading` ("Asking Jev…"): swallowed. Nothing has been picked yet,
    /// so a plain Return here must not fall through to the normal activate/switch path (it would
    /// otherwise press whatever row happens to be highlighted — a surprising, unrelated action
    /// firing mid-route). Named explicitly, mirroring `confirmRoutingIfPending()`, so every
    /// in-flight `RoutingState` case is handled the same deliberate way in `activateSelected`.
    private func isRoutingInFlight() -> Bool {
        switch routingState {
        case .loading, .startingPersona: true
        case .confirming, .confirmingPersona, nil: false
        }
    }

    /// Hands `routingText` to the Message pipeline (its own pane guard, one-flight-per-agent
    /// tracking, row labels and sticky note all apply unchanged), clears the route, and clears
    /// the search box — even if the user kept typing into it while Jev thought (see `routingText`).
    /// Runs through the same `MessageDraftValidator` the Message card's `pressSend()` uses first,
    /// so pasted/typed newlines are flattened to spaces (never refused by the dashboard) and a
    /// slash command or over-length draft is refused here, the same as it would be on that card,
    /// rather than silently sent or dropped. A refusal keeps the typed text in the box, like any
    /// other routing failure.
    private func send(to agent: AgentSnapshot) {
        routingEpoch += 1
        routingState = nil
        // A compact keeps the box until the dashboard has the job (a refusal leaves it exactly as typed).
        let typed = query
        if startCompactIfDraft(routingText, to: agent, onAccepted: { [weak self] in self?.clearSearchBox(ifStill: typed) }) != nil {
            return
        }
        let verdict = MessageDraftValidator.check(routingText)
        guard case .ready(let text) = verdict else {
            return showAnswerNotice(MessageDraftValidator.headlessRefusal(for: verdict) ?? "Nothing to send.")
        }
        guard sendDirectMessage(to: agent, text: text, origin: .searchBox) else { return }
        query = ""
    }

    /// `message.sendDirect`, plus the retry shared by every direct-send path — Jev routing,
    /// Tab-tag compose, and the row menu's Clear (`RowActionPlan.sendQuickCommand`; a `/compact` is
    /// the dashboard's compact job instead, `startCompactJob`). Two
    /// failure shapes get a few quick automatic retries before the footer notice shows: the row
    /// not being message-eligible right this instant (it just became blocked, or a previous send
    /// to it is still finishing — nothing was sent either way) and a `.failed` dashboard reply
    /// (refused before typing anything). An `.uncertain` reply (may already be typed into the
    /// agent's input box) is handled by `handleDirectSendOutcome` and never reaches here again —
    /// retrying that one could paste the message twice.
    @discardableResult
    private func sendDirectMessage(to agent: AgentSnapshot, text: String, attempt: Int = 1, origin: DraftOrigin = .none) -> Bool {
        if attempt == 1, pendingDirectSends[agent.id] != nil {
            showAnswerNotice("Still retrying an earlier message to \(agent.label) — wait a moment before sending another.")
            return false
        }
        if attempt == 1, message.isCompacting(agent.id) {
            showAnswerNotice(Self.compactRunningNotice(agent.label))
            return false
        }
        // A retry keeps the box the first attempt's text came from.
        let keptOrigin = attempt == 1 ? origin : (pendingDirectSends[agent.id]?.origin ?? origin)
        pendingDirectSends[agent.id] = PendingDirectSend(text: text, attempt: attempt, origin: keptOrigin)
        guard message.sendDirect(to: agent, text: text) else {
            retryDirectSendOrGiveUp(agentID: agent.id, label: agent.label, text: text, attempt: attempt, reason: "it can no longer take a message")
            return false
        }
        return true
    }

    // MARK: - Compact with no card (gotcha 9)

    static func compactRunningNotice(_ label: String) -> String {
        "\(label) is compacting — wait for it to finish before sending another."
    }

    /// A `/compact` draft typed in Tab-tag / Jev / Peek compose for an agent the compact job serves
    /// (`RowButtons.takesCompactJob`): starts the job (instructions + queued follow-up, `CompactDraft`)
    /// instead of typing the text. Nil when it is not one (or the agent is an inbox / tool / blocked
    /// row): the caller does its plain send, unchanged. True = started. The caller must NOT clear its
    /// box then: `onAccepted` says when it may (the dashboard has the job: 202, found after an
    /// uncertain start, or adopted on 409 `job-active`); on any failure the box stays as typed.
    private func startCompactIfDraft(_ text: String, to agent: AgentSnapshot, onAccepted: @escaping () -> Void) -> Bool? {
        guard RowButtons.takesCompactJob(agent), let draft = CompactDraft.parse(text) else { return nil }
        return startCompactJob(on: agent, draft: draft, onAccepted: onAccepted)
    }

    /// The search box empties only if it still holds exactly what was sent (text typed since stays).
    private func clearSearchBox(ifStill typed: String) {
        guard query == typed else { return }
        query = ""
    }

    private func editPeekDraft(agentID: String, from: String, to: String) {
        peekDraftEditSerial += 1
        peekDraftEdit = PeekDraftEdit(agentID: agentID, from: from, to: to, serial: peekDraftEditSerial)
    }

    /// Every compact in Agent Bar with no card open goes through here: compose, the row's ⋯ Compact
    /// and Park. The row shows the job's progress, then "Compacted ✓"; anything else at the end
    /// (failed, not started, lost track, queued message NOT sent, model NOT restored) is a footer
    /// notice. False = nothing started (said in the footer).
    @discardableResult
    func startCompactJob(on agent: AgentSnapshot, draft: CompactDraft, onAccepted: @escaping () -> Void = {}) -> Bool {
        if let refusal = draft.refusal {
            showAnswerNotice(refusal)
            return false
        }
        if message.isCompacting(agent.id) {
            showAnswerNotice(Self.compactRunningNotice(agent.label))
            return false
        }
        if pendingDirectSends[agent.id] != nil {
            showAnswerNotice("Still retrying an earlier message to \(agent.label) — wait a moment before compacting.")
            return false
        }
        let label = agent.label
        let started = message.startCompactDirect(to: agent, draft: draft, onAccepted: onAccepted) { [weak self] progress in
            if let notice = progress.headlessNotice(label: label, followUp: draft.followUp) {
                self?.showAnswerNotice(notice)
            }
        }
        if !started {
            showAnswerNotice(statusSource == nil
                ? "Couldn't compact \(label): \(MessageCardModel.noSourceMessage)"
                : "Couldn't compact \(label): it can't take a compact right now.")
        }
        return started
    }

    /// Every outcome of a headless send (`message.onDirectSendOutcome`) — `sendDirect` itself only
    /// reports whether an attempt *started*.
    private func handleDirectSendOutcome(agentID: String, label: String, text: String, outcome: MessageSendOutcome) {
        switch outcome {
        case .sent:
            pendingDirectSends.removeValue(forKey: agentID)
        case .failed(let reason):
            // A missing entry means this reply is for a send `useDashboard()` (or a give-up) already
            // superseded — drop it rather than default to attempt 1 and start a fresh retry cycle for
            // a request nothing is tracking any more.
            guard let attempt = pendingDirectSends[agentID]?.attempt else { return }
            retryDirectSendOrGiveUp(agentID: agentID, label: label, text: text, attempt: attempt, reason: reason)
        case .needsConfirmation:
            // `sendDirect` always sends `confirmed: true` (see its doc comment), so this should not
            // occur in practice; handled defensively, same wording the card uses, no retry.
            pendingDirectSends.removeValue(forKey: agentID)
            showAnswerNotice("Message to \(label) not sent: the agent is mid-turn. Open Message again to queue it.")
        case .uncertain(let reason):
            pendingDirectSends.removeValue(forKey: agentID)
            showAnswerNotice("Message to \(label): \(reason)")
        case .compactRunning:
            // Final, never retried: the job runs for minutes. Nothing was typed, so the text goes
            // back into the box it came from (only into an empty one: newer typing is kept).
            let origin = pendingDirectSends.removeValue(forKey: agentID)?.origin ?? .none
            showAnswerNotice(MessageSendOutcome.compactRunningWords)
            switch origin {
            case .searchBox: if query.isEmpty { query = text }
            case .peek: editPeekDraft(agentID: agentID, from: "", to: text)
            case .none: break
            }
        }
    }

    /// `attempt` is the attempt just made. One more try after a short delay, or the give-up notice
    /// once `maxDirectSendAttempts` is used up.
    private func retryDirectSendOrGiveUp(agentID: String, label: String, text: String, attempt: Int, reason: String) {
        guard attempt < maxDirectSendAttempts else {
            pendingDirectSends.removeValue(forKey: agentID)
            showAnswerNotice("Couldn't send to \(label) after \(maxDirectSendAttempts) tries: \(reason)")
            return
        }
        let delay = directSendRetryDelays[attempt - 1]
        let nextAttempt = attempt + 1
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            self?.retryDirectSend(agentID: agentID, text: text, attempt: nextAttempt)
        }
    }

    /// Fired after a retry's delay. Dropped if a fresh send (or `useDashboard()`) has since
    /// superseded this one (`pendingDirectSends[agentID]` no longer names the attempt that just
    /// failed) or the agent is no longer shown.
    private func retryDirectSend(agentID: String, text: String, attempt: Int) {
        guard pendingDirectSends[agentID]?.attempt == attempt - 1 else { return }
        guard let agent = presentation.agents.first(where: { $0.id == agentID }) ?? snapshot?.agents.first(where: { $0.id == agentID }) else {
            pendingDirectSends.removeValue(forKey: agentID)
            showAnswerNotice("Couldn't send: that agent is no longer shown.")
            return
        }
        sendDirectMessage(to: agent, text: text, attempt: attempt)
    }

    /// Esc while routing: cancels back to the plain search box (the typed text stays). True whenever
    /// there was a route to cancel (there is no `isCardOpen`-style flag for routing the way
    /// `message.isOpen` gives the message card that same interception "for free").
    private func cancelRoutingIfActive() -> Bool {
        guard routingState != nil else { return false }
        routingEpoch += 1
        routingState = nil
        return true
    }

    // MARK: - Tag (Tab picks an explicit send target, an alternative to asking Jev)

    /// Tab on a selected, message-eligible row: locks it as the send target. The search box keeps
    /// working as a normal text field — typing fills it, Return sends to this agent instead of the
    /// usual press/switch handling. One at a time, like `routingState`; nil the rest of the time.
    @Published private(set) var taggedAgentID: String?

    /// Refreshed alongside every live sighting of the tagged agent (`tagSelected()`, `reconcileTag()`)
    /// so `taggedAgentLabel` has something to fall back on when a live lookup momentarily can't find
    /// the agent — a feed outage deliberately empties `presentation.agents`/`snapshot.agents` and
    /// `reconcileTag()` is deliberately skipped while it lasts (the tag itself must survive the blip,
    /// see `receive()`), so without this the label alone would flicker to nil independently of
    /// `taggedAgentID`, even though every OTHER piece of tagged/composing state stays keyed on
    /// `taggedAgentID` (window sizing, list-hiding) — the exact mismatch a live-vs-cached label would
    /// otherwise cause: chip disappears, icon/height revert to untagged, but the list stays hidden
    /// and the window still budgets room for a chip that isn't drawn.
    private var taggedAgentLastKnownLabel: String?

    /// The tagged agent's label, for the chip/placeholder in the search box; nil only once the tag
    /// itself is nil (the live lookup failing on its own, e.g. mid-outage, falls back to the last
    /// known label instead — see `taggedAgentLastKnownLabel`).
    var taggedAgentLabel: String? {
        guard taggedAgentID != nil else { return nil }
        return liveTaggedAgentLabel ?? taggedAgentLastKnownLabel
    }

    private var liveTaggedAgentLabel: String? {
        taggedAgentID.flatMap { id in
            (presentation.agents.first { $0.id == id } ?? snapshot?.agents.first { $0.id == id })?.label
        }
    }

    /// Tab: tags the selected row if it can take a message (same eligibility `RowButtons` already
    /// gates the Message button with). Re-tagging — arrow to another row, Tab again — just swaps the
    /// target; typed text is untouched. Cancels an in-flight Jev route: the two are mutually
    /// exclusive, and an explicit tag makes asking Jev redundant. No-op while a card is open, while
    /// a persona start is in flight (its row stays; the start can't be taken back), or when nothing
    /// selectable is message-eligible.
    func tagSelected() {
        if case .startingPersona = routingState { return }
        guard !isCardOpen, newWorker == nil, let agent = selectedAgent, RowButtons.usableButtons(for: agent).contains(.message) else { return }
        let wasRouting = cancelRoutingIfActive()
        // Same as every card-opening path below: composing hides the list/peek area entirely
        // (AgentPanelView, AgentPanelMetrics.isComposing), so a Peek left open behind the tag
        // would render against a window sized as if nothing were shown.
        closePeek()
        // Only on the FIRST tag, and only if the box wasn't already a message-in-progress (Jev
        // routing, just cancelled above, treats the box as the message to route — tagging instead
        // is picking the target explicitly, not starting over). Otherwise whatever's in the box is
        // just the search term used to find this row, not the start of a message, so it must not
        // become one. Re-tagging (already composing, Tab to a different row) is a third case —
        // that box already holds a drafted message, which must survive the target swap too (see
        // `retaggingSwapsTheTargetWithoutTouchingTypedText`).
        if taggedAgentID == nil, !wasRouting { query = "" }
        taggedAgentID = agent.id
        taggedAgentLastKnownLabel = agent.label
        // Tagging USED TO swap `SearchFieldView`'s body between two different `if`/`else` branches
        // (the chip's own row existed only in the tagged one) — a structural identity change that
        // tore the old field down and inserted a brand-new one, so the actual first-responder
        // handoff sometimes didn't survive even though `@FocusState` looked fine (AGENTS.md gotcha
        // 18). Fixed at the view level instead: `field` now has exactly one call site in
        // `SearchFieldView.body`, in a row that's unconditionally present either way, so it's never
        // torn down. This bump is kept only as cheap defense-in-depth (harmless either way) —
        // it is no longer load-bearing for that bug.
        DispatchQueue.main.async { [weak self] in self?.focusRequest += 1 }
    }

    /// Tab-tag compose: the search box is a message, so Shift/Option+Return types a line break
    /// (`AgentPanelKeys.returnAction(isComposing:)`). The send keeps the lines for `CompactDraft`
    /// (line 1 `/compact …`, lines 2+ the queued message) and flattens a plain message to one line.
    var composesMultilineMessage: Bool { taggedAgentID != nil && !isCardOpen }

    /// The chip's ✕ (`TagChipView` in `SearchFieldView`): same effect as Esc while tagged.
    func removeTag() {
        _ = cancelTagIfActive()
    }

    /// Esc while tagged: clears the tag, typed text stays. False when there was nothing to clear, so
    /// Esc goes on to its other jobs (mirrors `cancelRoutingIfActive()`).
    private func cancelTagIfActive() -> Bool {
        guard taggedAgentID != nil else { return false }
        taggedAgentID = nil
        taggedAgentLastKnownLabel = nil
        return true
    }

    /// Return while tagged: sends the box's text straight to the tagged agent through the same
    /// guarded pipeline a Jev-routed send uses (`MessageCardModel.sendDirect` — pre-send pane
    /// re-read, busy-agent confirmation, the lot), then clears the box and the tag. True whenever a
    /// tag was pending (whether or not the send itself went through), so `activateSelected` never
    /// falls through to its normal press/switch handling while tagged.
    @discardableResult
    private func sendToTaggedIfPending() -> Bool {
        guard let agentID = taggedAgentID,
              let agent = presentation.agents.first(where: { $0.id == agentID }) ?? snapshot?.agents.first(where: { $0.id == agentID })
        else { return false }
        // A compact keeps the box and the tag until the dashboard has the job; a refusal leaves both.
        let typed = query
        let onAccepted: () -> Void = { [weak self] in
            guard let self, self.query == typed else { return }
            self.query = ""
            if self.taggedAgentID == agentID { self.taggedAgentID = nil }
        }
        if startCompactIfDraft(query, to: agent, onAccepted: onAccepted) != nil { return true }
        let verdict = MessageDraftValidator.check(query)
        guard case .ready(let text) = verdict else {
            showAnswerNotice(MessageDraftValidator.headlessRefusal(for: verdict) ?? "Nothing to send.")
            return true
        }
        guard sendDirectMessage(to: agent, text: text, origin: .searchBox) else { return true }
        query = ""
        taggedAgentID = nil
        return true
    }

    /// Every status update: the tagged agent may have stopped being message-eligible while the user
    /// was still typing (finished, disconnected). Clears the tag and says so once, rather than let a
    /// later Return silently fail against a stale target.
    private func reconcileTag() {
        guard let agentID = taggedAgentID else { return }
        let agent = presentation.agents.first(where: { $0.id == agentID }) ?? snapshot?.agents.first(where: { $0.id == agentID })
        guard let agent, RowButtons.usableButtons(for: agent).contains(.message) else {
            taggedAgentID = nil
            taggedAgentLastKnownLabel = nil
            showAnswerNotice("\(agent?.label ?? "That agent") can no longer take a message — tag cleared.")
            return
        }
        // Only ever reached on a healthy reading (`receive()` skips this call during an outage), so
        // this is always a genuine live sighting — safe to trust for a rename, never a stale/outage read.
        taggedAgentLastKnownLabel = agent.label
    }

    // MARK: - Routed notes (what a routed send left on the receiving row)

    /// Newest first. Only the user clears one (`clearRoutedNote`); nothing here expires on its own.
    @Published private(set) var routedNotesByAgentID: [String: [RoutedNote]] = [:]

    /// The notes still on `agentID`'s row, newest first.
    func routedNotes(for agentID: String) -> [RoutedNote] {
        routedNotesByAgentID[agentID] ?? []
    }

    private func recordRoutedNote(agentID: String, text: String) {
        var notes = routedNotesByAgentID[agentID] ?? []
        notes.insert(RoutedNote(id: UUID(), text: text, sentAt: now()), at: 0)
        routedNotesByAgentID[agentID] = notes
        routedNoteStore.save(routedNotesByAgentID)
    }

    /// ✕ on a note: the only way one goes away.
    func clearRoutedNote(_ noteID: UUID, for agentID: String) {
        guard var notes = routedNotesByAgentID[agentID] else { return }
        notes.removeAll { $0.id == noteID }
        if notes.isEmpty { routedNotesByAgentID.removeValue(forKey: agentID) } else { routedNotesByAgentID[agentID] = notes }
        routedNoteStore.save(routedNotesByAgentID)
    }

    /// An agent gone from the feed entirely (not merely `.ended`, which can still show briefly)
    /// takes its notes with it — there is no row left to show them on. A dead feed reports no
    /// agents at all, so it must never read as "everyone left" and wipe every note.
    private func pruneRoutedNotes(keeping agents: [AgentSnapshot]) {
        let liveIDs = Set(agents.map(\.id))
        let staleIDs = routedNotesByAgentID.keys.filter { !liveIDs.contains($0) }
        guard !staleIDs.isEmpty else { return }
        for id in staleIDs { routedNotesByAgentID.removeValue(forKey: id) }
        routedNoteStore.save(routedNotesByAgentID)
    }

    /// What the user chose to show (Settings > List); changes apply at once.
    @Published private(set) var listSettings: AgentListSettings

    /// The size the user dragged the panel's edges to on this display (`AgentPanelResize`); set by
    /// `AgentPanelController`. Read through `panelWidth` / `panelListHeight`.
    @Published var panelSize = AgentPanelSize()

    /// Where the status feed is expected, for the "feed down" message.
    @Published private(set) var dashboardAddress: String

    /// Called when the user activates a row (Enter, click, or release after
    /// cycling). The host closes the panel and switches to the agent; frecency
    /// is recorded later, by `recordSwitch`, once the switch worked.
    var onActivate: (AgentSnapshot) -> Void = { _ in }
    /// The panel's Focus button / ⌘F: the coordinator opens Focus mode (`FocusMode/`).
    var onOpenFocus: () -> Void = {}

    /// Called when an agent enters Needs you (see `NeedsYouArrivalDetector`);
    /// the host shows the corner tab.
    var onNeedsYouArrival: (CornerTabContent) -> Void = { _ in }

    /// Called on every reading of Needs you, after `onNeedsYouArrival`, with the newcomers (empty
    /// most times) and everyone in it now (nil when the feed is down). Blockers are as the panel
    /// shows them, so a question learned late arrives here as a later reading. The host plays the
    /// alert sounds and keeps the corner tab sticky from it.
    var onNeedsYouReading: (_ arrivals: [AgentSnapshot], _ needsYou: [AgentSnapshot]?) -> Void = { _, _ in }

    private let store: FrecencyStore
    private let triageStore: TriageStore
    private let routedNoteStore: RoutedNoteStore
    private let now: () -> Date
    private let completedHoldSeconds: TimeInterval
    private var frecency: [String: FrecencyEntry]
    private var triage: TriageState
    private var isMigratingParks = false
    /// Pin / Unpin presses the dashboard has not shown back yet (`PinOverlay`): the list shows them at once.
    private var pinOverlay = PinOverlay()
    private var lastParkMigrationAttempt: Date?
    /// Collapsed sections the user opened (`toggleSection`); for this run only.
    private(set) var expandedSections: Set<AgentSection> = []
    /// Shared persistent error slot: newer replaces, Esc/✕ closes it first.
    private var failureNotice = CommandBarErrorNoticeSlot<PanelFooterNotice>()
    private var hotkeyIssue: String?
    private let peekLoader = LatestResultLoader<PaneScreenResult>()
    /// Peek on a status-only row (no pane): reads the session transcript's latest message.
    private let peekMessageLoader = LatestResultLoader<SessionContext>()
    private let peekFormLoader = LatestResultLoader<PendingQuestionForm?>()
    private let loadPeekMessage: AnswerCardModel.SessionContextLoad
    private let loadPeekForm: AnswerCardModel.PendingFormLoad
    private var arrivalDetector = NeedsYouArrivalDetector()
    private var blockerMemory = BlockerMemory()
    private let blockerProbe: BlockerProbe
    /// Puts a squeezed `※ recap` line back to its full text (read from the transcript).
    private let recapExpander: RecapExpander
    /// The latest reading as the dashboard sent it, to derive the shown rows again when the probe learns something.
    private var lastReceived: StatusSnapshot?
    private var answerObservation: AnyCancellable?
    private var permissionObservation: AnyCancellable?
    private var messageObservation: AnyCancellable?
    private var copierObservation: AnyCancellable?
    private var treeObservation: AnyCancellable?
    private var treeErrorObservation: AnyCancellable?
    private var treeInfoObservation: AnyCancellable?

    init(
        store: FrecencyStore = FrecencyStore(),
        triageStore: TriageStore = TriageStore(),
        routedNoteStore: RoutedNoteStore = RoutedNoteStore(),
        listSettings: AgentListSettings = .standard,
        dashboardAddress: String = DashboardEndpoint(baseURL: DashboardEndpoint.defaultBaseURL).displayAddress,
        completedHoldSeconds: TimeInterval = 8,
        answer: AnswerCardModel = AnswerCardModel(),
        permission: PermissionCardModel = PermissionCardModel(),
        message: MessageCardModel = MessageCardModel(),
        copier: IdentityCopier = IdentityCopier(),
        blockerProbe: BlockerProbe = BlockerProbe(),
        recapExpander: RecapExpander = RecapExpander(),
        directSendRetryDelays: [TimeInterval] = [5, 10],
        treeModel: AgentTreeModel = AgentTreeModel(),
        pages: AgentPagesModel = AgentPagesModel(),
        loadPeekMessage: @escaping AnswerCardModel.SessionContextLoad = AnswerCardModel.readTranscript,
        loadPeekForm: @escaping AnswerCardModel.PendingFormLoad = AnswerCardModel.readPendingForm,
        now: @escaping () -> Date = { Date() }
    ) {
        self.loadPeekMessage = loadPeekMessage
        self.loadPeekForm = loadPeekForm
        self.answer = answer
        self.permission = permission
        self.message = message
        self.copier = copier
        self.blockerProbe = blockerProbe
        self.recapExpander = recapExpander
        self.directSendRetryDelays = directSendRetryDelays
        self.treeModel = treeModel
        self.pages = pages
        self.store = store
        self.triageStore = triageStore
        self.routedNoteStore = routedNoteStore
        self.triage = triageStore.load()
        self.completedHoldSeconds = completedHoldSeconds
        self.listSettings = listSettings
        self.dashboardAddress = dashboardAddress
        self.now = now
        self.frecency = store.load(now: now())
        self.routedNotesByAgentID = routedNoteStore.load()
        wireAnswerCard()
        wirePermissionCard()
        wireMessageCard()
        wireBlockerProbe()
        recapExpander.onChange = { [weak self] in if let received = self?.lastReceived { self?.receive(received) } }
        wireTreeModel()
        wirePages()
        copierObservation = copier.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    private func wireAnswerCard() {
        answerObservation = answer.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        answer.onNotice = { [weak self] sentence in self?.showAnswerNotice(sentence) }
        answer.onAnswered = { [weak self] agentID in self?.advanceSelection(pastAnswered: agentID) }
        answer.onReleaseKeyboard = { [weak self] in self?.focusRequest += 1 }
        answer.consumeEscape = { [weak self] in self?.dismissFooterNotice() ?? false }
    }

    private func wirePermissionCard() {
        permissionObservation = permission.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        permission.onNotice = { [weak self] sentence in self?.showAnswerNotice(sentence) }
        permission.onWarning = { [weak self] sentence in self?.showFailureNotice(.warning(sentence)) }
        permission.onDecided = { [weak self] agentID in self?.advanceSelection(pastAnswered: agentID) }
        permission.onEndpointMissing = { [weak self] in self?.reapplyBlockerRules() }
        permission.onOpenTerminal = { [weak self] agentID in self?.activate(agentID: agentID) }
        permission.onReleaseKeyboard = { [weak self] in self?.focusRequest += 1 }
    }

    private func wireMessageCard() {
        messageObservation = message.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        message.onNotice = { [weak self] sentence in self?.showAnswerNotice(sentence) }
        message.onReleaseKeyboard = { [weak self] in self?.focusRequest += 1 }
        message.consumeEscape = { [weak self] in self?.dismissFooterNotice() ?? false }
        message.onSentDirect = { [weak self] agentID, text in self?.recordRoutedNote(agentID: agentID, text: text) }
        message.onDirectSendOutcome = { [weak self] agentID, label, text, outcome in
            self?.handleDirectSendOutcome(agentID: agentID, label: label, text: text, outcome: outcome)
        }
    }

    private func wireBlockerProbe() {
        blockerProbe.currentAgent = { [weak self] id in self?.snapshot?.agents.first { $0.id == id } }
        blockerProbe.onLearned = { [weak self] id, blocker in self?.learnBlocker(blocker, for: id) }
    }

    /// Republishes the hierarchy model (same shape as `answer`/`permission`/`message`), and turns
    /// its attach/detach outcomes into the same footer notice every other row action uses — a
    /// refused/failed attach reads exactly like a failed Done/Close pane, an attach's warning like
    /// a plan-answer warning. The dialogs for a cross-project confirm and an ambiguous-chief picker
    /// (`pendingConfirm`/`pendingChiefPicker`) are drawn by `AgentPanelView` straight off `treeModel`.
    private func wireTreeModel() {
        treeObservation = treeModel.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        treeErrorObservation = treeModel.$errorMessage.compactMap { $0 }.sink { [weak self] message in
            self?.showFailureNotice(.actionFailed(message))
            self?.treeModel.dismissError()
        }
        treeInfoObservation = treeModel.$infoMessage.compactMap { $0 }.sink { [weak self] message in
            self?.showFailureNotice(.warning(message))
            self?.treeModel.dismissInfo()
        }
    }

    /// The probe read a question or box off the pane before the dashboard reported it: show its button now.
    private func learnBlocker(_ blocker: AgentBlocker, for agentID: String) {
        blockerMemory.learn(blocker, for: agentID, now: now())
        if let lastReceived { receive(lastReceived) }
    }

    /// The blockers as the panel shows them: steadied against the dashboard's flapping, and
    /// with Review turned back into Open terminal while the dashboard cannot take approvals.
    private func shownBlockers(_ agents: [AgentSnapshot]) -> [AgentSnapshot] {
        permission.withoutReviewIfEndpointMissing(blockerMemory.steadied(agents, now: now()))
    }

    /// A row's rules changed under it (the dashboard turned out to lack /api/permission).
    private func reapplyBlockerRules() {
        guard let current = snapshot else { return }
        snapshot = current.replacingAgents(permission.withoutReviewIfEndpointMissing(current.agents))
        rebuild()
        selectedAgentID = AgentSelection.reconciled(selectedAgentID, in: presentation.selectableAgentIDs)
        settleRowActions()
    }

    func receive(_ received: StatusSnapshot) {
        lastReceived = received
        let snapshot = received.replacingAgents(recapExpander.expanded(shownBlockers(received.agents)))
        self.snapshot = snapshot
        treeModel.receive(received)
        // A dead feed shows no agents; that must not read as "they all went away".
        if !snapshot.health.isDown, triage.observe(snapshot.agents) { triageStore.save(triage) }
        migrateLocalParksIfDue(snapshot)
        pinOverlay.observe(server: snapshot.pins, now: now())
        rebuild()
        trackNeedsYou()
        selectedAgentID = AgentSelection.reconciled(selectedAgentID, in: presentation.selectableAgentIDs)
        settleRowActions()
        closePeekUnlessStillSelected()
        reconcileAnswerCard()
        if let pendingSessionLinkID { revealSession(id: pendingSessionLinkID) }
        // Same care `pruneRoutedNotes`/`blockerProbe.observe` already take below: a dead feed's
        // `agents` is contractually empty (`StatusSnapshot.health.isDown`), so reconciling the tag
        // against it unconditionally would misread "feed blipped" as "the agent left" and clear a
        // perfectly good tag mid-compose. Skip it during an outage; the next healthy reading catches
        // a genuine departure just as well.
        if !snapshot.health.isDown {
            reconcileTag()
            blockerProbe.observe(snapshot.agents)
            pruneRoutedNotes(keeping: snapshot.agents)
        }
    }

    /// New list settings: re-derive the list, keeping the selection while it survives.
    func apply(_ settings: AgentListSettings) {
        guard settings != listSettings else { return }
        listSettings = settings
        rebuild()
        // A setting can reveal agents that were always waiting: not arrivals.
        trackNeedsYou(reportingArrivals: false)
        selectedAgentID = AgentSelection.reconciled(selectedAgentID, in: presentation.selectableAgentIDs)
        closePeekUnlessStillSelected()
        reconcileAnswerCard()
    }

    /// The status feed now comes from another dashboard: forget the old feed's
    /// agents and wait for the new one's first update.
    func useDashboard(address: String) {
        dashboardAddress = address
        snapshot = nil
        lastReceived = nil
        blockerMemory.reset()
        blockerProbe.reset()
        rowActionStates = [:]
        rebuild()
        trackNeedsYou()
        selectedAgentID = nil
        closePeek()
        answer.reset()
        permission.reset()
        message.reset()
        // Any scheduled retry for the old dashboard's agents is left to fire and no-op: its guard
        // (`pendingDirectSends[agentID]?.attempt == attempt - 1`) fails once the dict is cleared.
        pendingDirectSends = [:]
        // A route started against the old dashboard must never be actable once the feed has
        // switched, even if a reply lands with a coincidentally matching epoch and `routingState`
        // back to `.loading` from a route against the new one — so `.loading`/`.confirming` are
        // always wiped here, via the same helper Esc uses.
        _ = cancelRoutingIfActive()
        routingText = ""
        taggedAgentID = nil
        newWorker = nil
    }

    /// Fresh start for each summon: empty search, first row selected.
    func resetForShow() {
        keyMenu = nil
        closePeek()
        answer.close()
        permission.close()
        message.close()
        copier.clearFeedback()
        cancelConfirmations()
        // Bumps `routingEpoch` when it walks away from an active route, same as `cancelRoutingIfActive()`
        // (Esc) — otherwise a route started again after this summon reuses the same epoch, and a reply
        // from the abandoned route can pass `finishRouting`'s `epoch == routingEpoch` check and hijack it.
        _ = cancelRoutingIfActive()
        taggedAgentID = nil
        newWorker = nil
        query = ""
        rebuild()
        selectedAgentID = presentation.selectableAgentIDs.first
        focusRequest += 1
    }

    func moveSelection(by step: Int) {
        closePeek()
        answer.close()
        permission.close()
        message.close()
        hoverSelectedAgentID = nil
        selectedAgentID = AgentSelection.moved(from: selectedAgentID, by: step, in: presentation.selectableAgentIDs)
    }

    /// Hover: only rows that can be activated take the highlight.
    func select(agentID: String) {
        guard presentation.selectableAgentIDs.contains(agentID) else { return }
        // A panel opened by a session link appears (and scrolls to the row) under a resting
        // pointer, whose hover would replace the row the link asked for: hover counts again
        // once the pointer moves.
        if let pointer = pointerWhenSessionLinked {
            guard pointerLocation() != pointer else { return }
            pointerWhenSessionLinked = nil
        }
        hoverSelectedAgentID = agentID
        selectedAgentID = agentID
        closePeekUnlessStillSelected()
    }

    /// ↑/↓ from the keyboard: moves the highlight inside an open answer card,
    /// else the selection in the list.
    func moveSelectionOrAnswerHighlight(by step: Int) {
        // Machine chips (Jev persona confirm row, New worker step 2) claim Up/Down first: Left/Right
        // stay with the text caret. Up = previous chip, Down = next.
        if movePersonaMachine(by: step) { return }
        if moveNewWorkerSelection(by: step) { return }
        if moveCommandHighlight(by: step) { return }
        if answer.isOpen {
            answer.handle(step < 0 ? .up : .down)
        } else if permission.isOpen {
            permission.handle(step < 0 ? .up : .down)
        } else if message.isOpen {
            return   // the text field owns the arrows; from the search box they do nothing
        } else {
            moveSelection(by: step)
        }
    }

    /// Space. Ticks the highlighted option in an open answer card; otherwise
    /// peeks at the selected agent's screen, or closes the peek. Only
    /// with an empty search: otherwise it is a literal space in the query, and
    /// this returns false so the field types it.
    @discardableResult
    func togglePeek() -> Bool {
        if answer.isOpen {
            answer.handle(.space)
            return true
        }
        if permission.isOpen {
            permission.handle(.other)
            return true
        }
        if message.isOpen { return true }
        // While tagged the search box is a compose field: Space must always type a literal space
        // (the box is usually non-empty by then anyway, which already falls through below — but
        // right after tagging, before anything is typed, `query` is still empty and this would
        // otherwise open the pane peek on the very first keystroke).
        guard taggedAgentID == nil, newWorker == nil, query.isEmpty else { return false }
        // Every agent row has a peek (an ended or unreadable one says why), so the shared
        // rule only declines with nothing highlighted: Space is still consumed there.
        let state = CommandBarKeyState(
            selectedIndex: selectedAgentID == nil ? -1 : 0,
            queryIsEmpty: true,
            preview: preview.keyState(selectedRowHasPreview: selectedAgentID != nil)
        )
        if CommandBarKeyRouter.intent(for: CommandBarKeyPress(keyCode: 49, modifiers: []), state: state) == .togglePreview {
            if preview.isOpen { closePeek() } else { openPeekOnSelected() }
        }
        return true
    }

    func closePeek() {
        peekLoader.cancel()
        peekMessageLoader.cancel()
        peekFormLoader.cancel()
        preview.close()
    }

    private func openPeekOnSelected() {
        guard let selectedAgentID,
              let agent = presentation.agents.first(where: { $0.id == selectedAgentID })
        else { return }
        var opened = PanePeek(agentID: agent.id, label: agent.label, projectName: agent.projectName, content: .loading)
        let shouldLoadForm: Bool = {
            guard agent.hookRequest == nil else { return false }
            switch agent.blockedOnYou {
            case .question, .questionLoading: return true
            default: return false
            }
        }()
        let messageSource = LatestMessageSource.choose(paneId: agent.paneId, rowId: agent.rowId)
        if !agent.host.isHerdr, agent.section != .ended, let sessionId = agent.sessionId {
            openLatestMessagePeek(opened, sessionId: sessionId)
            if shouldLoadForm { loadPeekPendingForm(for: opened.agentID, sessionId: sessionId, source: messageSource) }
            return
        }
        if agent.section == .ended || agent.sessionId == nil { opened.message = .unavailable(PanePeek.noTranscriptMessage) }
        guard let paneId = agent.paneId, !paneId.isEmpty else {
            opened.content = .unavailable(PanePeek.endedAgentMessage)
            preview.open(rowID: opened.agentID, content: opened)
            if shouldLoadForm { loadPeekPendingForm(for: opened.agentID, sessionId: agent.sessionId, source: messageSource) }
            return
        }
        guard let statusSource else {
            opened.content = .unavailable(PanePeek.noSourceMessage)
            preview.open(rowID: opened.agentID, content: opened)
            return
        }
        preview.open(rowID: opened.agentID, content: opened)
        peekLoader.load({ await statusSource.paneScreen(paneId: paneId) }) { [weak self] result in
            self?.preview.updateContent(for: opened.agentID) { $0.content = PanePeek.content(from: result) }
        }
        if let sessionId = agent.sessionId, opened.message == .loadingLatestMessage { loadPeekLastMessage(for: opened.agentID, sessionId: sessionId, source: messageSource) }
        if shouldLoadForm { loadPeekPendingForm(for: opened.agentID, sessionId: agent.sessionId, source: messageSource) }
    }

    /// Reads the transcript (or dashboard for a remote row) for a multi-question form while peeking.
    private func loadPeekPendingForm(for agentID: String, sessionId: String?, source: LatestMessageSource) {
        let load = loadPeekForm
        let status = statusSource
        peekFormLoader.load({ await LatestMessageSource.readPendingForm(source, sessionId: sessionId, readLocal: load, status: status) }) { [weak self] form in
            self?.preview.updateContent(for: agentID) { $0.form = form }
        }
    }

    /// The Last message tab of a herdr row: the session transcript's latest message.
    private func loadPeekLastMessage(for agentID: String, sessionId: String, source: LatestMessageSource) {
        let load = loadPeekMessage
        let status = statusSource
        peekMessageLoader.load({ await LatestMessageSource.read(source, sessionId: sessionId, readLocal: load, status: status) }) { [weak self] context in
            self?.preview.updateContent(for: agentID) { $0.message = PanePeek.content(fromLatestMessage: context.latestMessage) }
        }
    }

    /// A status-only row has no pane to read: both its old peek and its Last message tab are the
    /// transcript's latest message; its Terminal tab says there is none.
    private func openLatestMessagePeek(_ opened: PanePeek, sessionId: String) {
        var opened = opened
        opened.content = .loadingLatestMessage
        preview.open(rowID: opened.agentID, content: opened)
        let load = loadPeekMessage
        peekMessageLoader.load({ await load(sessionId) }) { [weak self] context in
            self?.preview.updateContent(for: opened.agentID) {
                $0.content = PanePeek.content(fromLatestMessage: context.latestMessage)
                $0.message = $0.content
            }
        }
    }

    /// Click on a peek tab.
    func selectPeekTab(_ tab: PanePeek.Tab) {
        guard let agentID = peek?.agentID else { return }
        preview.updateContent(for: agentID) { $0.tab = tab }
    }

    /// ←/→ (or Tab) while peeking, routed by `PeekKeyRouting`.
    func handlePeekKey(_ action: PeekKeyRouting.Action) {
        switch action {
        case .toggle: togglePeekTab()
        case .select(let tab): selectPeekTab(tab)
        }
    }

    /// Tab while peeking: the other tab.
    func togglePeekTab() {
        guard let tab = peek?.tab else { return }
        selectPeekTab(tab == .lastMessage ? .terminal : .lastMessage)
    }

    /// The peeked agent, if still listed.
    var peekAgent: AgentSnapshot? {
        guard let agentID = peek?.agentID else { return nil }
        return presentation.agents.first { $0.id == agentID }
    }

    /// Why the peek's message box cannot send, nil when it can (same gate as `MessageCardModel.sendDirect`).
    var peekMessageRefusal: String? {
        guard let agent = peekAgent else { return "This agent left the list." }
        return RowButtons.usableButtons(for: agent).contains(.message) ? nil : "This agent can't take a message right now."
    }

    /// Return in the peek's message box: the Tab-tag compose path (`MessageDraftValidator`, then
    /// `sendDirectMessage` → `MessageCardModel.sendDirect`). True = sent off (the box clears).
    /// A `/compact` draft returns false: the box keeps it until the dashboard has the job, then
    /// `peekDraftEdit` clears it (a refusal leaves it exactly as typed).
    @discardableResult
    func sendFromPeek(_ draft: String) -> Bool {
        guard let agent = peekAgent else { return false }
        let agentID = agent.id
        let onAccepted: () -> Void = { [weak self] in self?.editPeekDraft(agentID: agentID, from: draft, to: "") }
        if startCompactIfDraft(draft, to: agent, onAccepted: onAccepted) != nil { return false }
        let verdict = MessageDraftValidator.check(draft)
        guard case .ready(let text) = verdict else {
            showAnswerNotice(MessageDraftValidator.headlessRefusal(for: verdict) ?? "Nothing to send.")
            return false
        }
        return sendDirectMessage(to: agent, text: text, origin: .peek)
    }

    private func closePeekUnlessStillSelected() {
        if preview.isOpen, preview.rowID != selectedAgentID { closePeek() }
    }

    /// Enter: presses the highlighted button, or with none highlighted switches to the agent.
    /// A held key (`isKeyRepeat`) does nothing: the press that armed a two-press action (Done, auto mode,
    /// Allow always) must not be confirmed by the same finger still being down.
    func activateSelected(isKeyRepeat: Bool = false) {
        guard !isKeyRepeat else { return }
        if confirmRoutingIfPending() { return }
        if isRoutingInFlight() { return }
        if answer.isOpen {
            answer.handle(.enter)
            return
        }
        if permission.isOpen {
            permission.handle(.enter)
            return
        }
        if message.isOpen {
            message.pressSend()
            return
        }
        if handleNewWorkerReturn() || runHighlightedCommandRow() || enterNewWorkerIfCommand() || beginNewViewIfCommand() { return }
        if sendToTaggedIfPending() { return }
        guard let selectedAgentID else { return }
        if let highlightedButton {
            press(highlightedButton, on: selectedAgentID)
        } else {
            activate(agentID: selectedAgentID)
        }
    }

    /// The mouse-click path to switching agents (`AgentListView`'s `.onTapGesture`) — a second,
    /// independent entry point from `activateSelected`'s keyboard Return. Ignored while any route
    /// is pending (`.loading`, `.confirming`): the same "nothing else should fire mid-route" rule
    /// `activateSelected` applies to Return must hold here too, or a click bypasses it entirely.
    /// Both states are swallowed the same way (`press(_:on:)`'s card-opening cases apply the
    /// identical guard) rather than letting a click confirm a route meant for the row Jev picked,
    /// not the row the user happened to click — confirming stays Return's job alone.
    func activate(agentID: String) {
        guard routingState == nil else { return }
        guard presentation.selectableAgentIDs.contains(agentID),
              let agent = presentation.agents.first(where: { $0.id == agentID })
        else { return }
        onActivate(agent)
    }

    // MARK: - Row buttons (Done / Park / Unpark / Close pane)

    private var selectedAgent: AgentSnapshot? {
        selectedAgentID.flatMap { id in presentation.agents.first { $0.id == id } }
    }

    /// ←/→: moves the highlight across the selected row's buttons. Only with an
    /// empty search (otherwise the arrows move the text caret, and this returns
    /// false so the field handles them) - the same rule as Space-to-peek.
    /// While peeking the arrows do nothing. Left off the first button
    /// un-highlights it and cancels a pending confirmation.
    @discardableResult
    func moveButtonHighlight(by step: Int) -> Bool {
        guard query.isEmpty, newWorker == nil else { return false }
        if permission.isOpen {
            permission.handle(.other)   // a stray key never carries a pending "Allow always" over
            return true
        }
        guard !answer.isOpen, !message.isOpen else { return true }
        guard peek == nil, let agent = selectedAgent else { return true }
        let previous = highlightedButton
        highlightedButton = RowButtonHighlight.moved(from: previous, by: step, in: usableButtons(for: agent))
        if previous != nil, highlightedButton == nil { cancelConfirmation(for: agent.id) }
        return true
    }

    /// Esc: backs out of the button level (un-highlights, cancels a pending
    /// confirmation). False when there was nothing to back out of, so Esc
    /// goes on to close the peek / panel.
    func backOutOfButtons() -> Bool {
        if cancelRoutingIfActive() { return true }
        if backOutOfNewWorker() { return true }
        // A card takes precedence over an (invisible, background) tag: `press(_:on:)` already
        // clears the tag the moment a card opens, but this ordering is the same belt-and-suspenders
        // rule `activateSelected()` already applies (its card checks precede `sendToTaggedIfPending()`
        // too) — Esc must close what the user is actually looking at.
        if answer.isOpen {
            answer.handle(.escape)   // to the list; ignored while an answer is being sent
            return true
        }
        if permission.isOpen {
            permission.handle(.escape)   // cancels a pending "Allow always", else back to the list
            return true
        }
        if message.isOpen {
            message.handleEscape()   // back to the list; ignored while the message is being sent
            return true
        }
        if cancelTagIfActive() { return true }
        guard let selectedAgentID else { return false }
        let confirming = isConfirming(selectedAgentID)
        guard highlightedButton != nil || confirming else { return false }
        highlightedButton = nil
        cancelConfirmation(for: selectedAgentID)
        return true
    }

    /// A press on `button` of agent `agentID` (mouse, or Enter on the highlight).
    /// Park / Unpark act at once; Done / Close pane ask the dashboard, and the
    /// returned task ends when it has answered (tests await it).
    // MARK: - ⌘K keyboard ⋯ menu

    /// The selected row's ⋯ menu as a keyboard menu (⌘K), or nil. See `RowKeyMenu`.
    @Published private(set) var keyMenu: RowKeyMenu?

    /// ⌘K: opens the selected row's ⋯ items (same list as the mouse menu); ⌘K again closes. Never over a card.
    func toggleKeyMenu() {
        if keyMenu != nil { keyMenu = nil; return }
        guard !isCardOpen, peek == nil, let agent = selectedAgent else { return }
        var identity: QuestionIdentity?
        if case .question(let question)? = agent.blockedOnYou { identity = question.identity }
        keyMenu = RowKeyMenu(
            agentID: agent.id,
            answers: RowKeyMenu.answerEntries(for: agent, isAwaiting: answer.isAwaiting(agent)),
            questionIdentity: identity,
            items: AgentActionList.menuItems(for: agent, tree: treeModel.tree)
        )
    }

    /// A ⌘K answer pick: opens the card exactly like the row's red Answer (`press(.answer)`), then
    /// presses the option's digit in it — the card's own send path (pre-send pane read, tracker, one
    /// send). The card stays open instead when it turned out to be a form, or is on another question
    /// than the menu showed; the Other row leaves it open typing.
    func answerFromKeyMenu(optionIndex: Int, agentID: String, question: QuestionIdentity?) {
        press(.answer, on: agentID)
        guard let card = answer.card, card.agentID == agentID, card.form == nil,
              card.state.question.identity == question else { return }
        answer.handle(.digit(optionIndex))
    }

    /// A key while the ⌘K menu is open; true = the menu used it (the panel's key monitor then drops the event).
    @discardableResult
    func handleKeyMenu(_ key: RowKeyMenu.Key) -> Bool {
        guard var menu = keyMenu else { return false }
        let effect = menu.handle(key)
        switch effect {
        case .none: keyMenu = menu
        case .close: keyMenu = nil
        case .activate(let button):
            keyMenu = nil
            press(button, on: menu.agentID)
        case .answer(let optionIndex):
            keyMenu = nil
            answerFromKeyMenu(optionIndex: optionIndex, agentID: menu.agentID, question: menu.questionIdentity)
        }
        return true
    }

    /// A click on one of the ⌘K menu's items.
    func chooseKeyMenuItem(at index: Int) {
        guard let menu = keyMenu else { return }
        switch menu.activate(index) {
        case .none, .close: return
        case .activate(let button):
            keyMenu = nil
            press(button, on: menu.agentID)
        case .answer(let optionIndex):
            keyMenu = nil
            answerFromKeyMenu(optionIndex: optionIndex, agentID: menu.agentID, question: menu.questionIdentity)
        }
    }

    @discardableResult
    /// The row ⋯ menu's "Report to" submenu: attach `agentID` under the picked `targetID` (a chief
    /// or an Unassigned worker, `AgentTree.reportTargets`). Same gate as pressing "Report to…".
    func reportTo(_ targetID: String, from agentID: String) {
        guard let agent = presentation.agents.first(where: { $0.id == agentID }),
              isPressable(.reportTo, on: agent),
              let tree = treeModel.tree, let child = tree.node(withID: agentID), let parent = tree.node(withID: targetID)
        else { return }
        treeModel.selectedNodeID = agentID
        treeModel.attach(child: child, to: parent)
    }

    func press(_ button: RowButton, on agentID: String) -> Task<Void, Never>? {
        guard let agent = presentation.agents.first(where: { $0.id == agentID }),
              isPressable(button, on: agent) else { return nil }
        switch RowActionMachine.plan(pressing: button, current: rowActionStates[agentID]) {
        case .ignore:
            return nil
        case .park:
            setParked(true, agent: agent)
            return nil
        case .unpark:
            setParked(false, agent: agent)
            return nil
        case .peek:
            selectedAgentID = agentID
            if peek?.agentID == agentID { closePeek() } else { openPeekOnSelected() }
            return nil
        case .openAnswer:
            guard routingState == nil else { return nil }   // see `activate(agentID:)`: nothing else fires mid-route
            selectedAgentID = agentID
            closePeek()
            taggedAgentID = nil   // a card taking over the keyboard must not leave a tag lingering behind it
            permission.close()
            message.close()
            answer.open(agent)
            return nil
        case .openReview:
            guard routingState == nil else { return nil }
            selectedAgentID = agentID
            closePeek()
            taggedAgentID = nil
            answer.close()
            message.close()
            permission.open(agent)
            return nil
        case .openMessage:
            guard routingState == nil else { return nil }
            selectedAgentID = agentID
            closePeek()
            taggedAgentID = nil
            answer.close()
            permission.close()
            message.open(agent)
            return nil
        case .openTerminal:
            onActivate(agent)
            return nil
        case .sendQuickCommand(let text):
            sendDirectMessage(to: agent, text: text)
            return nil
        case .startCompact:
            startCompactJob(on: agent, draft: CompactDraft(instructions: nil, followUp: nil))
            return nil
        case .send(let kind, let confirmed):
            return send(kind, confirmed: confirmed, button: button, agent: agent)
        case .reportToNearestChief:
            treeModel.selectedNodeID = agentID   // menu press may not be on the currently-selected row
            treeModel.indentSelected()
            return nil
        case .stopReporting:
            treeModel.selectedNodeID = agentID
            treeModel.outdentSelected()
            return nil
        case .resumeOnNextAccount:
            return resumeOnNextAccount(agent)
        case .setPinned(let pinned):
            guard let key = agent.pinKey else { return nil }
            return setPinned(pinned, key: key, name: agent.label)
        }
    }

    // MARK: - Pins

    /// The pinned agents the list shows: the dashboard's, with a press it has not shown back yet.
    var shownPins: [AgentPin]? { pinOverlay.effective(server: snapshot?.pins, now: now()) }

    /// Pin / Unpin on the dashboard's shared pin list (`/api/pins`, same list as Agent Bar web). Shown at
    /// once; a refusal (limit, older dashboard, unreachable) puts the list back with a footer notice.
    /// Also the Not running row's Unpin (`PinnedOffRowView`), which has no agent to press on.
    @discardableResult
    func setPinned(_ pinned: Bool, key: String, name: String) -> Task<Void, Never>? {
        guard let statusSource, let current = shownPins else { return nil }
        let verb = pinned ? "pin" : "unpin"
        guard let next = AgentPins.applying(pin: pinned, key: key, name: name, to: current, now: now()) else {
            showFailureNotice(.actionFailed("Couldn't pin \(name): \(AgentPins.limitMessage)"))
            return nil
        }
        pinOverlay.hold(next, now: now())
        rebuild()
        return Task { [weak self] in
            let outcome = await statusSource.setPinned(pinned, key: key, name: name)
            guard let self else { return }
            switch outcome {
            case .saved(let pins):
                self.pinOverlay.hold(pins, now: self.now())
            case .failed(let reason, let pins):
                if let pins { self.pinOverlay.hold(pins, now: self.now()) } else { self.pinOverlay.clear() }
                self.showFailureNotice(.actionFailed("Couldn't \(verb) \(name): \(reason)"))
            }
            self.rebuild()
            self.selectedAgentID = AgentSelection.reconciled(self.selectedAgentID, in: self.presentation.selectableAgentIDs)
        }
    }

    // MARK: - Account rotation

    private func resumeOnNextAccount(_ agent: AgentSnapshot) -> Task<Void, Never>? {
        guard let statusSource, let paneId = agent.paneId else {
            showFailureNotice(.actionFailed("Couldn't resume \(agent.label): \(PanePeek.noSourceMessage)"))
            return nil
        }
        return Task { [weak self] in
            let outcome = await statusSource.resumeOnNextAccount(paneId: paneId)
            switch outcome {
            case .succeeded: self?.showFailureNotice(.created("Resuming \(agent.label) on the next account…"))
            case .failed(let reason): self?.showFailureNotice(.actionFailed("Couldn't resume \(agent.label): \(reason)"))
            }
        }
    }

    /// The prompt's one key (⌘Y) or click: lets the router use the paid fallback account. One press, one request.
    @discardableResult
    func approvePendingFallback() -> Task<Void, Never>? {
        guard !isApprovingFallback, let statusSource, let pending = snapshot?.pendingFallback else { return nil }
        isApprovingFallback = true
        return Task { [weak self] in
            let outcome = await statusSource.approveFallback(id: pending.id)
            self?.isApprovingFallback = false
            switch outcome {
            case .succeeded: self?.showFailureNotice(.created("Continuing on \(pending.displayLabel)."))
            case .failed(let reason): self?.showFailureNotice(.actionFailed("Couldn't approve \(pending.displayLabel): \(reason)"))
            }
        }
    }

    /// `button` is currently something `agent`'s row would let the user act on right now —
    /// whichever surface it lives on (its capsule strip or the ⋯ menu, `TreeRowActions.isPressable`) —
    /// and the row is not mid-flight on some other send (no actions while a spinner or a
    /// "Message sent" label is showing in their place).
    private func isPressable(_ button: RowButton, on agent: AgentSnapshot) -> Bool {
        guard sendingLabel(for: agent) == nil, sentLabel(for: agent) == nil else { return false }
        return TreeRowActions.isPressable(button, on: agent, tree: treeModel.tree)
    }

    private func setParked(_ isParked: Bool, agent: AgentSnapshot) {
        let agentID = agent.id
        let following = AgentSelection.neighbour(of: agentID, in: presentation.selectableAgentIDs)
        rowActionStates[agentID] = nil
        if isParked { triage.park(agentID) } else { triage.unpark(agentID) }
        triageStore.save(triage)
        postParked(isParked, agent: agent)
        rebuild()
        trackNeedsYou()
        // A parked row leaves the top of the list: carry on with the next one.
        // An unparked one stays selected, wherever it lands.
        selectedAgentID = AgentSelection.reconciled(isParked ? following : agentID, in: presentation.selectableAgentIDs)
        highlightedButton = nil
        // Parking tells the session it's shelved for a while: shrink its context now
        // rather than let it sit stale until someone resumes it. Only a row the compact job can
        // serve (the same gate as the ⋯ menu's Compact, `RowButtons.takesCompactJob`) gets it: an
        // inbox row, one asking something, a non-Claude pane or one with no route still parks, just
        // uncompacted. The compact step is the dashboard's job (Sonnet → /compact → model restored),
        // the last step of Park: it waits on the job (the row shows its progress in place of its
        // buttons until it settles, then "Compacted ✓"). A failed job keeps the row parked and says
        // why in the footer (`startCompactJob`); nothing is retried.
        if isParked, RowButtons.takesCompactJob(agent) {
            startCompactJob(on: agent, draft: CompactDraft(instructions: nil, followUp: nil))
        }
    }

    /// Puts the press on the dashboard's shared park list (the web app sees it on its next poll). An older
    /// dashboard (no pinKey) keeps it in the local list only. Refused: the row goes back, with a notice.
    private func postParked(_ isParked: Bool, agent: AgentSnapshot) {
        guard let statusSource, let pinKey = agent.pinKey else { return }
        let agentID = agent.id
        Task { [weak self] in
            let outcome = await statusSource.setParked(isParked, pinKeys: [pinKey])
            guard let self, case .failed(let reason) = outcome else { return }
            self.triage.forget(agentID)
            self.rebuild()
            self.trackNeedsYou(reportingArrivals: false)
            self.showFailureNotice(.actionFailed("Couldn't \(isParked ? "park" : "unpark") \(agent.label): \(reason)"))
        }
    }

    /// First run against a dashboard with a park list (rows carry pinKeys): posts the local list once,
    /// then clears it (`TriageStore.markMigrated`). Until that succeeds the local list keeps parking
    /// (retried at most once a minute).
    private func migrateLocalParksIfDue(_ snapshot: StatusSnapshot) {
        guard !triageStore.isMigrated, !isMigratingParks, !snapshot.health.isDown, let statusSource,
              snapshot.agents.contains(where: { $0.pinKey != nil }) else { return }
        if let last = lastParkMigrationAttempt, now().timeIntervalSince(last) < 60 { return }
        let keys = Self.pinKeys(forParked: triage.parkedIDs, in: snapshot.agents)
        guard !keys.isEmpty else {
            triageStore.markMigrated()
            return
        }
        isMigratingParks = true
        lastParkMigrationAttempt = now()
        Task { [weak self] in
            let outcome = await statusSource.setParked(true, pinKeys: keys)
            guard let self else { return }
            self.isMigratingParks = false
            if outcome == .succeeded { self.triageStore.markMigrated() }
        }
    }

    /// The pinKeys of the locally parked rows the dashboard can see (gone rows are dropped, as before).
    static func pinKeys(forParked ids: Set<String>, in agents: [AgentSnapshot]) -> [String] {
        let keys = agents.filter { ids.contains($0.id) }.compactMap(\.pinKey)
        return Array(Set(keys)).sorted()
    }

    private func send(_ kind: SessionActionKind, confirmed: Bool, button: RowButton, agent: AgentSnapshot) -> Task<Void, Never>? {
        guard let statusSource, let rowId = agent.rowId else {
            showFailureNotice(.actionFailed(RowActionText.failureNotice(kind: kind, message: PanePeek.noSourceMessage)))
            return nil
        }
        rowActionStates[agent.id] = .busy(button)
        return Task { [weak self] in
            let outcome = await statusSource.perform(kind, rowId: rowId, confirmed: confirmed)
            self?.finishPress(of: button, kind: kind, agentID: agent.id, outcome: outcome)
        }
    }

    private func finishPress(of button: RowButton, kind: SessionActionKind, agentID: String, outcome: SessionActionOutcome) {
        let result = RowActionMachine.state(after: outcome, pressing: button)
        rowActionStates[agentID] = result.state
        if let failure = result.failure {
            showFailureNotice(.actionFailed(RowActionText.failureNotice(kind: kind, message: failure)))
        }
        if case .completed = result.state {
            expireCompletedState(of: agentID, after: completedHoldSeconds)
            // Done: the agent is finished with, so carry on with the next row.
            if button == .done, selectedAgentID == agentID {
                let following = AgentSelection.neighbour(of: agentID, in: presentation.selectableAgentIDs)
                selectedAgentID = following ?? selectedAgentID
            }
        }
    }

    /// After an answered question: on to the next row that needs the user.
    private func advanceSelection(pastAnswered agentID: String) {
        let needsYouIDs = presentation.agents.filter { $0.section == .needsYou && $0.canFocus }.map(\.id)
        if let following = AgentSelection.neighbour(of: agentID, in: needsYouIDs) { selectedAgentID = following }
    }

    /// Keeps an open answer card true to the latest status (over every agent the
    /// user could see, not just the ones the search leaves).
    private func reconcileAnswerCard() {
        let shown = snapshot.map { AgentListBuilder.shownAgents(in: $0, settings: listSettings, triage: triage) } ?? []
        answer.reconcile(with: shown)
        permission.reconcile(with: shown)
        message.reconcile(with: shown)
    }

    /// A "completed" row waits for the next status update to show the result;
    /// if none does (a lagging feed), it stops waiting rather than stay stuck.
    private func expireCompletedState(of agentID: String, after seconds: TimeInterval) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard case .completed? = self?.rowActionStates[agentID] else { return }
            self?.rowActionStates[agentID] = nil
        }
    }

    /// After a refresh: forget states of rows that are gone, and completed ones
    /// whose button is gone too (the result has arrived); drop a highlight
    /// on a button the row no longer has.
    private func settleRowActions() {
        let agentsByID = Dictionary(presentation.agents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rowActionStates = rowActionStates.filter { id, state in
            guard let agent = agentsByID[id] else { return false }
            // Done/Close pane live in the ⋯ menu now, not `usableButtons` — `isPressable` still
            // finds them there, so "still completed" keeps meaning "the dashboard hasn't caught up yet".
            if case .completed(let button) = state { return RowButtons.isPressable(button, on: agent) }
            return true
        }
        if let agent = selectedAgent {
            highlightedButton = RowButtonHighlight.reconciled(highlightedButton, in: usableButtons(for: agent))
        } else {
            highlightedButton = nil
        }
    }

    private func isConfirming(_ agentID: String) -> Bool {
        if case .confirming? = rowActionStates[agentID] { return true }
        return false
    }

    private func cancelConfirmation(for agentID: String) {
        if isConfirming(agentID) { rowActionStates[agentID] = nil }
    }

    private func cancelConfirmations() {
        rowActionStates = rowActionStates.filter { _, state in
            if case .confirming = state { return false }
            return true
        }
    }

    /// A switch worked: count it toward the agent's ranking.
    func recordSwitch(to agentID: String) {
        frecency = FrecencyStore.recordingVisit(to: agentID, in: frecency, now: now())
        store.save(frecency)
        rebuild()
    }

    /// A switch failed: show why, in the panel, until the user closes it. Not counted
    /// toward ranking (a dead pane must not float to the top).
    func reportSwitchFailure(_ message: String) {
        showFailureNotice(.switchFailed(message))
    }

    // MARK: - Session link (`agentbar://session/<rowId>`)

    static let sessionNotRunningNotice = "That session isn't running."

    /// A session link asked for this row, before the first status reading arrived.
    private var pendingSessionLinkID: String?
    /// Where the pointer rested when a session link selected a row; hover is ignored until it moves.
    private var pointerWhenSessionLinked: CGPoint?
    /// The pointer's screen position (injectable for tests).
    var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }

    /// Selects the row a session link names (its dashboard `rowId`, or the row's own id), exactly
    /// as if the user had arrowed to it in a freshly summoned panel, and opens its peek (details). Before the first status reading
    /// the request waits for it; a row that isn't listed shows "That session isn't running."
    func revealSession(id: String) {
        guard snapshot != nil else {
            pendingSessionLinkID = id
            return
        }
        pendingSessionLinkID = nil
        let selectable = presentation.selectableAgentIDs
        let match = (snapshot?.agents ?? []).first { $0.rowId == id && selectable.contains($0.id) }?.id
            ?? (selectable.contains(id) ? id : nil)
        guard let match else {
            showFailureNotice(.actionFailed(Self.sessionNotRunningNotice))
            return
        }
        hoverSelectedAgentID = nil
        selectedAgentID = match
        pointerWhenSessionLinked = pointerLocation()
        // Straight to its details: the peek (screen, or latest message for a status-only row).
        closePeek()
        openPeekOnSelected()
    }

    /// The buttons the keyboard and mouse can use on `agent`'s row: none while its answer or decision is on its way.
    private func usableButtons(for agent: AgentSnapshot) -> [RowButton] {
        guard sendingLabel(for: agent) == nil, sentLabel(for: agent) == nil else { return [] }
        // Same left-to-right order the row draws (red blocker button last), so ←/→ walk the screen.
        return RowButtons.drawingOrder(TreeRowActions.availableButtons(for: agent, tree: treeModel.tree)).filter(\.isEnabled).map(\.button)
    }

    /// What the row says in place of its buttons while an answer or decision is on its way; nil when none is.
    /// Covers the gap between a headless send's retries too (`message.sendingLabel` only knows
    /// about the attempt actually in flight, not the backoff between them) so the row doesn't
    /// flicker back to its normal buttons for a few seconds between tries.
    func sendingLabel(for agent: AgentSnapshot) -> String? {
        if answer.isAwaiting(agent) { return "Sending answer…" }
        if let label = permission.sendingLabel(for: agent) ?? message.sendingLabel(for: agent) { return label }
        return pendingDirectSends[agent.id] != nil ? MessageCardModel.sendingLabel : nil
    }

    /// What the row says for a few seconds after a message to it went ("Message sent" / "Message queued").
    func sentLabel(for agent: AgentSnapshot) -> String? {
        message.sentLabel(for: agent)
    }

    // MARK: - Copy

    /// The row's copy icon.
    func copyIdentity(of agent: AgentSnapshot) {
        copier.copy(agent.identityText, for: agent.id)
    }

    /// ⌘C with no card open: the highlighted row's agent details. False when no row is highlighted.
    @discardableResult
    func copySelectedIdentity() -> Bool {
        guard let agent = selectedAgent else { return false }
        copyIdentity(of: agent)
        return true
    }

    /// The card's copy button or ⌘C. False when no card is open (the key is then left alone).
    @discardableResult
    func copyOpenCardIdentity() -> Bool {
        if let card = answer.card {
            copier.copy(card.identityText, for: card.agentID)
        } else if let card = permission.card {
            copier.copy(card.identityText, for: card.agentID)
        } else if let card = message.card {
            copier.copy(card.identityText, for: card.agentID)
        } else {
            return false
        }
        return true
    }

    /// The card's "Open agent" button: brings the agent whose card is open to the front, same as
    /// activating its row. False when no card is open or the agent has since dropped off the list.
    @discardableResult
    func openCardAgent() -> Bool {
        let agentID = answer.card?.agentID ?? permission.card?.agentID ?? message.card?.agentID
        guard let agentID, let agent = presentation.agents.first(where: { $0.id == agentID }) else { return false }
        onActivate(agent)
        return true
    }

    /// The peek view's "Open agent" button. False if the peeked agent has since dropped off the list.
    @discardableResult
    func openPeekAgent() -> Bool {
        guard let agentID = peek?.agentID, let agent = presentation.agents.first(where: { $0.id == agentID }) else {
            return false
        }
        onActivate(agent)
        return true
    }

    /// A digit typed while a card is open: picks that option on it (the search box types nothing).
    func handleCardDigit(_ number: Int) {
        if answer.isOpen { answer.handle(.digit(number)) }
        else if permission.isOpen { permission.handle(.digit(number)) }
    }

    /// The answer card's free-text option is typing: its text box owns every printable key.
    var cardTextHasKeyboard: Bool { answer.card?.state.phase == .typingOther }

    /// A printable key that reached the search box while the card's text box is typing.
    func typeIntoCardText(_ text: String) {
        answer.card?.state.type(text)
    }

    /// Any other character typed while a card is open: dropped (it still cancels a pending "Allow always").
    func handleCardStrayKey() {
        if permission.isOpen { permission.handle(.other) }
    }

    func showAnswerNotice(_ sentence: String) {
        guard !isOpeningCardForCorner else { return }
        showFailureNotice(.actionFailed(sentence))
    }

    /// A failure to show in the panel: it stays, whether or not the panel is on screen, until
    /// the user dismisses it or a newer failure replaces it.
    private func showFailureNotice(_ notice: PanelFooterNotice) {
        failureNotice.show(notice)
        refreshFooterNotice()
    }

    /// The global shortcut could not be registered; shown until the app quits.
    func reportHotkeyIssue(_ message: String?) {
        hotkeyIssue = message
        refreshFooterNotice()
    }

    /// The ✕ / Esc: closes the failure notice. False when there is none, so Esc goes on to
    /// its other jobs (the shortcut warning is not closable; it goes when the shortcut works).
    @discardableResult
    func dismissFooterNotice() -> Bool {
        guard failureNotice.dismiss() else { return false }
        refreshFooterNotice()
        return true
    }

    private func refreshFooterNotice() {
        footerNotice = PanelFooterNotice.resolve(failure: failureNotice.notice, hotkeyIssue: hotkeyIssue)
    }

    /// Focus mode (`FocusMode/`): every agent in Needs you (blocked or generic idle), in the list's
    /// display order with an empty search. Empty without a trustworthy reading.
    /// The feed is up: an empty agent list then really means nobody needs you.
    var isStatusFeedLive: Bool { snapshot.map { !$0.health.isDown } ?? false }

    func focusCandidates() -> [AgentSnapshot] {
        guard let needsYou = AgentListBuilder.needsYouAgents(snapshot: snapshot, settings: listSettings, triage: triage) else { return [] }
        let display = AgentListBuilder.presentation(
            snapshot: snapshot, query: "", frecency: frecency, now: now(), settings: listSettings, triage: triage
        ).agents.map(\.id)
        let byID = Dictionary(needsYou.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = FocusQueue.listOrder(needsYou: needsYou.map(\.id), displayOrder: display).compactMap { byID[$0] }
        return FocusQueue.groupByFolder(ordered) { FocusQueue.folderKey(cwd: $0.cwd, projectName: $0.projectName) }
    }

    /// The Focus button's badge: agents in Needs you as the list shows them.
    var focusCount: Int { presentation.agents.filter { $0.section == .needsYou }.count }

    /// What the corner tab says when the pointer rests in the corner.
    func needsYouSummary() -> CornerTabContent {
        CornerTabContent.summary(of: AgentListBuilder.needsYouAgents(snapshot: snapshot, settings: listSettings, triage: triage))
    }

    // MARK: - Corner tab card

    private var isOpeningCardForCorner = false

    /// The corner tab found `agentID` to be the sole agent blocked with something answerable: opens
    /// its card exactly as the row's Answer/Review press would, so the corner shows the live card
    /// (form batches, plan feedback, everything). Already open for that agent (from here or from an
    /// earlier row press) is a no-op that reports success, so an in-progress draft or send is never
    /// reset. False when there is nothing to show (the agent is gone, its answer is in flight, no
    /// pane): the corner then shows its plain pill instead of an empty card. Looks in every shown
    /// agent, not just the searched list, so a leftover search never hides the blocked agent.
    @discardableResult
    func openCardForCorner(agentID: String) -> Bool {
        // The corner retries on its own (readings, card changes); "already answered" and the like are
        // not news to the user then, so a failed attempt stays silent.
        isOpeningCardForCorner = true
        defer { isOpeningCardForCorner = false }
        if answer.card?.agentID == agentID || permission.card?.agentID == agentID { return true }
        guard let snapshot,
              let agent = AgentListBuilder.shownAgents(in: snapshot, settings: listSettings, triage: triage)
                .first(where: { $0.id == agentID })
        else { return false }
        switch agent.blockedOnYou {
        case .question?:
            guard answer.open(agent) else { return false }
            message.close()
            permission.close()
            return true
        case .permissionReview?:
            guard permission.open(agent) else { return false }
            message.close()
            answer.close()
            return true
        case .questionLoading?, .questionNotAnswerable?, .permission?, nil:
            return false
        }
    }

    /// The answer the user just sent for `agentID` is still on its way (or waiting for the dashboard to
    /// catch up): the corner puts itself away instead of showing a pill about it.
    func isAnswerBeingSent(agentID: String) -> Bool {
        guard let snapshot,
              let agent = AgentListBuilder.shownAgents(in: snapshot, settings: listSettings, triage: triage)
                .first(where: { $0.id == agentID })
        else { return false }
        return answer.isAwaiting(agent)
    }

    /// The corner left card mode (a second agent became blocked, the sole one was dealt with, or
    /// the setting/panel took over): closes whichever card it had opened. Harmless if the send that
    /// resolved it already closed the card itself.
    func closeCardOpenedForCorner() {
        answer.close()
        permission.close()
    }

    /// Compares Needs you + Finished (`AgentListBuilder.arrivalAgents`: a new question, or a turn just
    /// done) with the previous reading and reports newcomers.
    private func trackNeedsYou(reportingArrivals: Bool = true) {
        let needsYou = AgentListBuilder.arrivalAgents(snapshot: snapshot, settings: listSettings, triage: triage)
        let arrivals = arrivalDetector.observe(needsYou)
        if reportingArrivals, let needsYou, let content = CornerTabContent.forArrivals(arrivals, among: needsYou) {
            onNeedsYouArrival(content)
        }
        onNeedsYouReading(reportingArrivals ? arrivals : [], needsYou)
    }

    /// Agents `view` would show right now, search ignored; nil without a trustworthy reading.
    func agentCount(in view: AgentSavedView) -> Int? {
        guard let snapshot, !snapshot.health.isDown else { return nil }
        return view.filter(AgentListBuilder.shownAgents(in: snapshot, settings: listSettings, triage: triage)).count
    }

    /// The shown page changed (`AgentPanelModel+Pages`): re-filter, selection to the first row.
    func pageDidChange() {
        closePeek()
        rebuild()
        selectedAgentID = presentation.selectableAgentIDs.first
    }

    func rebuild() {
        presentation = AgentListBuilder.presentation(
            snapshot: snapshot, query: query, frecency: frecency, now: now(), settings: listSettings, triage: triage,
            view: pages.activeView, expandedSections: expandedSections, pins: shownPins
        )
    }

    /// Opens or closes a collapsed section (Older questions: `AgentSection.startsCollapsed`).
    func toggleSection(_ section: AgentSection) {
        if expandedSections.contains(section) { expandedSections.remove(section) } else { expandedSections.insert(section) }
        rebuild()
        selectedAgentID = AgentSelection.reconciled(selectedAgentID, in: presentation.selectableAgentIDs)
    }
}
