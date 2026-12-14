/// The groups the switcher shows, in display order (top to bottom).
///
/// The dashboard decides every row's section (its one needs-you rule, `needs_you_sections.py`, shared with
/// the web app; contract `.claude/needs-you-contract.md`). AgentBar renders it and never re-decides.
/// Declared in display order (`allCases`, `<`). The raw value is only a stable id (header row ids,
/// `section-<n>`): new sections take new numbers.
enum AgentSection: Int, CaseIterable, Comparable, Sendable {
    /// Waiting on the user: a prompt, a question, or a Desktop turn that ended on a question.
    case needsYou = 0
    /// Waiting on the user for over 3 days: a collapsed group (shown while searching or opened), still answerable.
    case olderQuestions = 5
    /// Claude Code's after-turn suggested next message, waiting in an idle pane's empty input box: an offer, not a
    /// question (`asksTheUser` false: no needs-answer sound, corner card, badge or blocker read). The bottom of
    /// the waiting area; never collapsed, never ages into Older questions.
    case suggested = 7
    case working = 1
    /// Live, nothing asked, not working: the turn is done.
    case finished = 6
    /// Set aside by the user (the dashboard's park store, shared with the web app).
    case parked = 2
    case ended = 3
    /// Claude Desktop sessions with no running process (`SleepingSessionMapper`); always last.
    case sleeping = 4

    /// A running session: not Ended, not Sleeping.
    var isLive: Bool { self != .ended && self != .sleeping }

    /// The row is waiting on the user's answer (now, or for a long time).
    var asksTheUser: Bool { self == .needsYou || self == .olderQuestions }

    /// Shown as a header only until opened (or while searching).
    var startsCollapsed: Bool { self == .olderQuestions }

    private var displayIndex: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    static func < (lhs: AgentSection, rhs: AgentSection) -> Bool {
        lhs.displayIndex < rhs.displayIndex
    }

    var title: String {
        switch self {
        case .needsYou: "Needs you"
        case .olderQuestions: "Older questions"
        case .suggested: "Suggested"
        case .working: "Working"
        case .finished: "Finished"
        case .parked: "Parked"
        case .ended: "Ended"
        case .sleeping: "Sleeping"
        }
    }

    /// The dashboard's `section` word; nil for a missing or unknown one (an older dashboard).
    init?(serverSection: String?) {
        switch serverSection {
        case "needsYou": self = .needsYou
        case "olderQuestions": self = .olderQuestions
        case "suggested": self = .suggested
        case "working": self = .working
        case "finished": self = .finished
        case "parked": self = .parked
        case "sleeping": self = .sleeping
        default: return nil
        }
    }
}
