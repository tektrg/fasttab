import Foundation

/// One "Parklet note tagged `project/<name>` → that project's chief" rule. The dashboard owns the store
/// (`~/.config/agent-dashboard/parklet-chiefs.json`); Agent Bar only reads and saves it over HTTP.
struct ParkletChiefMapping: Codable, Equatable, Sendable {
    static let tagPrefix = "project/"

    var tag: String
    /// Chief name from the dashboard's chief roster.
    var chief: String
    /// That chief's project root.
    var repo: String
    var enabled: Bool
}

/// A chief the picker can offer (`chiefs` in `GET /api/parklet-chiefs`).
struct ParkletChiefOption: Codable, Equatable, Sendable, Identifiable {
    var name: String
    var repo: String
    var id: String { name }
}

/// One past delivery attempt (`recent`, newest first, at most 20).
struct ParkletChiefDelivery: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case delivered, queued, failed
    }

    var itemId: String
    var tag: String
    var chief: String
    var state: State
    /// Seconds since 1970.
    var at: Double
    var error: String?
    var woke: Bool

    var date: Date { Date(timeIntervalSince1970: at) }
}

/// `GET /api/parklet-chiefs` (200).
struct ParkletChiefsState: Decodable, Equatable, Sendable {
    var mappings: [ParkletChiefMapping]
    var suggestions: [ParkletChiefMapping]
    var chiefs: [ParkletChiefOption]
    var recent: [ParkletChiefDelivery]
    var parkletReady: Bool
    var parkletProblem: String?

    init(mappings: [ParkletChiefMapping] = [], suggestions: [ParkletChiefMapping] = [],
         chiefs: [ParkletChiefOption] = [], recent: [ParkletChiefDelivery] = [],
         parkletReady: Bool = true, parkletProblem: String? = nil) {
        self.mappings = mappings
        self.suggestions = suggestions
        self.chiefs = chiefs
        self.recent = recent
        self.parkletReady = parkletReady
        self.parkletProblem = parkletProblem
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mappings = try c.decodeIfPresent([ParkletChiefMapping].self, forKey: .mappings) ?? []
        suggestions = try c.decodeIfPresent([ParkletChiefMapping].self, forKey: .suggestions) ?? []
        chiefs = try c.decodeIfPresent([ParkletChiefOption].self, forKey: .chiefs) ?? []
        recent = try c.decodeIfPresent([ParkletChiefDelivery].self, forKey: .recent) ?? []
        parkletReady = try c.decodeIfPresent(Bool.self, forKey: .parkletReady) ?? false
        parkletProblem = try c.decodeIfPresent(String.self, forKey: .parkletProblem)
    }

    private enum CodingKeys: String, CodingKey {
        case mappings, suggestions, chiefs, recent, parkletReady, parkletProblem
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
    /// `POST /api/parklet-chiefs/test` — a harmless test message to that tag's chief inbox.
    func testParkletChief(tag: String) async -> Result<Void, ParkletChiefsFailure>
}

extension ParkletChiefsSource {
    func parkletChiefs() async -> Result<ParkletChiefsState, ParkletChiefsFailure> { .failure(.unreachable) }
    func saveParkletChiefs(_ mappings: [ParkletChiefMapping]) async -> Result<[ParkletChiefMapping], ParkletChiefsFailure> {
        .failure(.unreachable)
    }
    func testParkletChief(tag: String) async -> Result<Void, ParkletChiefsFailure> { .failure(.unreachable) }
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
