import Foundation

/// One pinned agent, as the dashboard keeps it (`GET/POST /api/pins`, and `pins` on every state push;
/// `dashboard/server/lib/session_pins.py`). Shared with Agent Bar web: a pin made on the phone shows here.
/// It names a session by `key` (`machine|project|label`, the rows' `pinKey`), so it survives restarts and
/// outlives its session: no matching row = shown as Not running until unpinned.
struct AgentPin: Equatable, Sendable, Decodable {
    let key: String
    /// The row label when pinned (what a Not running pin shows).
    let name: String
    let machine: String
    /// Checkout folder name, lowercased.
    let project: String
    let pinnedAt: Double
}

/// What a row's ⋯ menu offers about pinning (`RowButtons`), set by `AgentPins.marked`.
enum PinStatus: Equatable, Sendable {
    /// No pin item: an older dashboard without pins, or a row the dashboard gave no `pinKey`.
    case unavailable
    case unpinned
    /// Not pinned, and the list is at `AgentPins.maxPins`: Pin shows, greyed, saying why.
    case unpinnedFull
    case pinned
}

/// One entry of the Pinned section: the pin and the row shown for it (nil = Not running).
struct PinnedEntry: Equatable, Sendable {
    let pin: AgentPin
    let agent: AgentSnapshot?
}

/// Pinned agents, pure: the write a press predicts, pins matched to rows, the section's rows. Mirrors the
/// web app's `dashboard/ui/src/pins.ts`; both are held to the shared fixture (`needs-you-contract.json`
/// `pinned`, `NeedsYouContractTests`). The dashboard owns the list; this side only matches keys.
enum AgentPins {
    /// The server's cap (`session_pins.MAX_PINS`); the server still has the last word.
    static let maxPins = 8
    static let limitMessage = "At most \(maxPins) pinned agents. Unpin one first."
    static let headerKey = "pinned"
    static let headerTitle = "Pinned"

    /// The list a write will produce, shown at once (optimistic). Like the server: newest first, pinning a
    /// pinned key keeps its place, unpinning a missing key changes nothing. Nil = the server would refuse (limit).
    static func applying(pin: Bool, key: String, name: String, to pins: [AgentPin], now: Date) -> [AgentPin]? {
        let has = pins.contains { $0.key == key }
        guard pin else { return has ? pins.filter { $0.key != key } : pins }
        if has { return pins }
        guard pins.count < maxPins else { return nil }
        let parts = key.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        let added = AgentPin(
            key: key, name: name, machine: parts.first ?? "", project: parts.count > 1 ? parts[1] : "",
            pinnedAt: now.timeIntervalSince1970
        )
        return [added] + pins
    }

    static func sameKeys(_ a: [AgentPin], _ b: [AgentPin]) -> Bool {
        a.map(\.key) == b.map(\.key)
    }

    /// Every agent with its pin status. `pins` nil (an older dashboard) = the feature is hidden.
    static func marked(_ agents: [AgentSnapshot], pins: [AgentPin]?) -> [AgentSnapshot] {
        guard let pins else { return agents }
        let keys = Set(pins.map(\.key))
        let full = pins.count >= maxPins
        return agents.map { agent in
            guard let key = agent.pinKey else { return agent }
            var copy = agent
            copy.pinStatus = keys.contains(key) ? .pinned : (full ? .unpinnedFull : .unpinned)
            return copy
        }
    }

    /// One entry per pin, in pin order. A key shared by a lingering ended row and its restarted pane shows
    /// the running one; failing that a sleeping Desktop session, then the ended row (web `pinnedEntries`).
    static func entries(pins: [AgentPin], agents: [AgentSnapshot]) -> [PinnedEntry] {
        pins.map { pin in
            let matches = agents.filter { $0.pinKey == pin.key }
            let agent = matches.first { $0.section.isLive && $0.section != .sleeping }
                ?? matches.first { $0.section == .sleeping }
                ?? matches.first
            return PinnedEntry(pin: pin, agent: agent)
        }
    }

    /// The Pinned section: its header, then one row per pin. A row that can be focused is the agent's own
    /// row (it keeps its reason, Answer and ⋯ menu; it also stays in its own section, as on the web's
    /// desktop page); a pin whose session is gone or ended is a dimmed Not running row with an Unpin button.
    static func rows(for entries: [PinnedEntry]) -> [AgentListRow] {
        guard !entries.isEmpty else { return [] }
        return [.groupHeader(key: headerKey, title: headerTitle)] + entries.map { entry in
            if let agent = entry.agent, agent.canFocus { return .agent(agent, nesting: .pinned) }
            return .pinnedOff(entry)
        }
    }

    /// Subtitle for a pin whose session is gone: "Not running · oracle · demo" (web `notRunningText`).
    static func notRunningText(_ pin: AgentPin) -> String {
        (["Not running", pin.machine != "local" ? pin.machine : nil, pin.project.isEmpty ? nil : pin.project] as [String?])
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// A Pin/Unpin press the dashboard has not shown back yet (web `PinsContext`'s override): the predicted
/// list wins until the state push agrees or `settleSeconds` pass, then the server's list is the truth again.
struct PinOverlay: Equatable, Sendable {
    /// One push is ~2s; a slow link gets a few.
    static let settleSeconds: TimeInterval = 8

    private(set) var pins: [AgentPin]?
    private(set) var until: Date = .distantPast

    /// What the list shows: the pending write, else the server's (nil = no pins feature).
    func effective(server: [AgentPin]?, now: Date) -> [AgentPin]? {
        guard server != nil, let pins, now < until else { return server }
        return pins
    }

    mutating func hold(_ pins: [AgentPin], now: Date) {
        self.pins = pins
        until = now.addingTimeInterval(Self.settleSeconds)
    }

    mutating func clear() {
        pins = nil
        until = .distantPast
    }

    /// A fresh push: done once it agrees with the pending write, or once the wait runs out.
    mutating func observe(server: [AgentPin]?, now: Date) {
        guard let pins else { return }
        if now >= until || AgentPins.sameKeys(pins, server ?? []) { clear() }
    }
}

/// How a Pin/Unpin POST went. Both carry the server's list when it sent one (a 409 limit refusal does).
enum PinWriteOutcome: Equatable, Sendable {
    case saved([AgentPin])
    case failed(String, pins: [AgentPin]?)
}
