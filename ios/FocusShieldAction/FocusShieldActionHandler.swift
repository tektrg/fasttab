import ManagedSettings
import Foundation

/// Shield buttons. "Back to reading" counts a temptation resisted and closes the app;
/// "Unblock 15 min" spends one of today's two escapes.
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
            FocusStore().resistTemptation(now: Date(), calendar: .current)
            return .close
        case .secondaryButtonPressed:
            return FocusShield.useEscape() ? .defer : .none
        @unknown default:
            return .close
        }
    }
}
