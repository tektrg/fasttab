import ManagedSettings
import ManagedSettingsUI
import UIKit

/// What a blocked app shows: today's progress toward the reading goal and the way back.
final class FocusShieldConfiguration: ShieldConfigurationDataSource {
    override func configuration(shielding application: Application) -> ShieldConfiguration { make() }
    override func configuration(shielding application: Application, in category: ActivityCategory) -> ShieldConfiguration { make() }
    override func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration { make() }
    override func configuration(shielding webDomain: WebDomain, in category: ActivityCategory) -> ShieldConfiguration { make() }

    private func make() -> ShieldConfiguration {
        let store = FocusStore()
        let now = Date(), calendar = Calendar.current
        let words = store.wordsToday(now: now, calendar: calendar)
        let goal = ReadingGoal.dailyWords(in: store.defaults)
        let subtitle: String
        if store.mode == .timedSession, let end = store.sessionEndsAt {
            subtitle = "Focus session until \(end.formatted(date: .omitted, time: .shortened))."
        } else {
            subtitle = "\(FocusGate.progressLabel(wordsToday: words, goalWords: goal)) today. Open FastTab Reader to finish, or unblock from FastTab → More → Focus."
        }
        return ShieldConfiguration(
            backgroundBlurStyle: .systemMaterial,
            icon: UIImage(systemName: "book.fill"),
            title: ShieldConfiguration.Label(text: "Read first", color: SharedInk.labelUIColor),
            subtitle: ShieldConfiguration.Label(text: subtitle, color: SharedInk.secondaryLabelUIColor),
            primaryButtonLabel: ShieldConfiguration.Label(text: "Back to reading", color: SharedInk.onAccentUIColor),
            primaryButtonBackgroundColor: SharedInk.accentUIColor
            // No "Unblock" button here: escapes start only inside the app (see FocusShield.useEscape).
        )
    }
}
