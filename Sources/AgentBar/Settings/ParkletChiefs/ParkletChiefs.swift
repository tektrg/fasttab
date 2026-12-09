import Foundation

/// One "Parklet note tagged `<tag>` → that session" rule; any Parklet tag (e.g. `project/parklet`, `ideas`). The dashboard owns the store
/// (`~/.config/agent-dashboard/parklet-chiefs.json`); Agent Bar only reads and saves it over HTTP.
/// Wire shapes: session `{tag, session, project, enabled}`; legacy chief `{tag, chief, repo, enabled}`.
struct ParkletChiefMapping: Codable, Equatable, Sendable {
    /// The dashboard's limit on a normalized tag.
    static let tagMaxLength = 100

    /// Light twin of Parklet's tag normalizing, enough to spot duplicates before Save: segments
    /// trimmed, empty ones dropped, lowercased. The dashboard does the full fold and echoes it back.
    static func tagKey(_ tag: String) -> String {
        tag.split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
    }

    /// Where the note goes. `session` = any agent session, followed BY NAME + project (checkout folder name,
    /// lowercased) so a restarted session with the same name still receives. `chief` = a formal chief's
    /// repo inbox (2026-12-01 mappings, kept working).
    enum Target: Equatable, Hashable, Sendable {
        case session(name: String, project: String)
        case chief(name: String, repo: String)

        var name: String {
            switch self {
            case .session(let name, _), .chief(let name, _): name
            }
        }

        /// A stable picker tag.
        var key: String {
            switch self {
            case .session(let name, let project): "s|\(project)|\(name)"
            case .chief(let name, let repo): "c|\(repo)|\(name)"
            }
        }

        var label: String {
            switch self {
            case .session(let name, let project): "\(name) — \(project)"
            case .chief(let name, _): "\(name) (chief inbox)"
            }
        }
    }

    var tag: String
    /// nil only while a new row is being filled in.
    var target: Target?
    var enabled: Bool

    init(tag: String, target: Target?, enabled: Bool) {
        self.tag = tag
        self.target = target
        self.enabled = enabled
    }

    init(tag: String, session: String, project: String, enabled: Bool) {
        self.init(tag: tag, target: .session(name: session, project: project), enabled: enabled)
    }

    init(tag: String, chief: String, repo: String, enabled: Bool) {
        self.init(tag: tag, target: .chief(name: chief, repo: repo), enabled: enabled)
    }

    private enum Keys: String, CodingKey { case tag, enabled, session, project, chief, repo }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        tag = try c.decode(String.self, forKey: .tag)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        if let session = try c.decodeIfPresent(String.self, forKey: .session) {
            target = .session(name: session, project: try c.decodeIfPresent(String.self, forKey: .project) ?? "")
        } else if let chief = try c.decodeIfPresent(String.self, forKey: .chief) {
            target = .chief(name: chief, repo: try c.decodeIfPresent(String.self, forKey: .repo) ?? "")
        } else {
            target = nil
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(tag, forKey: .tag)
        try c.encode(enabled, forKey: .enabled)
        switch target {
        case .session(let name, let project)?:
            try c.encode(name, forKey: .session)
            try c.encode(project, forKey: .project)
        case .chief(let name, let repo)?:
            try c.encode(name, forKey: .chief)
            try c.encode(repo, forKey: .repo)
        case nil:
            break
        }
    }
}

/// A legacy chief the picker can offer (`chiefs` in `GET /api/parklet-chiefs`).
struct ParkletChiefOption: Codable, Equatable, Sendable, Identifiable {
    var name: String
    var repo: String
    var id: String { name }
}

/// A live session the picker can offer (`sessions`: every agent row Agent Bar shows, once per name + project).
struct ParkletSessionOption: Codable, Equatable, Sendable, Identifiable {
    var name: String
    var project: String
    var machines: [String]
    var id: String { "\(project)|\(name)" }
    var target: ParkletChiefMapping.Target { .session(name: name, project: project) }
}

/// Is a saved session mapping's target running right now (`targets[tag]`)?
struct ParkletTargetStatus: Codable, Equatable, Sendable {
    var running: Bool
}

/// One past delivery attempt (`recent`, newest first: at most 20 deliveries plus at most 20 skipped).
struct ParkletChiefDelivery: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        /// `skipped`: no (enabled) mapping for the tag when the note arrived; `error` says why.
        case delivered, queued, failed, skipped
        /// Any state a newer dashboard sends that this build doesn't know. Never throws, so a new
        /// server state can't fail the whole `GET /api/parklet-chiefs` decode and blank the screen.
        case unknown

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = State(rawValue: raw) ?? .unknown
        }
    }

    var itemId: String
    var tag: String
    /// The target's name (session or chief).
    var chief: String
    /// Session deliveries only.
    var project: String?
    var state: State
    /// Seconds since 1970.
    var at: Double
    var error: String?
    var woke: Bool

    var date: Date { Date(timeIntervalSince1970: at) }
    /// The dashboard's dedupe key; keys the Send button's inline result.
    var resendKey: String { "\(itemId)|\(tag)" }
}

/// `POST /api/parklet-chiefs/resend` when it went through (`ok: true`): where the note is now
/// (`delivered`, `queued` with a reason, `failed`, or a no-op's current state).
struct ParkletResendOutcome: Decodable, Equatable, Sendable {
    var state: ParkletChiefDelivery.State?
    var error: String?

    /// One short line for the row.
    var summary: String {
        switch state {
        case .delivered?: "Sent."
        case .queued?: "Queued: \(error ?? "waiting")"
        case .failed?: "Failed: \(error ?? "unknown reason")"
        case .skipped?: "Still skipped: \(error ?? "no mapping")"
        case .unknown?, nil: error ?? "Done."
        }
    }
}

/// `GET /api/parklet-chiefs` (200).
struct ParkletChiefsState: Decodable, Equatable, Sendable {
    var mappings: [ParkletChiefMapping]
    var suggestions: [ParkletChiefMapping]
    var chiefs: [ParkletChiefOption]
    var sessions: [ParkletSessionOption]
    /// Keyed by tag, session mappings only.
    var targets: [String: ParkletTargetStatus]
    var recent: [ParkletChiefDelivery]
    var parkletReady: Bool
    var parkletProblem: String?

    init(mappings: [ParkletChiefMapping] = [], suggestions: [ParkletChiefMapping] = [],
         chiefs: [ParkletChiefOption] = [], sessions: [ParkletSessionOption] = [],
         targets: [String: ParkletTargetStatus] = [:], recent: [ParkletChiefDelivery] = [],
         parkletReady: Bool = true, parkletProblem: String? = nil) {
        self.mappings = mappings
        self.suggestions = suggestions
        self.chiefs = chiefs
        self.sessions = sessions
        self.targets = targets
        self.recent = recent
        self.parkletReady = parkletReady
        self.parkletProblem = parkletProblem
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mappings = try c.decodeIfPresent([ParkletChiefMapping].self, forKey: .mappings) ?? []
        suggestions = try c.decodeIfPresent([ParkletChiefMapping].self, forKey: .suggestions) ?? []
        chiefs = try c.decodeIfPresent([ParkletChiefOption].self, forKey: .chiefs) ?? []
        sessions = try c.decodeIfPresent([ParkletSessionOption].self, forKey: .sessions) ?? []
        targets = try c.decodeIfPresent([String: ParkletTargetStatus].self, forKey: .targets) ?? [:]
        recent = try c.decodeIfPresent([ParkletChiefDelivery].self, forKey: .recent) ?? []
        parkletReady = try c.decodeIfPresent(Bool.self, forKey: .parkletReady) ?? false
        parkletProblem = try c.decodeIfPresent(String.self, forKey: .parkletProblem)
    }

    private enum CodingKeys: String, CodingKey {
        case mappings, suggestions, chiefs, sessions, targets, recent, parkletReady, parkletProblem
    }
}

/// Why a Parklet → chief call failed. `unreachable` gets its own screen ("Dashboard not running").
enum ParkletChiefsFailure: Error, Equatable, Sendable {
    case unreachable
    /// The dashboard's own words (a 400 `error`), or a plain-English reason. Shown verbatim.
    case message(String)

    var text: String {
        switch self {
        case .unreachable: "Dashboard not running."
        case .message(let text): text
        }
    }
}

/// The dashboard calls behind Settings › Parklet → Chiefs. `DashboardStatusSource` does them for real;
/// any other source answers "unreachable".
protocol ParkletChiefsSource: Sendable {
    /// `GET /api/parklet-chiefs`.
    func parkletChiefs() async -> Result<ParkletChiefsState, ParkletChiefsFailure>
    /// `PUT /api/parklet-chiefs` — the whole list; returns what the dashboard saved.
    func saveParkletChiefs(_ mappings: [ParkletChiefMapping]) async -> Result<[ParkletChiefMapping], ParkletChiefsFailure>
    /// `POST /api/parklet-chiefs/test` — a harmless test message to that tag's target.
    func testParkletChief(tag: String) async -> Result<Void, ParkletChiefsFailure>
    /// `POST /api/parklet-chiefs/resend {itemId, tag}` — re-deliver one skipped note if its tag is mapped now.
    func resendParkletNote(itemId: String, tag: String) async -> Result<ParkletResendOutcome, ParkletChiefsFailure>
}

extension ParkletChiefsSource {
    func parkletChiefs() async -> Result<ParkletChiefsState, ParkletChiefsFailure> { .failure(.unreachable) }
    func saveParkletChiefs(_ mappings: [ParkletChiefMapping]) async -> Result<[ParkletChiefMapping], ParkletChiefsFailure> {
        .failure(.unreachable)
    }
    func testParkletChief(tag: String) async -> Result<Void, ParkletChiefsFailure> { .failure(.unreachable) }
    func resendParkletNote(itemId: String, tag: String) async -> Result<ParkletResendOutcome, ParkletChiefsFailure> {
        .failure(.unreachable)
    }
}

// MARK: - Dashboard

extension DashboardEndpoint {
    /// `GET /api/parklet-chiefs`.
    var parkletChiefsRequest: URLRequest {
        Self.agentBarRequest(url: baseURL.appendingPathComponent("/api/parklet-chiefs"))
    }

    /// `PUT /api/parklet-chiefs {mappings}`.
    func saveParkletChiefsRequest(_ mappings: [ParkletChiefMapping]) -> URLRequest {
        var request = Self.agentBarRequest(url: baseURL.appendingPathComponent("/api/parklet-chiefs"))
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["mappings": mappings])
        return request
    }

    /// `POST /api/parklet-chiefs/test {tag}`.
    func testParkletChiefRequest(tag: String) -> URLRequest {
        var request = Self.agentBarRequest(url: baseURL.appendingPathComponent("/api/parklet-chiefs/test"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["tag": tag])
        return request
    }

    /// `POST /api/parklet-chiefs/resend {itemId, tag}`.
    func resendParkletNoteRequest(itemId: String, tag: String) -> URLRequest {
        var request = Self.agentBarRequest(url: baseURL.appendingPathComponent("/api/parklet-chiefs/resend"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["itemId": itemId, "tag": tag])
        return request
    }
}

/// The shared reply shape: `ok`, an optional `error`, plus whatever the call returns.
private struct ParkletChiefsReply<Payload: Decodable>: Decodable {
    let ok: Bool?
    let error: String?
    let payload: Payload?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        payload = ok == true ? try Payload(from: decoder) : nil
    }

    private enum Keys: String, CodingKey { case ok, error }
}

private struct SavedMappings: Decodable {
    let mappings: [ParkletChiefMapping]
}

private struct Empty: Decodable {}

extension DashboardStatusSource {
    func parkletChiefs() async -> Result<ParkletChiefsState, ParkletChiefsFailure> {
        await Self.parkletChiefsCall(endpoint.parkletChiefsRequest, transport: transport, as: ParkletChiefsState.self)
    }

    func saveParkletChiefs(_ mappings: [ParkletChiefMapping]) async -> Result<[ParkletChiefMapping], ParkletChiefsFailure> {
        await Self.parkletChiefsCall(endpoint.saveParkletChiefsRequest(mappings), transport: transport, as: SavedMappings.self)
            .map(\.mappings)
    }

    func testParkletChief(tag: String) async -> Result<Void, ParkletChiefsFailure> {
        await Self.parkletChiefsCall(endpoint.testParkletChiefRequest(tag: tag), transport: transport, as: Empty.self)
            .map { _ in () }
    }

    func resendParkletNote(itemId: String, tag: String) async -> Result<ParkletResendOutcome, ParkletChiefsFailure> {
        await Self.parkletChiefsCall(endpoint.resendParkletNoteRequest(itemId: itemId, tag: tag), transport: transport,
                                     as: ParkletResendOutcome.self)
    }

    fileprivate static func parkletChiefsCall<Payload: Decodable>(
        _ request: URLRequest, transport: DashboardTransport, as: Payload.Type
    ) async -> Result<Payload, ParkletChiefsFailure> {
        let body: Data
        let statusCode: Int
        do {
            (body, statusCode) = try await transport.response(for: request)
        } catch {
            return .failure(.unreachable)
        }
        if statusCode == 404 {
            return .failure(.message("This dashboard is too old for Parklet → chief delivery — update it and restart it."))
        }
        guard let reply = try? JSONDecoder().decode(ParkletChiefsReply<Payload>.self, from: body) else {
            return .failure(.message("The dashboard sent a reply Agent Bar can't read (HTTP \(statusCode))."))
        }
        if reply.ok == true, let payload = reply.payload { return .success(payload) }
        return .failure(.message(reply.error ?? "The dashboard refused the change (HTTP \(statusCode))."))
    }
}
