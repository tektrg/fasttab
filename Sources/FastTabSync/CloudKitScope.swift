import Foundation

/// Which iCloud data a device's saved sync progress belongs to: one container in one
/// environment. Development and Production are separate databases; a change token or
/// sync-engine state from one is meaningless in the other.
///
/// Both apps stamp their saved sync state with the scope it was made in. When the stamp
/// differs at launch (an Xcode build over a TestFlight install, a Mac build re-signed for
/// Production), the app drops that state and starts like a fresh sign-in. Before this,
/// switching left the Mac and phone blind to each other's new writes (2026-11-30).
public struct CloudKitScope: Codable, Hashable, Sendable {
    public enum Environment: String, Codable, Sendable {
        case development
        case production

        /// `entitlementValue` is `com.apple.developer.icloud-container-environment`.
        /// Without it CloudKit uses Development for development-signed code only.
        public init(entitlementValue: String?, developmentSigned: Bool = false) {
            switch entitlementValue?.lowercased() {
            case "development": self = .development
            case "production": self = .production
            default: self = developmentSigned ? .development : .production
            }
        }
    }

    public var containerID: String
    public var environment: Environment

    public init(containerID: String, environment: Environment) {
        self.containerID = containerID
        self.environment = environment
    }

    /// Saved state from another scope, or from before stamps existed, must not be reused.
    /// A fresh install has nothing to reset.
    public static func requiresReset(stored: CloudKitScope?, current: CloudKitScope, hasSavedState: Bool) -> Bool {
        hasSavedState && stored != current
    }

    public static func load(from url: URL) -> CloudKitScope? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CloudKitScope.self, from: data)
    }

    public func save(to url: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }

    public static let stampFileName = "sync_scope.json"
}
