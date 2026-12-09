import Foundation

/// State behind Settings › Parklet → Chiefs. The screen edits a local draft of the mapping list and
/// saves it whole with an explicit Save (tags are typed, so save-on-keystroke would send half tags).
/// `phase` is the one owner of "can we show anything"; `saveStatus` and `testResults` own the two actions.
@MainActor
final class ParkletChiefsModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        /// The dashboard didn't answer at all: the screen shows "Dashboard not running".
        case unreachable
        /// It answered, but not usably (too old, unreadable): shown verbatim.
        case failed(String)
        case loaded
    }

    enum SaveStatus: Equatable {
        case idle
        case saving
        case saved
        /// Usually the dashboard's 400 text.
        case failed(String)
    }

    enum TestStatus: Equatable {
        case running
        case passed
        case failed(String)
    }

    enum ResendStatus: Equatable {
        case running
        /// The dashboard took it; the text says where the note is now.
        case done(String)
        /// Nothing was sent (no mapping, unreachable…): shown inline, Send stays available.
        case failed(String)
    }

    /// A draft row. `id` is local so a row keeps its identity while its tag is being typed.
    struct Row: Identifiable, Equatable {
        let id: UUID
        var mapping: ParkletChiefMapping

        init(id: UUID = UUID(), _ mapping: ParkletChiefMapping) {
            self.id = id
            self.mapping = mapping
        }
    }

    static let recentLimit = 20

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var saveStatus: SaveStatus = .idle
    /// Keyed by tag; only saved tags can be tested.
    @Published private(set) var testResults: [String: TestStatus] = [:]
    /// Send on a skipped Recent row, keyed by `ParkletChiefDelivery.resendKey`.
    @Published private(set) var resendResults: [String: ResendStatus] = [:]
    @Published var rows: [Row] = [] {
        didSet { if saveStatus != .saving, rows != oldValue { saveStatus = .idle } }
    }
    @Published private(set) var server = ParkletChiefsState()
    /// What the dashboard last confirmed as saved.
    @Published private(set) var saved: [ParkletChiefMapping] = []

    private let source: ParkletChiefsSource

    init(source: ParkletChiefsSource) {
        self.source = source
    }

    // MARK: - Load

    func reload() async {
        if phase != .loaded { phase = .loading }
        switch await source.parkletChiefs() {
        case .success(let state):
            server = state
            saved = state.mappings
            rows = state.mappings.map { Row($0) }
            saveStatus = .idle
            phase = .loaded
        case .failure(.unreachable):
            phase = .unreachable
        case .failure(.message(let text)):
            phase = .failed(text)
        }
    }

    // MARK: - Derived

    var chiefs: [ParkletChiefOption] { server.chiefs }
    var sessions: [ParkletSessionOption] { server.sessions }

    /// false = saved session mapping whose target isn't running (notes wait); nil = unknown / not applicable.
    func targetRunning(_ row: Row) -> Bool? {
        guard saved.contains(row.mapping), case .session? = row.mapping.target else { return nil }
        return server.targets[row.mapping.tag]?.running
    }

    /// Every target the picker offers: live sessions, then legacy chiefs.
    var targetOptions: [ParkletChiefMapping.Target] {
        sessions.map(\.target) + chiefs.map { .chief(name: $0.name, repo: $0.repo) }
    }
    /// Deliveries (delivered / queued / failed), newest first. Skipped rows are kept apart
    /// (`skippedRecent`) so a flood of unmapped tags never pushes a delivery out.
    var recent: [ParkletChiefDelivery] { Array(server.recent.filter { $0.state != .skipped }.prefix(Self.recentLimit)) }
    /// Notes whose tag had no (enabled) mapping, newest first; shown collapsed as "Skipped (N)".
    var skippedRecent: [ParkletChiefDelivery] { Array(server.recent.filter { $0.state == .skipped }.prefix(Self.recentLimit)) }
    var parkletReady: Bool { server.parkletReady }
    var parkletProblem: String? { server.parkletProblem }

    /// Suggestions whose tag isn't already a row.
    var suggestions: [ParkletChiefMapping] {
        let taken = Set(rows.map { $0.mapping.tag })
        return server.suggestions.filter { !taken.contains($0.tag) }
    }

    var isDirty: Bool { rows.map(\.mapping) != saved }

    var canSave: Bool { isDirty && saveStatus != .saving && rows.allSatisfy { validationError(for: $0) == nil } }

    /// The same rules the dashboard enforces, so most mistakes show before Save.
    func validationError(for row: Row) -> String? {
        Self.validationError(for: row.mapping, among: rows.map(\.mapping))
    }

    nonisolated static func validationError(for mapping: ParkletChiefMapping, among all: [ParkletChiefMapping]) -> String? {
        let key = ParkletChiefMapping.tagKey(mapping.tag)
        guard !key.isEmpty else { return "Add a tag." }
        let max = ParkletChiefMapping.tagMaxLength
        guard key.count <= max else { return "Tag is too long (at most \(max) characters)." }
        guard all.filter({ ParkletChiefMapping.tagKey($0.tag) == key }).count == 1 else { return "This tag is already mapped." }
        guard let target = mapping.target, !target.name.isEmpty else { return "Pick a session." }
        if case .session(_, let project) = target, project.isEmpty { return "Pick a session." }
        return nil
    }

    // MARK: - Edit

    func addMapping() {
        rows.append(Row(ParkletChiefMapping(tag: "", target: nil, enabled: true)))
    }

    /// One-click Add from a suggestion: it arrives disabled, the click means "turn it on".
    func add(suggestion: ParkletChiefMapping) {
        guard !rows.contains(where: { $0.mapping.tag == suggestion.tag }) else { return }
        var mapping = suggestion
        mapping.enabled = true
        rows.append(Row(mapping))
    }

    func delete(_ id: Row.ID) {
        rows.removeAll { $0.id == id }
    }

    func setTarget(_ target: ParkletChiefMapping.Target?, for id: Row.ID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].mapping.target = target
    }

    func revert() {
        rows = saved.map { Row($0) }
    }

    // MARK: - Save

    func save() async {
        guard canSave else { return }
        saveStatus = .saving
        let draft = rows
        switch await source.saveParkletChiefs(draft.map(\.mapping)) {
        case .success(let confirmed):
            saved = confirmed
            server.mappings = confirmed
            // Keep row ids when the dashboard echoed the draft back unchanged.
            if confirmed != draft.map(\.mapping) { rows = confirmed.map { Row($0) } }
            saveStatus = .saved
        case .failure(let failure):
            saveStatus = .failed(failure == .unreachable ? "Dashboard not running — nothing was saved." : failure.text)
        }
    }

    // MARK: - Test

    func canTest(_ row: Row) -> Bool {
        saved.contains(row.mapping) && testResults[row.mapping.tag] != .running
    }

    func test(tag: String) async {
        guard testResults[tag] != .running else { return }
        testResults[tag] = .running
        switch await source.testParkletChief(tag: tag) {
        case .success: testResults[tag] = .passed
        case .failure(let failure): testResults[tag] = .failed(failure.text)
        }
    }

    // MARK: - Send a skipped note

    func canResend(_ delivery: ParkletChiefDelivery) -> Bool {
        delivery.state == .skipped && resendResults[delivery.resendKey] != .running
    }

    /// Single-flight per note: a second press while one is in flight does nothing.
    func resend(_ delivery: ParkletChiefDelivery) async {
        let key = delivery.resendKey
        guard resendResults[key] != .running else { return }
        resendResults[key] = .running
        switch await source.resendParkletNote(itemId: delivery.itemId, tag: delivery.tag) {
        case .success(let outcome):
            resendResults[key] = .done(outcome.summary)
            if let state = try? await source.parkletChiefs().get() { server.recent = state.recent }
        case .failure(let failure):
            resendResults[key] = .failed(failure.text)
        }
    }
}
