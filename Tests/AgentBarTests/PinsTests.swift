import Foundation
import Testing
@testable import AgentBar

/// Pinned agents: the pure model (`AgentPins`, `PinOverlay`), the Pinned section in the list, the ⋯ items,
/// the wire, and the panel's optimistic write with rollback. Fake sources and scripted transports only.
struct AgentPinsTests {
    typealias F = AgentListFixtures

    static func pin(_ key: String, at t: Double = 1) -> AgentPin {
        let parts = key.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        return AgentPin(key: key, name: parts.last ?? key, machine: parts[0], project: parts[1], pinnedAt: t)
    }

    static func row(_ id: String, section: AgentSection = .working, key: String? = nil, canFocus: Bool? = nil) -> AgentSnapshot {
        var agent = F.agent(id, section: section, canFocus: canFocus)
        agent.pinKey = key ?? "local|demo|\(id)"
        return agent
    }

    // MARK: pure

    @Test func pinningAddsNewestFirstAndIsIdempotent() throws {
        let start = [Self.pin("local|demo|a")]
        let added = try #require(AgentPins.applying(pin: true, key: "oracle|web|b", name: "b", to: start, now: F.now))
        #expect(added.map(\.key) == ["oracle|web|b", "local|demo|a"])
        #expect(added.first?.machine == "oracle" && added.first?.project == "web" && added.first?.name == "b")
        #expect(AgentPins.applying(pin: true, key: "local|demo|a", name: "a", to: start, now: F.now) == start)
        #expect(AgentPins.applying(pin: false, key: "local|demo|zzz", name: "z", to: start, now: F.now) == start)
        #expect(AgentPins.applying(pin: false, key: "local|demo|a", name: "a", to: start, now: F.now) == [])
    }

    @Test func pinningPastTheLimitIsRefusedButUnpinningStillWorks() {
        let full = (0..<AgentPins.maxPins).map { Self.pin("local|demo|k\($0)") }
        #expect(AgentPins.applying(pin: true, key: "local|demo|new", name: "new", to: full, now: F.now) == nil)
        #expect(AgentPins.applying(pin: false, key: "local|demo|k0", name: "k0", to: full, now: F.now)?.count == AgentPins.maxPins - 1)
    }

    @Test func entriesPreferTheRunningRowThenSleepingThenEnded() {
        let key = "local|demo|x"
        let ended = Self.row("old", section: .ended, key: key)
        let sleeping = Self.row("zz", section: .sleeping, key: key)
        let live = Self.row("new", section: .working, key: key)
        let pins = [Self.pin(key)]
        #expect(AgentPins.entries(pins: pins, agents: [ended, sleeping, live]).first?.agent?.id == "new")
        #expect(AgentPins.entries(pins: pins, agents: [ended, sleeping]).first?.agent?.id == "zz")
        #expect(AgentPins.entries(pins: pins, agents: [ended]).first?.agent?.id == "old")
        #expect(AgentPins.entries(pins: pins, agents: []).first?.agent == nil)
    }

    @Test func markingSetsEachRowsStatusAndNilPinsHideTheFeature() {
        let agents = [Self.row("a"), Self.row("b"), F.agent("nokey")]
        let marked = AgentPins.marked(agents, pins: [Self.pin("local|demo|a")])
        #expect(marked.map(\.pinStatus) == [.pinned, .unpinned, .unavailable])
        #expect(AgentPins.marked(agents, pins: nil).map(\.pinStatus) == [.unavailable, .unavailable, .unavailable])
        let full = (0..<AgentPins.maxPins).map { Self.pin("local|demo|k\($0)") }
        #expect(AgentPins.marked([Self.row("b")], pins: full).first?.pinStatus == .unpinnedFull)
    }

    @Test func notRunningTextNamesARemoteMachineOnly() {
        #expect(AgentPins.notRunningText(Self.pin("oracle|demo|gone")) == "Not running · oracle · demo")
        #expect(AgentPins.notRunningText(Self.pin("local|demo|gone")) == "Not running · demo")
    }

    @Test func overlayWinsUntilThePushAgreesOrItTimesOut() {
        let server = [Self.pin("local|demo|a")]
        let pending = [Self.pin("local|demo|b"), Self.pin("local|demo|a")]
        var overlay = PinOverlay()
        #expect(overlay.effective(server: server, now: F.now) == server)
        overlay.hold(pending, now: F.now)
        #expect(overlay.effective(server: server, now: F.now) == pending)
        #expect(overlay.effective(server: nil, now: F.now) == nil)   // no pins feature: nothing to overlay
        overlay.observe(server: server, now: F.now.addingTimeInterval(1))   // the push has not caught up
        #expect(overlay.effective(server: server, now: F.now.addingTimeInterval(1)) == pending)
        overlay.observe(server: pending, now: F.now.addingTimeInterval(2))   // it has
        #expect(overlay.effective(server: server, now: F.now.addingTimeInterval(2)) == server)
        overlay.hold(pending, now: F.now)
        #expect(overlay.effective(server: server, now: F.now.addingTimeInterval(PinOverlay.settleSeconds)) == server)
    }

    // MARK: the list

    private func presentation(_ agents: [AgentSnapshot], pins: [AgentPin]?, query: String = "", view: AgentSavedView? = nil) -> AgentListPresentation {
        AgentListBuilder.presentation(snapshot: F.snapshot(agents), query: query, frecency: [:], now: F.now, view: view, pins: pins)
    }

    @Test func pinnedSectionLeadsAndAPinnedRowStaysInItsOwnSectionToo() {
        let agents = [Self.row("ask", section: .needsYou), Self.row("busy", section: .working)]
        let p = presentation(agents, pins: [Self.pin("local|demo|busy"), Self.pin("local|demo|ask")])
        #expect(p.rows.prefix(3).map(\.id) == ["group-pinned", "pinned-agent-busy", "pinned-agent-ask"])
        #expect(p.rows.map(\.id).contains("agent-ask"))   // still in Needs you, as on the web's desktop page
        #expect(p.rows.map(\.id).contains("agent-busy"))
        #expect(p.selectableAgentIDs == ["busy", "ask"])   // each agent once: ↑/↓ never loop between copies
        #expect(p.agents.map(\.id) == ["busy", "ask"])
        #expect(p.agents.allSatisfy { $0.pinStatus == .pinned })
    }

    @Test func aPinnedRowThatNeedsYouKeepsItsRedButton() {
        var ask = Self.row("ask", section: .needsYou)
        ask.blocker = .questionNotAnswerable
        let p = presentation([ask], pins: [Self.pin("local|demo|ask")])
        guard case .agent(let pinned, .pinned)? = p.rows.dropFirst().first else { Issue.record("no pinned row"); return }
        #expect(RowButtons.available(for: pinned).contains { $0.button == .openTerminal })
        #expect(RowButtons.menuItems(for: pinned).contains { $0.button == .unpin })
    }

    @Test func aGonePinIsANotRunningRowAndAnEndedOneToo() {
        let ended = Self.row("old", section: .ended, canFocus: false)
        let p = presentation([ended, Self.row("live")], pins: [Self.pin("oracle|demo|gone"), Self.pin("local|demo|old")])
        #expect(p.rows.prefix(3).map(\.id) == ["group-pinned", "pinned-oracle|demo|gone", "pinned-local|demo|old"])
        #expect(p.rows[1].selectableAgentID == nil && p.rows[2].selectableAgentID == nil)
    }

    @Test func noPinnedSectionWithoutPinsWhileSearchingOrOnASavedView() {
        let agents = [Self.row("a")]
        let pins = [Self.pin("local|demo|a")]
        #expect(!presentation(agents, pins: nil).rows.map(\.id).contains("group-pinned"))
        #expect(!presentation(agents, pins: []).rows.map(\.id).contains("group-pinned"))
        #expect(!presentation(agents, pins: pins, query: "a").rows.map(\.id).contains("group-pinned"))
        let view = AgentSavedView(name: "Mine")
        #expect(!presentation(agents, pins: pins, view: view).rows.map(\.id).contains("group-pinned"))
    }

    @Test func scrollingToAPinnedAgentGoesToItsPinnedRow() {
        let agents = [Self.row("w1"), Self.row("w2"), Self.row("w3")]
        let p = presentation(agents, pins: [Self.pin("local|demo|w3")])
        // First selectable row: scroll to the very top (the Pinned header stays in view).
        #expect(AgentListScrollTarget.id(forSelecting: "w3", in: p.rows) == "group-pinned")
    }

    // MARK: ⋯ menu

    @Test func theMenuOffersPinOrUnpinOnlyWhenTheDashboardHasPins() {
        var agent = Self.row("a")
        #expect(!RowButtons.menuItems(for: agent).contains { $0.button == .pin || $0.button == .unpin })
        agent.pinStatus = .unpinned
        #expect(RowButtons.menuItems(for: agent).last?.button == .pin)
        agent.pinStatus = .pinned
        #expect(RowButtons.menuItems(for: agent).last?.button == .unpin)
        agent.pinStatus = .unpinnedFull
        #expect(RowButtons.menuItems(for: agent).last?.disabledReason == AgentPins.limitMessage)
        var sleeping = Self.row("s", section: .sleeping)
        sleeping.pinStatus = .unpinned
        #expect(RowButtons.available(for: sleeping).contains { $0.button == .moreActions })   // a sleeping row pins from ⋯ too
        #expect(RowButtons.isPressable(.pin, on: sleeping))
    }

    // MARK: the wire

    @Test func payloadPinsAreReadAndAMissingKeyMeansNoFeature() throws {
        let feed = #"{"broken": false, "warming": false, "ageSec": 1, "refreshIntervalSec": 5}"#
        let feeds = #""feeds": {"hookCache": \#(feed), "herdr": \#(feed), "paneScreen": \#(feed), "board": \#(feed)}"#
        let with = #"{"serverTimeTs": 1, \#(feeds), "pins": [{"key": "local|demo|a", "name": "a", "machine": "local", "project": "demo", "pinnedAt": 5}, {"bad": 1}]}"#
        let snapshot = try StatusSnapshotBuilder.snapshot(fromJSON: Data(with.utf8), fetchedAt: F.now)
        #expect(!snapshot.health.isDown)
        #expect(snapshot.pins?.map(\.key) == ["local|demo|a"])
        #expect(snapshot.replacingAgents([]).pins?.count == 1)
        let without = try StatusSnapshotBuilder.snapshot(fromJSON: Data(#"{"serverTimeTs": 1, \#(feeds)}"#.utf8), fetchedAt: F.now)
        #expect(without.pins == nil)
    }

    private let endpoint = DashboardEndpoint(baseURL: URL(string: "http://127.0.0.1:4799")!)

    @Test func pinPostsActionKeyAndName() throws {
        let request = endpoint.pinsRequest(pinned: true, key: "local|demo|a", name: "a")
        #expect(request.url?.path == "/api/pins" && request.httpMethod == "POST")
        let body = try #require(request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(json == ["action": "pin", "key": "local|demo|a", "name": "a"])
        #expect(request.value(forHTTPHeaderField: "X-AgentBar") == "1")
    }

    @Test func repliesBecomeOutcomes() async {
        func source(_ json: String, _ status: Int) -> DashboardStatusSource {
            DashboardStatusSource(endpoint: endpoint, transport: ScriptedDashboardTransport { _ in .body(Data(json.utf8), statusCode: status) })
        }
        let ok = #"{"ok": true, "max": 8, "pins": [{"key": "local|demo|a", "name": "a", "machine": "local", "project": "demo", "pinnedAt": 5}]}"#
        #expect(await source(ok, 200).setPinned(true, key: "local|demo|a", name: "a") == .saved([Self.pin("local|demo|a", at: 5)]))
        let limit = #"{"ok": false, "error": "at most 8 pinned agents; unpin one first", "code": "pin-limit", "pins": []}"#
        #expect(await source(limit, 409).setPinned(true, key: "local|demo|a", name: "a")
                == .failed("at most 8 pinned agents; unpin one first", pins: []))
        if case .failed(let reason, nil) = await source("", 404).setPinned(true, key: "local|demo|a", name: "a") {
            #expect(reason.contains("no pins"))
        } else { Issue.record("404 should fail with no list") }
        let down = DashboardStatusSource(endpoint: endpoint, transport: ScriptedDashboardTransport { _ in .fail })
        #expect(await down.setPinned(false, key: "local|demo|a", name: "a") == .failed("Can't reach the status dashboard.", pins: nil))
    }
}

/// The panel's Pin / Unpin: shown at once, put back with a notice when the dashboard refuses.
@MainActor
struct PinPanelTests {
    typealias F = AgentListFixtures

    final class PinFakeSource: AgentStatusSource, @unchecked Sendable {
        struct Call: Equatable { let pinned: Bool; let key: String; let name: String }
        let updates = AsyncStream<StatusSnapshot> { _ in }
        private let lock = NSLock()
        private var log: [Call] = []
        private var reply: PinWriteOutcome = .saved([])
        var calls: [Call] { lock.withLock { log } }
        var outcome: PinWriteOutcome {
            get { lock.withLock { reply } }
            set { lock.withLock { reply = newValue } }
        }

        func focus(paneId: String) async -> FocusResult { .success }
        func paneScreen(paneId: String) async -> PaneScreenResult { .failure("unused") }
        func perform(_ kind: SessionActionKind, rowId: String, confirmed: Bool) async -> SessionActionOutcome { .failed("unused") }
        func answer(paneId: String, choice: AnswerChoice, question: QuestionIdentity) async -> AnswerResult { .failed("unused") }
        func setPinned(_ pinned: Bool, key: String, name: String) async -> PinWriteOutcome {
            lock.withLock { log.append(Call(pinned: pinned, key: key, name: name)) }
            return outcome
        }
    }

    private func makeModel(_ name: String, source: PinFakeSource) -> AgentPanelModel {
        let defaults = makeScratchDefaults(name)
        let model = AgentPanelModel(store: FrecencyStore(defaults: defaults), triageStore: TriageStore(defaults: defaults), now: { F.now })
        model.statusSource = source
        return model
    }

    private func snapshot(pins: [AgentPin]?) -> StatusSnapshot {
        var s = F.snapshot([AgentPinsTests.row("a"), AgentPinsTests.row("b")])
        s.pins = pins
        return s
    }

    private func pinnedIDs(_ model: AgentPanelModel) -> [String] {
        model.presentation.rows.compactMap { row in
            if case .agent(let agent, .pinned) = row { return agent.id }
            return nil
        }
    }

    @Test func pinShowsAtOnceAndPostsKeyAndLabel() async {
        let source = PinFakeSource()
        source.outcome = .saved([AgentPinsTests.pin("local|demo|a")])
        let model = makeModel("pin-now", source: source)
        model.receive(snapshot(pins: []))
        _ = model.press(.pin, on: "a")
        #expect(pinnedIDs(model) == ["a"])
        await waitUntil { !source.calls.isEmpty }
        #expect(source.calls == [.init(pinned: true, key: "local|demo|a", name: "a")])
        // The push has not caught up yet: the pin holds.
        model.receive(snapshot(pins: []))
        #expect(pinnedIDs(model) == ["a"])
    }

    @Test func aRefusedPinRollsBackWithANotice() async {
        let source = PinFakeSource()
        source.outcome = .failed("nope", pins: nil)
        let model = makeModel("pin-refused", source: source)
        model.receive(snapshot(pins: []))
        _ = model.press(.pin, on: "a")
        await waitUntil { model.footerNotice != nil }
        #expect(pinnedIDs(model).isEmpty)
        #expect(model.footerNotice != nil)
    }

    @Test func aLimitRefusalShowsTheServersList() async {
        let source = PinFakeSource()
        source.outcome = .failed("at most 8", pins: [AgentPinsTests.pin("local|demo|b")])
        let model = makeModel("pin-limit", source: source)
        model.receive(snapshot(pins: []))
        _ = model.press(.pin, on: "a")
        await waitUntil { model.footerNotice != nil }
        #expect(pinnedIDs(model) == ["b"])
    }

    @Test func unpinFromTheNotRunningRowNeedsNoAgent() async {
        let source = PinFakeSource()
        let model = makeModel("unpin-gone", source: source)
        model.receive(snapshot(pins: [AgentPinsTests.pin("oracle|demo|gone")]))
        #expect(model.presentation.rows.map(\.id).contains("pinned-oracle|demo|gone"))
        model.setPinned(false, key: "oracle|demo|gone", name: "gone")
        #expect(!model.presentation.rows.map(\.id).contains("pinned-oracle|demo|gone"))
        await waitUntil { !source.calls.isEmpty }
        #expect(source.calls == [.init(pinned: false, key: "oracle|demo|gone", name: "gone")])
    }

    @Test func anOlderDashboardWithoutPinsShowsNoPinItems() {
        let model = makeModel("pin-none", source: PinFakeSource())
        model.receive(snapshot(pins: nil))
        #expect(model.presentation.agents.allSatisfy { $0.pinStatus == .unavailable })
        #expect(model.press(.pin, on: "a") == nil)
    }
}
