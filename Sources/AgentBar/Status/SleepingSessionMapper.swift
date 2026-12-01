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

    private enum CodingKeys: String, CodingKey { case desktopSessionId, cliSessionId, label, cwd, lastActiveTs, openUrl, wrapUpQuestion }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        desktopSessionId = container.lenient(.desktopSessionId)
        cliSessionId = container.lenient(.cliSessionId)
        label = container.lenient(.label)
        cwd = container.lenient(.cwd)
        lastActiveTs = container.lenient(.lastActiveTs)
        openUrl = container.lenient(.openUrl)
        wrapUpQuestion = container.lenient(.wrapUpQuestion)
    }
}

/// Maps sleeping Claude Desktop sessions into the "Sleeping" section: greyed, status-free rows whose
/// Enter opens the session in Claude.app (same `AgentHost.claudeDesktop` path as a live Desktop row).
/// Which of them the list shows (list days vs search days) is `AgentListSettings`' call.
enum SleepingSessionMapper {
    static let statusPrefix = "Sleeping"

    /// Newest first, one row per id (the newest): the dashboard already dedupes, but two rows with
    /// one id would break list selection, so it is enforced here too.
    static func map(_ sessions: [DashboardSleepingSession], serverNow: TimeInterval) -> [AgentSnapshot] {
        var seenIDs = Set<String>()
        return sessions
            .compactMap { snapshot(for: $0, serverNow: serverNow) }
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
        let wrapUpQuestion = WrapUpQuestion(session.wrapUpQuestion)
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
            section: wrapUpQuestion != nil ? .needsYou : .sleeping,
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
            wrapUpQuestion: wrapUpQuestion
        )
    }

    private static func nonEmpty(_ text: String?) -> String? {
        text.flatMap { $0.isEmpty ? nil : $0 }
    }
}
