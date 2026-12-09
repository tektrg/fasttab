import Foundation
import Testing
@testable import AgentBar

/// A scripted Parklet → chief source: each call answers with what the test set.
private final class FakeParkletChiefsSource: ParkletChiefsSource, @unchecked Sendable {
    var load: Result<ParkletChiefsState, ParkletChiefsFailure> = .failure(.unreachable)
    var saveReply: (([ParkletChiefMapping]) -> Result<[ParkletChiefMapping], ParkletChiefsFailure>) = { .success($0) }
    var testReply: Result<Void, ParkletChiefsFailure> = .success(())
    private(set) var savedBodies: [[ParkletChiefMapping]] = []
    private(set) var testedTags: [String] = []
    var resendReply: Result<ParkletResendOutcome, ParkletChiefsFailure> = .success(.init(state: .delivered, error: nil))
    private(set) var resent: [String] = []

    func parkletChiefs() async -> Result<ParkletChiefsState, ParkletChiefsFailure> { load }
    func saveParkletChiefs(_ mappings: [ParkletChiefMapping]) async -> Result<[ParkletChiefMapping], ParkletChiefsFailure> {
        savedBodies.append(mappings)
        return saveReply(mappings)
    }
    func testParkletChief(tag: String) async -> Result<Void, ParkletChiefsFailure> {
        testedTags.append(tag)
        return testReply
    }
    func resendParkletNote(itemId: String, tag: String) async -> Result<ParkletResendOutcome, ParkletChiefsFailure> {
        resent.append("\(itemId)|\(tag)")
        return resendReply
    }
}

private let aptus = ParkletChiefMapping(tag: "project/aptusfit", chief: "aptus-chief", repo: "/r/AptusFit", enabled: true)
private let fastTab = ParkletChiefMapping(tag: "project/fasttab", chief: "fasttab-chief", repo: "/r/command-bar-macos", enabled: false)
private let worker = ParkletChiefMapping(tag: "project/jevdump", session: "zz-worker", project: "jevdump", enabled: true)
private let loadedState = ParkletChiefsState(
    mappings: [aptus, worker], suggestions: [fastTab],
    chiefs: [.init(name: "aptus-chief", repo: "/r/AptusFit"), .init(name: "fasttab-chief", repo: "/r/command-bar-macos")],
    sessions: [.init(name: "aptus-chief", project: "aptusfit", machines: ["local", "oracle"])],
    targets: ["project/jevdump": .init(running: false)],
    recent: [], parkletReady: true, parkletProblem: nil)

@MainActor
@Suite struct ParkletChiefsModelTests {
    private func loadedModel(_ source: FakeParkletChiefsSource = FakeParkletChiefsSource()) async -> (ParkletChiefsModel, FakeParkletChiefsSource) {
        source.load = .success(loadedState)
        let model = ParkletChiefsModel(source: source)
        await model.reload()
        return (model, source)
    }

    @Test func unreachableDashboardShowsNotRunning() async {
        let model = ParkletChiefsModel(source: FakeParkletChiefsSource())
        await model.reload()
        #expect(model.phase == .unreachable)
    }

    @Test func defaultSourceIsUnreachable() async {
        struct Bare: ParkletChiefsSource {}
        let model = ParkletChiefsModel(source: Bare())
        await model.reload()
        #expect(model.phase == .unreachable)
    }

    @Test func loadFillsRowsAndSuggestions() async {
        let (model, _) = await loadedModel()
        #expect(model.phase == .loaded)
        #expect(model.rows.map(\.mapping) == [aptus, worker])
        #expect(model.suggestions == [fastTab])
        #expect(!model.isDirty)
    }

    @Test func tagValidation() {
        func error(_ tag: String, chief: String = "c", among extra: [ParkletChiefMapping] = []) -> String? {
            let m = ParkletChiefMapping(tag: tag, session: chief, project: "p", enabled: true)
            return ParkletChiefsModel.validationError(for: m, among: [m] + extra)
        }
        #expect(error("project/aptus") == nil)
        // 2026-12-09: any Parklet tag maps; the dashboard normalizes it the way Parklet stores tags.
        #expect(error("aptus") == nil)
        #expect(error("ideas") == nil)
        #expect(error("Reading / AI") == nil)
        #expect(error("") == "Add a tag.")
        #expect(error("   ") == "Add a tag.")
        #expect(error(" / ") == "Add a tag.")
        #expect(error(String(repeating: "a", count: 101)) == "Tag is too long (at most 100 characters).")
        #expect(error("Ideas", among: [ParkletChiefMapping(tag: " ideas ", session: "x", project: "p", enabled: true)]) == "This tag is already mapped.")
        #expect(!(error("") ?? "").contains("project/"))
        #expect(error("project/aptus", chief: "") != nil)
        #expect(error("project/aptus", among: [ParkletChiefMapping(tag: "project/aptus", chief: "x", repo: "", enabled: true)]) != nil)
        let unpicked = ParkletChiefMapping(tag: "project/x", target: nil, enabled: true)
        #expect(ParkletChiefsModel.validationError(for: unpicked, among: [unpicked]) == "Pick a session.")
    }

    @Test func pickerOffersSessionsThenLegacyChiefs() async {
        let (model, _) = await loadedModel()
        #expect(model.targetOptions.map(\.label) == ["aptus-chief — aptusfit", "aptus-chief (chief inbox)", "fasttab-chief (chief inbox)"])
    }

    @Test func savedSessionTargetNotRunningIsFlagged() async {
        let (model, _) = await loadedModel()
        #expect(model.targetRunning(model.rows[0]) == nil)  // legacy chief: not applicable
        #expect(model.targetRunning(model.rows[1]) == false)
    }

    @Test func addMappingStartsInvalidUntilFilledIn() async {
        let (model, _) = await loadedModel()
        model.addMapping()
        #expect(model.isDirty)
        #expect(!model.canSave)
        let id = model.rows[2].id
        model.rows[2].mapping.tag = "project/new"
        model.setTarget(model.sessions[0].target, for: id)
        #expect(model.rows[2].mapping.target == .session(name: "aptus-chief", project: "aptusfit"))
        #expect(model.canSave)
    }

    @Test func addFromSuggestionEnablesItAndHidesTheSuggestion() async {
        let (model, _) = await loadedModel()
        model.add(suggestion: fastTab)
        var expected = fastTab
        expected.enabled = true
        #expect(model.rows.map(\.mapping) == [aptus, worker, expected])
        #expect(model.suggestions.isEmpty)
        #expect(model.canSave)
    }

    @Test func saveSuccessSendsWholeListAndClearsDirty() async {
        let (model, source) = await loadedModel()
        model.add(suggestion: fastTab)
        await model.save()
        #expect(source.savedBodies.count == 1)
        #expect(source.savedBodies[0].count == 3)
        #expect(model.saveStatus == .saved)
        #expect(!model.isDirty)
    }

    @Test func save400ShowsDashboardErrorAndKeepsDraft() async {
        let source = FakeParkletChiefsSource()
        source.saveReply = { _ in .failure(.message("unknown chief: ghost")) }
        let (model, _) = await loadedModel(source)
        model.add(suggestion: fastTab)
        await model.save()
        #expect(model.saveStatus == .failed("unknown chief: ghost"))
        #expect(model.isDirty)
        #expect(model.rows.count == 3)
        model.rows[2].mapping.enabled = false
        #expect(model.saveStatus == .idle)
    }

    @Test func testButtonShowsResultInline() async {
        let source = FakeParkletChiefsSource()
        let (model, _) = await loadedModel(source)
        #expect(model.canTest(model.rows[0]))
        await model.test(tag: aptus.tag)
        #expect(model.testResults[aptus.tag] == .passed)
        source.testReply = .failure(.message("chief inbox missing"))
        await model.test(tag: aptus.tag)
        #expect(model.testResults[aptus.tag] == .failed("chief inbox missing"))
        #expect(source.testedTags == [aptus.tag, aptus.tag])
    }

    private static let skipped = ParkletChiefDelivery(itemId: "i9", tag: "project/zz-test", chief: "-", project: nil,
                                                      state: .skipped, at: 1, error: "no mapping", woke: false)

    /// 2026-12-09: every unmapped tag leaves a skipped row; they sit in their own group so a flood of
    /// them never pushes a delivery out of Recent.
    @Test func skippedRowsAreGroupedApartFromDeliveries() async {
        let source = FakeParkletChiefsSource()
        func row(_ i: Int, _ state: ParkletChiefDelivery.State) -> ParkletChiefDelivery {
            ParkletChiefDelivery(itemId: "i\(i)", tag: "t\(i)", chief: "-", project: nil, state: state,
                                 at: Double(100 - i), error: nil, woke: false)
        }
        var state = loadedState
        state.recent = (0..<25).map { row($0, .skipped) } + [row(30, .delivered), row(31, .failed), row(32, .queued)]
        source.load = .success(state)
        let model = ParkletChiefsModel(source: source)
        await model.reload()
        #expect(model.recent.map(\.state) == [.delivered, .failed, .queued])
        #expect(model.skippedRecent.count == ParkletChiefsModel.recentLimit)
        #expect(model.skippedRecent.first?.tag == "t0")
        #expect(model.skippedRecent.allSatisfy { $0.state == .skipped })
    }

    @Test func sendOnlyOnSkippedRows() async {
        let (model, _) = await loadedModel()
        #expect(model.canResend(Self.skipped))
        var delivered = Self.skipped
        delivered.state = .delivered
        #expect(!model.canResend(delivered))
    }

    @Test func sendShowsDashboardErrorInline() async {
        let source = FakeParkletChiefsSource()
        source.resendReply = .failure(.message("no mapping for project/zz-test: map it to a session first"))
        let (model, _) = await loadedModel(source)
        await model.resend(Self.skipped)
        #expect(model.resendResults[Self.skipped.resendKey] == .failed("no mapping for project/zz-test: map it to a session first"))
        #expect(model.canResend(Self.skipped))
        #expect(source.resent == ["i9|project/zz-test"])
    }

    @Test func sendSuccessReportsStateAndReloads() async {
        let source = FakeParkletChiefsSource()
        let (model, _) = await loadedModel(source)
        await model.resend(Self.skipped)
        #expect(model.resendResults[Self.skipped.resendKey] == .done("Sent."))
        source.resendReply = .success(.init(state: .queued, error: "target not running"))
        await model.resend(Self.skipped)
        #expect(model.resendResults[Self.skipped.resendKey] == .done("Queued: target not running"))
    }

    @Test func sendIsSingleFlight() async {
        let source = FakeParkletChiefsSource()
        let (model, _) = await loadedModel(source)
        async let a: Void = model.resend(Self.skipped)
        async let b: Void = model.resend(Self.skipped)
        _ = await (a, b)
        #expect(source.resent.count == 1)
    }

    @Test func unsavedRowCannotBeTested() async {
        let (model, _) = await loadedModel()
        model.add(suggestion: fastTab)
        #expect(!model.canTest(model.rows[2]))
    }
}

@Suite struct ParkletChiefsDashboardTests {
    private func source(_ transport: ScriptedDashboardTransport) -> DashboardStatusSource {
        DashboardStatusSource(endpoint: DashboardEndpoint(baseURL: URL(string: "http://127.0.0.1:4711")!), transport: transport)
    }

    @Test func decodesTheGetReply() async throws {
        let json = """
        {"ok": true,
         "mappings": [{"tag": "project/aptusfit", "chief": "aptus-chief", "repo": "/r/AptusFit", "enabled": true}],
         "suggestions": [{"tag": "project/fasttab", "chief": "fasttab-chief", "repo": "/r/cbm", "enabled": false}],
         "chiefs": [{"name": "aptus-chief", "repo": "/r/AptusFit"}],
         "recent": [{"itemId": "i1", "tag": "project/aptusfit", "chief": "aptus-chief", "state": "failed",
                     "at": 1764547200.5, "error": "inbox missing", "woke": false},
                    {"itemId": "i2", "tag": "project/parklet", "chief": "-", "state": "skipped",
                     "at": 1764547100, "error": "no mapping for project/parklet", "woke": false}],
         "parkletReady": false, "parkletProblem": "AI access is off"}
        """
        let transport = ScriptedDashboardTransport { _ in .body(Data(json.utf8)) }
        let state = try await source(transport).parkletChiefs().get()
        #expect(state.mappings == [aptus])
        #expect(state.suggestions.first?.enabled == false)
        #expect(state.chiefs == [.init(name: "aptus-chief", repo: "/r/AptusFit")])
        #expect(state.recent.first?.state == .failed)
        #expect(state.recent.first?.error == "inbox missing")
        #expect(state.recent.last?.state == .skipped)
        #expect(state.recent.first?.date == Date(timeIntervalSince1970: 1764547200.5))
        #expect(state.parkletReady == false)
        #expect(state.parkletProblem == "AI access is off")
        #expect(transport.requests.first?.url?.path == "/api/parklet-chiefs")
        #expect(transport.requests.first?.value(forHTTPHeaderField: "X-AgentBar") == "1")
    }

    /// A state this build doesn't know (added by a newer dashboard) must never blank the screen.
    @Test func unknownDeliveryStateDecodesAsUnknown() throws {
        let json = #"{"itemId": "i3", "tag": "project/x", "chief": "c", "state": "some-future-state", "at": 1, "woke": false}"#
        let delivery = try JSONDecoder().decode(ParkletChiefDelivery.self, from: Data(json.utf8))
        #expect(delivery.state == .unknown)
        #expect(ParkletChiefDelivery.State.skipped.rawValue == "skipped")
    }

    @Test func putSendsMappingsAndReads400Error() async throws {
        let transport = ScriptedDashboardTransport { _ in
            .body(Data(#"{"ok": false, "error": "tag must start with project/"}"#.utf8), statusCode: 400)
        }
        let result = await source(transport).saveParkletChiefs([aptus])
        #expect(result == .failure(.message("tag must start with project/")))
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "PUT")
        let body = try JSONDecoder().decode([String: [ParkletChiefMapping]].self, from: try #require(request.httpBody))
        #expect(body["mappings"] == [aptus])
    }

    @Test func putSuccessReturnsSavedMappings() async {
        let transport = ScriptedDashboardTransport { _ in
            .body(Data(#"{"ok": true, "mappings": [{"tag": "project/aptusfit", "chief": "aptus-chief", "repo": "/r/AptusFit", "enabled": true}]}"#.utf8))
        }
        #expect(await source(transport).saveParkletChiefs([aptus]) == .success([aptus]))
    }

    @Test func testPostsTagAndReadsResult() async throws {
        let transport = ScriptedDashboardTransport { _ in .body(Data(#"{"ok": false, "error": "no chief"}"#.utf8)) }
        let result = await source(transport).testParkletChief(tag: "project/aptusfit")
        guard case .failure(.message("no chief")) = result else { Issue.record("got \(result)"); return }
        let request = try #require(transport.requests.first)
        #expect(request.url?.path == "/api/parklet-chiefs/test")
        #expect(request.httpMethod == "POST")
        let body = try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody))
        #expect(body["tag"] == "project/aptusfit")

        let ok = ScriptedDashboardTransport { _ in .body(Data(#"{"ok": true, "error": null}"#.utf8)) }
        guard case .success = await source(ok).testParkletChief(tag: "project/aptusfit") else { Issue.record("expected ok"); return }
    }

    @Test func resendPostsItemAndTag() async throws {
        let transport = ScriptedDashboardTransport { _ in
            .body(Data(#"{"ok": false, "state": "skipped", "error": "no mapping for project/zz-test"}"#.utf8))
        }
        let result = await source(transport).resendParkletNote(itemId: "i9", tag: "project/zz-test")
        #expect(result == .failure(.message("no mapping for project/zz-test")))
        let request = try #require(transport.requests.first)
        #expect(request.url?.path == "/api/parklet-chiefs/resend")
        #expect(request.httpMethod == "POST")
        let body = try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody))
        #expect(body == ["itemId": "i9", "tag": "project/zz-test"])

        let ok = ScriptedDashboardTransport { _ in .body(Data(#"{"ok": true, "state": "queued", "error": "target not running"}"#.utf8)) }
        #expect(await source(ok).resendParkletNote(itemId: "i9", tag: "project/zz-test")
                == .success(.init(state: .queued, error: "target not running")))
    }

    @Test func sessionMappingWireShape() throws {
        let data = try JSONEncoder().encode(worker)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: AnyHashable])
        #expect(object == ["tag": "project/jevdump", "session": "zz-worker", "project": "jevdump", "enabled": true])
        let legacy = try #require(try JSONSerialization.jsonObject(with: try JSONEncoder().encode(aptus)) as? [String: AnyHashable])
        #expect(legacy == ["tag": "project/aptusfit", "chief": "aptus-chief", "repo": "/r/AptusFit", "enabled": true])
        #expect(try JSONDecoder().decode(ParkletChiefMapping.self, from: data) == worker)
    }

    @Test func decodesSessionsTargetsAndRecentProject() async throws {
        let json = """
        {"ok": true, "mappings": [{"tag": "project/jevdump", "session": "zz-worker", "project": "jevdump", "enabled": true}],
         "sessions": [{"name": "zz-worker", "project": "jevdump", "machines": ["oracle"]}],
         "targets": {"project/jevdump": {"running": false}},
         "recent": [{"itemId": "i1", "tag": "project/jevdump", "chief": "zz-worker", "project": "jevdump",
                     "state": "queued", "at": 1, "error": "target not running", "woke": false}],
         "parkletReady": true}
        """
        let state = try await source(ScriptedDashboardTransport { _ in .body(Data(json.utf8)) }).parkletChiefs().get()
        #expect(state.mappings == [worker])
        #expect(state.sessions == [.init(name: "zz-worker", project: "jevdump", machines: ["oracle"])])
        #expect(state.targets["project/jevdump"] == .init(running: false))
        #expect(state.recent.first?.project == "jevdump")
        #expect(state.recent.first?.error == "target not running")
    }

    @Test func connectionFailureIsUnreachable() async {
        let transport = ScriptedDashboardTransport { _ in .fail }
        guard case .failure(.unreachable) = await source(transport).parkletChiefs() else { Issue.record("expected unreachable"); return }
    }
}
