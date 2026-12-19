import Foundation
import IndieUpdate

/// Fast Tab's updater: IndieLibKit's `IndieUpdater` in inline mode (no Sparkle windows). The
/// command bar draws `status` as a banner (`bannerConfig(for:)`) and the menu-bar menu offers
/// "Check for Updates…" / "Update to vX". The launch check is a quiet background one
/// (`checkForUpdates(manual: false)`, `AppDelegate`, 5 s after launch).
@MainActor
enum UpdateService {
    /// How the banner names the app: "FastTab 1.7.0 is available."
    static let appName = "FastTab"
    /// Logs land in this subsystem, category "IndieUpdate".
    static let loggerSubsystem = "app.theindie.FastTab"

    static let shared = IndieUpdater(mode: .inline, loggerSubsystem: loggerSubsystem)

    /// The command bar's update banner for `status`, nil when none should show.
    /// Demo mode (media shoots) never shows an update banner.
    static func bannerConfig(for status: UpdateStatus) -> UpdateBannerConfig? {
        guard !MacDemoMode.isEnabled else { return nil }
        return updateBannerConfig(status, appName: appName)
    }
}

/// One-time "See what's new" banner shown after an app update finishes and relaunches.
struct PostUpdateBanner: Equatable {
    let version: String
    let releaseNotes: String?
}

@MainActor
final class PostUpdateWhatsNewStore: ObservableObject {
    static let shared = PostUpdateWhatsNewStore()

    private enum Keys {
        static let lastLaunchedVersion = "fasttab.update.lastLaunchedVersion"
        static let pendingNotesVersion = "fasttab.update.pendingNotesVersion"
        static let pendingNotesBody = "fasttab.update.pendingNotesBody"
        static let shownWhatsNewVersion = "fasttab.update.shownWhatsNewVersion"
    }

    @Published private(set) var pendingBanner: PostUpdateBanner?

    private let defaults: UserDefaults

    init(
        defaults: UserDefaults = .standard,
        currentVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    ) {
        self.defaults = defaults
        if let currentVersion, !currentVersion.isEmpty {
            recordLaunch(currentVersion: currentVersion)
        }
    }

    func recordLaunch(currentVersion: String) {
        let lastVersion = defaults.string(forKey: Keys.lastLaunchedVersion)
        let shownVersion = defaults.string(forKey: Keys.shownWhatsNewVersion)

        if let lastVersion, lastVersion != currentVersion, shownVersion != currentVersion {
            let cachedVersion = defaults.string(forKey: Keys.pendingNotesVersion)
            let notes = (cachedVersion == currentVersion) ? defaults.string(forKey: Keys.pendingNotesBody) : nil
            pendingBanner = PostUpdateBanner(version: currentVersion, releaseNotes: notes)
        }

        defaults.set(currentVersion, forKey: Keys.lastLaunchedVersion)
    }

    func cacheAvailableUpdate(version: String, releaseNotes: String?) {
        defaults.set(version, forKey: Keys.pendingNotesVersion)
        if let releaseNotes, !releaseNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            defaults.set(releaseNotes, forKey: Keys.pendingNotesBody)
        } else {
            defaults.removeObject(forKey: Keys.pendingNotesBody)
        }
    }

    func markSeen() {
        if let version = pendingBanner?.version {
            defaults.set(version, forKey: Keys.shownWhatsNewVersion)
        }
        pendingBanner = nil
    }
}
