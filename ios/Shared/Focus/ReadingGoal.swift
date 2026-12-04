import Foundation

/// The daily word goal that closes the Reading ring widget and ends Focus blocking. Set in More.
///
/// Lives in the app group's defaults so the Focus extensions read it. Older installs kept it in the
/// app's own defaults: `migrate` copies it over once.
enum ReadingGoal {
    static let defaultsKey = "FastTabMobile.readingDailyWordGoal"
    /// About 12 minutes of reading at 250 words a minute.
    static let defaultDailyWords = 3_000
    static let range = 500...20_000
    static let step = 500
    /// Same id as `SyncConstants.appGroupIdentifier` (the extensions don't link FastTabSync; a test checks they match).
    static let appGroupIdentifier = "group.app.theindie.FastTab"

    /// The app group suite; `.standard` only if the group is missing (misconfigured build).
    static var sharedDefaults: UserDefaults { UserDefaults(suiteName: appGroupIdentifier) ?? .standard }

    static var dailyWords: Int { dailyWords(in: sharedDefaults) }

    static func dailyWords(in defaults: UserDefaults) -> Int {
        let stored = defaults.integer(forKey: defaultsKey)
        return range.contains(stored) ? stored : defaultDailyWords
    }

    /// Copies a goal from the app's old defaults into the group, once. Never overwrites a goal
    /// already in the group (set on this version). Leaves the old value in place (harmless).
    static func migrate(from old: UserDefaults, to group: UserDefaults) {
        guard group.object(forKey: defaultsKey) == nil, let value = old.object(forKey: defaultsKey) as? Int else { return }
        group.set(value, forKey: defaultsKey)
    }
}
