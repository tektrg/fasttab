import DeviceActivity
import Foundation

/// Woken by Screen Time at midnight (new day: shield again) and when an escape or timed session
/// ends. It only re-runs the shared rules; `FocusShield.reapply` decides.
final class FocusMonitor: DeviceActivityMonitor {
    override func intervalDidStart(for activity: DeviceActivityName) {
        super.intervalDidStart(for: activity)
        FocusShield.reapply()
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        super.intervalDidEnd(for: activity)
        let store = FocusStore()
        if activity == FocusShield.sessionActivity, let end = store.sessionEndsAt, FocusGate.hasEnded(end, now: Date()) {
            store.sessionEndsAt = nil
        }
        FocusShield.reapply(store)
    }
}
