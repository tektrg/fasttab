import Foundation

/// One `computed.sleepingSessions` entry: a Claude Desktop session with no running process
/// (dashboard `desktop_sessions.py`). Already deduped against live rows server-side.
struct DashboardSleepingSession: Decodable {
    /// Claude Desktop's own id, "local_<uuid>".
    let desktopSessionId: String?
    /// The Claude Code session id (its transcript); nil when Desktop never recorded one.
    let cliSessionId: String?
    /// Desktop's title for the session, else its folder name.
    let label: String?
    let cwd: String?
    /// Last activity, server clock (seconds).
    let lastActiveTs: Double?
    /// `claude://code/continue?session=local_…`.
    let openUrl: String?
    /// End-of-turn `wrap_up` question still pending in this sleeping session's transcript, if any.
    let wrapUpQuestion: DashboardWrapUpQuestion?
    /// The dashboard's section for it (`needs_you_sections.py`): "needsYou" / "olderQuestions" when its turn
    /// ended on a question, "parked", else "sleeping". Absent from an older dashboard (= sleeping).
    let section: String?
    let pinKey: String?

    private enum CodingKeys: String, CodingKey {
        case desktopSessionId, cliSessionId, label, cwd, lastActiveTs, openUrl, wrapUpQuestion, section, pinKey
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        desktopSessionId = container.lenient(.desktopSessionId)
        cliSessionId = container.lenient(.cliSessionId)
        label = container.lenient(.label)
        cwd = container.lenient(.cwd)
        lastActiveTs = container.lenient(.lastActiveTs)
        openUrl = container.lenient(.openUrl)
        wrapUpQuestion = container.lenient(.wrapUpQuestion)
        section = container.lenient(.section)
        pinKey = container.lenient(.pinKey)
    }
}

/// Maps sleeping Claude Desktop sessions into the section the dashboard filed them in (`section`): Sleeping
/// (greyed, status-free rows whose Enter opens the session in Claude.app, same `AgentHost.claudeDesktop` path
/// as a live Desktop row), or Needs you / Older questions when its turn ended on a question (a message wakes it).
/// The dashboard decides; nothing is re-decided here. Which rows the list shows (list days vs search days)
/// is `AgentListSettings`' call.
enum SleepingSessionMapper {
    static let statusPrefix = "Sleeping"

    /// Newest first, one row per id (the newest): the dashboard already dedupes, but two rows with
    /// one id would break list selection, so it is enforced here too.
    /// `needsYou`: the dashboard's entries, for the place (`order`) of a session whose turn ended on a question.
    static func map(_ sessions: [DashboardSleepingSession], serverNow: TimeInterval, needsYou: [DashboardNeedsYou] = []) -> [AgentSnapshot] {
        var seenIDs = Set<String>()
        var orderBySession: [String: Int] = [:]
        for entry in needsYou where entry.asleep == true {
            if let session = entry.agentSession, let order = entry.order { orderBySession[session] = order }
        }
        return sessions
            .compactMap { session -> AgentSnapshot? in
                guard var row = snapshot(for: session, serverNow: serverNow) else { return nil }
                row.waitOrder = session.cliSessionId.flatMap { orderBySession[$0] }
                return row
            }
            .sorted { ($0.secondsInStatus ?? 0) < ($1.secondsInStatus ?? 0) }
            .filter { seenIDs.insert($0.id).inserted }
    }

    /// "Sleeping · 2d ago".
    static func statusText(secondsSinceActive: TimeInterval) -> String {
        "\(statusPrefix) · \(AgentAge.shortText(secondsSinceActive)) ago"
    }

    private static func snapshot(for session: DashboardSleepingSession, serverNow: TimeInterval) -> AgentSnapshot? {
        let cliSessionId = nonEmpty(session.cliSessionId)
        // Keyed like the live row this session becomes when it wakes (its Claude session id), so
        // frecency and selection carry over.
        guard let id = cliSessionId ?? nonEmpty(session.desktopSessionId),
              let lastActiveTs = session.lastActiveTs,
              case .claudeDesktop(let openURL)? = AgentHost(source: "claude-desktop", openUrl: session.openUrl, tmuxTarget: nil)
        else { return nil }
        let secondsSinceActive = max(0, serverNow - lastActiveTs)
        let label = StatusTextCleaner.singleLine(session.label, maxLength: LiveAgentMapper.statusTextMaxLength)
        // An older dashboard sends no section: a turn that ended on a question still waits on the user.
        let section = AgentSection(serverSection: session.section) ?? (session.wrapUpQuestion != nil ? .needsYou : .sleeping)
        let asks = section.asksTheUser || section == .parked
        let wrapUpQuestion = asks ? WrapUpQuestion(session.wrapUpQuestion) : nil
        let askStatus = wrapUpQuestion.flatMap {
            StatusTextCleaner.singleLine($0.ask, maxLength: LiveAgentMapper.statusTextMaxLength)
        }
        let askExcerpt = wrapUpQuestion.flatMap {
            StatusTextCleaner.singleLine($0.ask, maxLength: LiveAgentMapper.promptExcerptMaxLength)
        }
        return AgentSnapshot(
            id: id,
            label: label ?? ProjectNameResolver.projectName(fromCwd: session.cwd) ?? id,
            projectName: ProjectNameResolver.projectName(fromCwd: session.cwd),
            cwd: session.cwd,
            paneId: nil,
            section: section,
            statusText: askStatus ?? statusText(secondsSinceActive: secondsSinceActive),
            secondsInStatus: secondsSinceActive,
            hasUnpushedCommits: false,
            unpushedText: nil,
            promptExcerpt: askExcerpt,
            canFocus: true,
            hasHookData: true,
            rowId: wrapUpQuestion != nil ? cliSessionId : nil,
            sessionId: cliSessionId,
            host: .claudeDesktop(openURL: openURL),
            messagesViaWake: wrapUpQuestion != nil && cliSessionId != nil,
            isSleepingSession: true,
            awaitsPrompt: wrapUpQuestion != nil,
            wrapUpQuestion: wrapUpQuestion,
            pinKey: session.pinKey
        )
    }

    private static func nonEmpty(_ text: String?) -> String? {
        text.flatMap { $0.isEmpty ? nil : $0 }
    }
}
