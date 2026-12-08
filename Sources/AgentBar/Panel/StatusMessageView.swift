import SwiftUI

/// Full-panel message for every state that is not a list.
struct StatusMessageView: View {
    let state: AgentListState
    /// Where the dashboard is expected, e.g. "127.0.0.1:4711" (it can be overridden).
    let dashboardAddress: String
    /// Offered on "No agents running" and with `/new` typed (New worker mode).
    var onNewWorker: (() -> Void)?

    var body: some View {
        VStack(spacing: 6) {
            Text(content.title)
                .font(.avenir(size: 15, weight: .semibold))
                .foregroundStyle(content.isAlarm ? AgentBarColors.warn : Color.primary)
            if let detail = content.detail {
                Text(detail)
                    .font(.avenir(size: 12))
                    .foregroundStyle(.secondary)
            }
            if let hint = content.hint {
                Text(hint)
                    .font(.avenir(size: 11))
                    .foregroundStyle(.tertiary)
            }
            if state == .noAgents || state == .newWorkerCommand, let onNewWorker {
                Button("New worker…", action: onNewWorker)
                    .controlSize(.small)
                    .help("New worker (/new)")
                    .padding(.top, 6)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var content: (title: String, detail: String?, hint: String?, isAlarm: Bool) {
        switch state {
        case .connecting:
            ("Connecting…", "Waiting for the first status update.", nil, false)
        case .feedDown(let reason):
            ("Status feed down", reason, "Is the chief dashboard running at \(dashboardAddress)?", true)
        case .noAgents:
            ("No agents running", nil, nil, false)
        case .newWorkerCommand:
            ("New worker", "Press Return to pick a folder.", nil, false)
        case .noMatches:
            ("No matches", nil, nil, false)
        case .list:
            ("", nil, nil, false)
        }
    }
}
