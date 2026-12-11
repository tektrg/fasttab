import Foundation

/// The running Fast Tab's bundle identifier, the one key for its data and IPC on this Mac:
/// the Application Support folder, keychain services, notification names. Read at runtime
/// because the shipped app keeps the identifier every installed copy already has, and that
/// value is not in this repository. `app.theindie.FastTab` when there is no bundle (SwiftPM tests,
/// a bare `swift run`).
public enum FastTabAppIdentity {
    public static let fallbackBundleIdentifier = "app.theindie.FastTab"

    public static var bundleIdentifier: String {
        resolve(Bundle.main.bundleIdentifier)
    }

    /// `bundleIdentifier`, or the fallback when it is nil or empty. Pure, for tests.
    public static func resolve(_ id: String?) -> String {
        guard let id, !id.isEmpty else { return fallbackBundleIdentifier }
        return id
    }

    /// `~/Library/Application Support/<bundle id>`.
    public static var supportDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return appSupport.appendingPathComponent(bundleIdentifier, isDirectory: true)
    }
}
