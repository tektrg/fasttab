import ManagedSettings
import Foundation

/// Shield button. "Back to reading" counts a temptation resisted and closes the app. There is no
/// "Unblock" button: an escape needs a re-shield schedule, and starting DeviceActivity schedules
/// from a shield-action extension is undocumented, so escapes start only inside the app.
final class FocusShieldActionHandler: ShieldActionDelegate {
    override func handle(action: ShieldAction, for application: ApplicationToken, completionHandler: @escaping (ShieldActionResponse) -> Void) {
        completionHandler(respond(action))
    }
    override func handle(action: ShieldAction, for webDomain: WebDomainToken, completionHandler: @escaping (ShieldActionResponse) -> Void) {
        completionHandler(respond(action))
    }
    override func handle(action: ShieldAction, for category: ActivityCategoryToken, completionHandler: @escaping (ShieldActionResponse) -> Void) {
        completionHandler(respond(action))
    }

    private func respond(_ action: ShieldAction) -> ShieldActionResponse {
        switch action {
        case .primaryButtonPressed:
            do {
                try FocusStore().resistTemptation(now: Date(), calendar: .current)
            } catch {
                FocusShield.logger.error("Temptation tap not counted: \(error.localizedDescription, privacy: .public)")
            }
            return .close
        case .secondaryButtonPressed:
            return .close
        @unknown default:
            return .close
        }
    }
}
