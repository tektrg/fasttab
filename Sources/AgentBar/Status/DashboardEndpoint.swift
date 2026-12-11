import Foundation

/// The dashboard's URLs and the request shapes AgentBar sends it.
struct DashboardEndpoint: Sendable {
    static let defaultBaseURL = URL(string: "http://127.0.0.1:4711")!
    /// UserDefaults key (in AgentBar's own defaults domain) overriding the base URL.
    static let baseURLDefaultsKey = "dashboardBaseURL"

    /// Peek reads this many trailing screen lines (server clamps to 1...400).
    /// (100 is what the dashboard itself reads before it decides on a permission box or question.)
    static let paneScreenLineCount = 100
    /// The server's own read of a wedged pane gives up at 15s; wait a bit longer.
    static let paneScreenTimeoutSeconds: TimeInterval = 20
    static let requestTimeoutSeconds: TimeInterval = 10
    /// A remote transcript read is an ssh round trip (the server tries a few windows).
    static let sessionLatestTimeoutSeconds: TimeInterval = 20
    /// Stop gives the agent's processes a grace period before killing them.
    static let sessionActionTimeoutSeconds: TimeInterval = 30
    /// An answer types into the pane, then re-reads it several times (up to a
    /// minute for a multi-select with a review step) before it replies.
    static let answerTimeoutSeconds: TimeInterval = 90
    /// A permission press is one key, then a re-read of the pane (a few seconds).
    static let permissionTimeoutSeconds: TimeInterval = 45
    /// A hook answer only hands the decision to the waiting hook: no pane involved.
    static let hookAnswerTimeoutSeconds: TimeInterval = 15
    /// A message types into the pane and re-reads it to see whether it was submitted (2s or more).
    static let messageTimeoutSeconds: TimeInterval = 60
    /// A compact start only creates the job (it runs on in the dashboard), so the reply is quick.
    static let compactStartTimeoutSeconds: TimeInterval = 20
    /// Attach/detach are one write to the dashboard's own tree state, no pane involved: a plain
    /// request-timeout budget is generous.
    static let agentTreeActionTimeoutSeconds: TimeInterval = 20
    /// A short budget on purpose: this runs inline with a Jev route call every time routing
    /// starts, so a slow or dead dashboard must not delay that — `fetchPersonas` treats a timeout
    /// the same as "no personas" and falls back to sessions only.
    static let personasTimeoutSeconds: TimeInterval = 5
    /// `herdr tab create` + launching Claude "may take a few seconds" per the brief.
    static let personaStartTimeoutSeconds: TimeInterval = 30
    /// The dashboard's accident guard: only the product owner's clicks may stop
    /// or close (`PO_ACTOR` in chief_dashboard_actions.py). AgentBar acts only
    /// on the user's own click, so it speaks as that actor.
    static let sessionActionActor = "po"
    /// Sent on every request: the dashboard counts AgentBar "connected" only from requests carrying it
    /// (`dashboard/server/lib/agentbar_presence.py`), and holds a Claude hook prompt only while it is.
    static let clientHeaderName = "X-AgentBar"
    static let clientHeaderValue = "1"

    let baseURL: URL

    /// The configured URL, or the default when unset or not an http(s) URL.
    /// Pass `.standard` in the app: that is the `com.trungluong.AgentBar` domain.
    static func configured(defaults: UserDefaults = .standard) -> DashboardEndpoint {
        guard let text = defaults.string(forKey: baseURLDefaultsKey),
              case .valid(let url) = DashboardAddress.validate(text) else {
            return DashboardEndpoint(baseURL: defaultBaseURL)
        }
        return DashboardEndpoint(baseURL: url)
    }

    /// "host:port" for messages, e.g. "127.0.0.1:4711".
    var displayAddress: String {
        let host = baseURL.host ?? baseURL.absoluteString
        return baseURL.port.map { "\(host):\($0)" } ?? host
    }

    var stateRequest: URLRequest { request(path: "/api/state") }

    /// The stream is idle-timed by URLSession: the dashboard pushes every ~2s,
    /// so `requestTimeoutSeconds` of silence means it is wedged and we reconnect.
    var eventsRequest: URLRequest {
        var request = request(path: "/api/events")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        return request
    }

    func focusRequest(paneId: String) -> URLRequest {
        var request = request(path: "/api/focus")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["paneId": paneId])
        return request
    }

    /// `POST /api/answer`. `question` goes back exactly as the dashboard sent it:
    /// it refuses unless the pane still shows that very question.
    func answerRequest(paneId: String, choice: AnswerChoice, question: QuestionIdentity) -> URLRequest {
        var request = request(path: "/api/answer")
        request.httpMethod = "POST"
        request.timeoutInterval = Self.answerTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "paneId": paneId,
            "choice": choice.jsonObject,
            "question": ["title": question.title, "question": question.question],
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// `POST /api/permission`. `permission` goes back as the pane was read: the dashboard
    /// presses nothing unless the box still equals it.
    func permissionRequest(paneId: String, choice: PermissionChoice, permission: PermissionPrompt) -> URLRequest {
        permissionPost(["paneId": paneId, "choice": choice.wireName, "permission": Self.permissionBox(permission)])
    }

    /// `POST /api/permission` with `choice: "select"` for a plan-approval box: `index` is the 1-based row,
    /// `text` (only for the feedback row) what to type. `permission` goes back as read, option labels
    /// included: the dashboard compares them with the box it reads itself before pressing the one key.
    func planSelectRequest(paneId: String, index: Int, text: String?, permission: PermissionPrompt) -> URLRequest {
        var body: [String: Any] = ["paneId": paneId, "choice": "select", "index": index, "permission": Self.permissionBox(permission)]
        if let text { body["text"] = text }
        return permissionPost(body)
    }

    private func permissionPost(_ body: [String: Any]) -> URLRequest {
        var request = request(path: "/api/permission")
        request.httpMethod = "POST"
        request.timeoutInterval = Self.permissionTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// The box as the dashboard's own parser shapes it. A plan box has `detail: null` and `kind` / `planPath`
    /// (null when its footer is absent): the dashboard's exact-match check compares each of them.
    private static func permissionBox(_ permission: PermissionPrompt) -> [String: Any] {
        var box: [String: Any] = [
            "tool": permission.tool,
            "detail": permission.isPlan ? NSNull() : permission.detail,
            "title": permission.title,
            "options": permission.options.map { ["index": $0.index, "label": $0.label] as [String: Any] },
        ]
        if let cursorIndex = permission.cursorIndex { box["cursorIndex"] = cursorIndex }
        if permission.isPlan {
            box["kind"] = "plan"
            box["planPath"] = permission.planPath ?? NSNull()
        }
        return box
    }

    /// `POST /api/hook/permission/<requestId>/answer`. Nil for an id that is not path-safe (`HookRequest.isPathSafe`).
    func hookAnswerRequest(requestId: String, answer: HookAnswer) -> URLRequest? {
        guard HookRequest.isPathSafe(requestId) else { return nil }
        var request = request(path: "/api/hook/permission/\(requestId)/answer")
        request.httpMethod = "POST"
        request.timeoutInterval = Self.hookAnswerTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: answer.jsonObject, options: [.sortedKeys])
        return request
    }

    /// `POST /api/session/stop|close`. `confirmed` is sent only when the user
    /// pressed the confirm step, and only then (absent means "not confirmed").
    func sessionActionRequest(_ kind: SessionActionKind, rowId: String, confirmed: Bool) -> URLRequest {
        var request = request(path: "/api/session/\(kind.rawValue)")
        request.httpMethod = "POST"
        request.timeoutInterval = Self.sessionActionTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["rowId": rowId, "actor": Self.sessionActionActor]
        if confirmed { body["confirm"] = true }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// `POST /api/session/message`. `text` is already sanitized (one line, no leading "/").
    /// `confirmed` is sent only for the second press after the dashboard said the agent is mid-turn.
    /// `attachments`: ids from `imageUploadRequest`, sent only when there are some.
    /// `isWrapUpAnswer`: a wrap_up button press; the dashboard prefixes the text as the user's answer.
    func messageRequest(rowId: String, text: String, confirmed: Bool, attachments: [String] = [], isWrapUpAnswer: Bool = false) -> URLRequest {
        var request = request(path: "/api/session/message")
        request.httpMethod = "POST"
        request.timeoutInterval = Self.messageTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["rowId": rowId, "actor": Self.sessionActionActor, "text": text]
        if confirmed { body["confirm"] = true }
        if !attachments.isEmpty { body["attachments"] = attachments }
        if isWrapUpAnswer { body["wrapUpAnswer"] = true }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// `POST /api/attachments/image`: the raw image bytes; the reply carries the id to send.
    func imageUploadRequest(_ image: MessageImage) -> URLRequest {
        var request = request(path: "/api/attachments/image")
        request.httpMethod = "POST"
        request.timeoutInterval = Self.messageTimeoutSeconds
        request.setValue(image.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = image.data
        return request
    }

    /// `POST /api/agent-tree/attach`: `child` reports to the chief `parent`. `confirmCrossProject`
    /// is sent only on the retry after a `needsConfirm` (409) reply.
    func agentTreeAttachRequest(child: String, parent: String, confirmCrossProject: Bool) -> URLRequest {
        var request = request(path: "/api/agent-tree/attach")
        request.httpMethod = "POST"
        request.timeoutInterval = Self.agentTreeActionTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "child": child, "parent": parent, "confirmCrossProject": confirmCrossProject,
        ])
        return request
    }

    /// `POST /api/agent-tree/detach`: `child` reports nowhere until attached again.
    func agentTreeDetachRequest(child: String) -> URLRequest {
        var request = request(path: "/api/agent-tree/detach")
        request.httpMethod = "POST"
        request.timeoutInterval = Self.agentTreeActionTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["child": child])
        return request
    }

    /// `POST /api/chief/settings`: a chief's check-in pace and/or sleep-time check-ins. Only the
    /// fields given are sent; the dashboard persists them and re-times that chief's check-ins.
    func chiefSettingsRequest(chiefKey: String, pace: ChiefCheckInPace?, sleepCheckins: Bool?) -> URLRequest {
        var request = request(path: "/api/chief/settings")
        request.httpMethod = "POST"
        request.timeoutInterval = Self.agentTreeActionTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["chief": chiefKey]
        if let pace { body["pace"] = pace.rawValue }
        if let sleepCheckins { body["sleepCheckins"] = sleepCheckins }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// `GET /api/accounts` (account rotation). Short: it rides the status refresh and must never stall it.
    var accountsRequest: URLRequest {
        var request = request(path: "/api/accounts")
        request.timeoutInterval = Self.personasTimeoutSeconds
        return request
    }

    /// `POST /api/accounts/approve-fallback {id}`: the user's yes to the paid fallback tier.
    func approveFallbackRequest(id: String) -> URLRequest {
        postJSON(path: "/api/accounts/approve-fallback", body: ["id": id])
    }

    /// `POST /api/accounts/resume {paneId}`: stop the walled Claude and resume it on the next login account.
    func accountResumeRequest(paneId: String) -> URLRequest {
        var request = postJSON(path: "/api/accounts/resume", body: ["paneId": paneId])
        request.timeoutInterval = Self.sessionActionTimeoutSeconds
        return request
    }

    /// `POST /api/accounts/login {id}`: open a herdr tab running `claude /login` for that login account.
    func accountLoginRequest(id: String) -> URLRequest {
        var request = postJSON(path: "/api/accounts/login", body: ["id": id])
        request.timeoutInterval = Self.sessionActionTimeoutSeconds
        return request
    }

    /// `POST /api/accounts/pool-login`: herdr tab `cliproxy-login` runs the shared-pool (CLIProxyAPI) sign-in.
    func poolLoginRequest() -> URLRequest {
        var request = postJSON(path: "/api/accounts/pool-login", body: [:])
        request.timeoutInterval = Self.sessionActionTimeoutSeconds
        return request
    }

    /// `POST /api/accounts/add-subscription {label}`: new login account + its login tab.
    func addSubscriptionAccountRequest(label: String) -> URLRequest {
        var request = postJSON(path: "/api/accounts/add-subscription", body: ["label": label])
        request.timeoutInterval = Self.sessionActionTimeoutSeconds
        return request
    }

    /// `POST /api/accounts/add-api`: the only request that carries an API key; the dashboard moves it
    /// into the Keychain and never sends it back.
    func addAPIAccountRequest(_ form: NewAPIAccount) -> URLRequest {
        postJSON(path: "/api/accounts/add-api", body: form.body)
    }

    /// `POST /api/accounts/remove {id}`: drop the row (and its Keychain key); sign-in folders stay.
    func removeAccountRequest(id: String) -> URLRequest {
        postJSON(path: "/api/accounts/remove", body: ["id": id])
    }

    /// `POST /api/accounts/reorder {ids}`: the full new top-to-bottom order (Settings › Accounts drag).
    func reorderAccountsRequest(ids: [String]) -> URLRequest {
        postJSON(path: "/api/accounts/reorder", body: ["ids": ids])
    }

    /// `POST /api/parked {action: park|unpark, keys}`: the shared park list (pinKeys).
    func parkedRequest(parked: Bool, pinKeys: [String]) -> URLRequest {
        postJSON(path: "/api/parked", body: ["action": parked ? "park" : "unpark", "keys": pinKeys])
    }

    /// `POST /api/pins {action: pin|unpin, key, name}`: the shared pin list (`session_pins.py`).
    func pinsRequest(pinned: Bool, key: String, name: String) -> URLRequest {
        postJSON(path: "/api/pins", body: ["action": pinned ? "pin" : "unpin", "key": key, "name": name])
    }

    private func postJSON(path: String, body: [String: Any]) -> URLRequest {
        var request = request(path: path)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// `GET /api/personas`.
    var personasRequest: URLRequest {
        var request = request(path: "/api/personas")
        request.timeoutInterval = Self.personasTimeoutSeconds
        return request
    }

    /// `POST /api/persona/start`. `fresh` is sent only when `true`, so the dashboard applies the
    /// persona's own `idleStart` default whenever the caller didn't force a new session. `machine`
    /// is sent only when given (a dashboard without machine routing never sees the key).
    func personaStartRequest(persona: String, text: String, fresh: Bool, machine: String? = nil) -> URLRequest {
        var request = request(path: "/api/persona/start")
        request.httpMethod = "POST"
        request.timeoutInterval = Self.personaStartTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["persona": persona, "text": text]
        if fresh { body["fresh"] = true }
        if let machine { body["machine"] = machine }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    func paneScreenRequest(paneId: String) -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent("api/pane/screen"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "paneId", value: paneId),
            URLQueryItem(name: "lines", value: String(Self.paneScreenLineCount)),
        ]
        var request = Self.agentBarRequest(url: components.url!)
        request.timeoutInterval = Self.paneScreenTimeoutSeconds
        return request
    }

    /// `GET /api/session/latest?rowId=`: the dashboard reads a remote row's transcript over ssh.
    func sessionLatestRequest(rowId: String) -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent("api/session/latest"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "rowId", value: rowId)]
        var request = Self.agentBarRequest(url: components.url!)
        request.timeoutInterval = Self.sessionLatestTimeoutSeconds
        return request
    }

    /// `POST /api/session/compact {rowId, actor, instructions?, followUp?}`: the dashboard answers at once
    /// (202 with the job, 409 with the job already running); the job itself runs on.
    /// `instructions` / `followUp` are sent only when there are some.
    func compactStartRequest(rowId: String, actor: String, instructions: String?, followUp: String?) -> URLRequest {
        var request = request(path: "/api/session/compact")
        request.httpMethod = "POST"
        request.timeoutInterval = Self.compactStartTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["rowId": rowId, "actor": actor]
        if let instructions, !instructions.isEmpty { body["instructions"] = instructions }
        if let followUp, !followUp.isEmpty { body["followUp"] = followUp }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// `GET /api/session/compact?rowId=`: the row's running or recently finished job.
    func compactJobRequest(rowId: String) -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent("api/session/compact"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "rowId", value: rowId)]
        return Self.agentBarRequest(url: components.url!)
    }

    /// `GET /api/session/compact/<jobId>`.
    func compactJobRequest(id: String) -> URLRequest {
        request(path: "/api/session/compact/\(id)")
    }

    private func request(path: String) -> URLRequest {
        Self.agentBarRequest(url: baseURL.appendingPathComponent(path))
    }

    /// Every dashboard request starts here, so each one identifies AgentBar.
    static func agentBarRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = requestTimeoutSeconds
        request.setValue(clientHeaderValue, forHTTPHeaderField: clientHeaderName)
        return request
    }
}
