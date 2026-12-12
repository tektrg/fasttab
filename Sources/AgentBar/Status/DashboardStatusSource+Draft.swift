import Foundation

extension DashboardEndpoint {
    /// `POST /api/session/draft {rowId, actor, mode, draft, text?}` (Needs you › Typing). Same base URL and
    /// `X-AgentBar` header as every request (`agentBarRequest`); the message timeout (it types into the pane).
    func draftRequest(_ draft: DraftActionRequest) -> URLRequest {
        var request = Self.agentBarRequest(url: baseURL.appendingPathComponent("/api/session/draft"))
        request.httpMethod = "POST"
        request.timeoutInterval = Self.messageTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(draft)
        return request
    }
}

/// `POST /api/session/draft` reply: `{ok: true, state: "sent", reason}` or `{ok: false, error, code}`.
struct DashboardDraftResponse: Decodable {
    let ok: Bool?
    let state: String?
    let reason: String?
    let error: String?
    let code: String?

    static let endpointMissingMessage = "This dashboard can't send drafts yet (restart it). Nothing was sent."
    static let unreadableMessage = "The dashboard sent an unreadable reply. Check the agent's terminal: the draft may have been sent."

    private enum CodingKeys: String, CodingKey { case ok, state, reason, error, code }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = container.lenient(.ok)
        state = container.lenient(.state)
        reason = container.lenient(.reason)
        error = container.lenient(.error)
        code = container.lenient(.code)
    }

    /// The outcome of one reply. A 404 without a reply body is a dashboard that predates the endpoint.
    static func outcome(body: Data, statusCode: Int) -> DraftActionOutcome {
        guard let reply = try? JSONDecoder().decode(DashboardDraftResponse.self, from: body) else {
            return statusCode == 404 ? .refused(error: endpointMissingMessage, code: nil) : .uncertain(unreadableMessage)
        }
        if reply.ok == true { return .sent(reason: reply.reason) }
        if statusCode == 404, reply.error == nil || reply.error == "not found" {
            return .refused(error: endpointMissingMessage, code: nil)
        }
        return .refused(error: reply.error ?? "The dashboard refused the draft.", code: reply.code)
    }
}

extension DashboardStatusSource {
    func sendDraft(_ request: DraftActionRequest) async -> DraftActionOutcome {
        do {
            let (body, statusCode) = try await transport.response(for: endpoint.draftRequest(request))
            return DashboardDraftResponse.outcome(body: body, statusCode: statusCode)
        } catch let error as URLError where error.code == .timedOut {
            return .uncertain("The dashboard took too long to answer. Check the agent's terminal: the draft may have been sent.")
        } catch let error as URLError where !Self.neverReachedDashboard(error) {
            return .uncertain("The connection dropped after the request went out. Check the agent's terminal: the draft may have been sent.")
        } catch {
            return .refused(error: "Can't reach the status dashboard. Nothing was sent.", code: nil)
        }
    }
}
