import Foundation
import Testing
@testable import FastTabSync

/// Saved sync progress belongs to one iCloud container + environment. Reusing it in the
/// other environment left the Mac and phone blind to each other's new writes (2026-11-30:
/// the Mac moved Development -> Production; the phone kept a days-old Mac record).
@Suite struct CloudKitScopeTests {
    let prod = CloudKitScope(containerID: "iCloud.app.theindie.FastTab", environment: .production)
    let dev = CloudKitScope(containerID: "iCloud.app.theindie.FastTab", environment: .development)

    @Test func environmentSwitchResetsSavedState() {
        #expect(CloudKitScope.requiresReset(stored: dev, current: prod, hasSavedState: true))
        #expect(CloudKitScope.requiresReset(stored: prod, current: dev, hasSavedState: true))
    }

    @Test func containerSwitchResetsSavedState() {
        let other = CloudKitScope(containerID: "iCloud.other", environment: .production)
        #expect(CloudKitScope.requiresReset(stored: other, current: prod, hasSavedState: true))
    }

    @Test func sameScopeKeepsSavedState() {
        #expect(!CloudKitScope.requiresReset(stored: prod, current: prod, hasSavedState: true))
    }

    /// State saved before this stamp existed: origin unknown, so start fresh once.
    @Test func unstampedSavedStateResetsOnce() {
        #expect(CloudKitScope.requiresReset(stored: nil, current: prod, hasSavedState: true))
    }

    @Test func freshInstallNeedsNoReset() {
        #expect(!CloudKitScope.requiresReset(stored: nil, current: prod, hasSavedState: false))
        #expect(!CloudKitScope.requiresReset(stored: dev, current: prod, hasSavedState: false))
    }

    @Test func entitlementValueMapsToEnvironment() {
        #expect(CloudKitScope.Environment(entitlementValue: "Development") == .development)
        #expect(CloudKitScope.Environment(entitlementValue: "Production") == .production)
        // No entitlement: CloudKit defaults to Development for development-signed code,
        // Production otherwise; callers pass the signing fact.
        #expect(CloudKitScope.Environment(entitlementValue: nil, developmentSigned: true) == .development)
        #expect(CloudKitScope.Environment(entitlementValue: nil, developmentSigned: false) == .production)
    }

    @Test func stampRoundTripsThroughDisk() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("scope-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(CloudKitScope.load(from: url) == nil)
        prod.save(to: url)
        #expect(CloudKitScope.load(from: url) == prod)
    }
}
