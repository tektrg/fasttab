import SwiftUI

/// "4m" / "2h" time-in-status, driven by the list's single periodic `TimelineView`.
struct AgentAgeView: View {
    let agent: AgentSnapshot
    let fetchedAt: Date
    let now: Date

    var body: some View {
        Text(ageText(now: now))
            .font(.avenir(size: 11).monospacedDigit())
            .foregroundStyle(.tertiary)
    }

    private func ageText(now: Date) -> String {
        AgentAge.seconds(for: agent, fetchedAt: fetchedAt, now: now).map(AgentAge.shortText) ?? ""
    }
}
