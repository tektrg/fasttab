import XCTest
import FastTabSync
@testable import FastTabMobile

/// "Mac offline" vs "different iCloud environment" (2026-12-05: the phone was on
/// Development, the Mac on Production, and the phone just said "offline").
final class SyncStatusCopyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func mac(seenAgo: TimeInterval, env: CloudKitScope.Environment?) -> SyncedDevice {
        SyncedDevice(id: "m", name: "Mac", modelName: "Mac", lastSeenAt: now.addingTimeInterval(-seenAgo),
                     appVersion: "1", kind: .mac, cloudKitEnvironment: env)
    }

    func testAppStoreDemoHidesSignInToICloudBanner() {
        XCTAssertEqual(SyncStatusCopy.healthBadge(for: .noAccount)?.title, "Sign in to iCloud to sync")
        XCTAssertNil(SyncStatusCopy.healthBadge(for: .noAccount, appStoreDemo: true))
    }

    func testFreshMacIsActiveWhateverTheStamp() {
        let f = SyncStatusCopy.macFreshness(device: mac(seenAgo: 30, env: .development),
                                            ownEnvironment: .production, now: now)
        XCTAssertEqual(f.text, "Active now")
        XCTAssertFalse(f.isStale)
    }

    func testSilentMacFromOtherEnvironmentSaysSoInsteadOfOffline() {
        let f = SyncStatusCopy.macFreshness(device: mac(seenAgo: 2 * 86_400, env: .development),
                                            ownEnvironment: .production, now: now)
        XCTAssertTrue(f.text.hasPrefix("Mac is on a different iCloud environment"), f.text)
        XCTAssertTrue(f.text.contains("Mac: Development"))
        XCTAssertTrue(f.text.contains("iPhone: Production"))
        XCTAssertTrue(f.isOffline)
        XCTAssertFalse(f.text.contains("offline"))
    }

    func testUnstampedMacCountsAsProduction() {
        let f = SyncStatusCopy.macFreshness(device: mac(seenAgo: 2 * 86_400, env: nil),
                                            ownEnvironment: .development, now: now)
        XCTAssertTrue(f.text.contains("Mac: Production"), f.text)
        XCTAssertTrue(f.text.contains("iPhone: Development"), f.text)
    }

    func testSameEnvironmentOfflineNamesThePhonesEnvironment() {
        let f = SyncStatusCopy.macFreshness(device: mac(seenAgo: 2 * 86_400, env: nil),
                                            ownEnvironment: .production, now: now)
        XCTAssertTrue(f.text.hasPrefix("Mac offline — last seen 2d ago"), f.text)
        XCTAssertTrue(f.text.hasSuffix("· this iPhone: iCloud Production"), f.text)
        XCTAssertTrue(f.isOffline)
    }

    func testNoMacNamesThePhonesEnvironment() {
        let f = SyncStatusCopy.macFreshness(device: nil, ownEnvironment: .production, now: now)
        XCTAssertEqual(f.text, "No Mac connected · this iPhone: iCloud Production")
        XCTAssertTrue(f.isOffline)
    }

    func testWithoutOwnEnvironmentCopyIsUnchanged() {
        XCTAssertEqual(SyncStatusCopy.macFreshness(device: nil, now: now).text, "No Mac connected")
        XCTAssertEqual(SyncStatusCopy.macFreshness(device: mac(seenAgo: 2 * 86_400, env: .development), now: now).text,
                       "Mac offline — last seen 2d ago")
    }

    func testRecentlyQuietMacStaysQuietEvenAcrossEnvironments() {
        // A few missed beats is a network blip, not a diagnosis.
        let f = SyncStatusCopy.macFreshness(device: mac(seenAgo: 5 * 60, env: .development),
                                            ownEnvironment: .production, now: now)
        XCTAssertTrue(f.text.hasPrefix("Last seen"), f.text)
    }

    func testHeartbeatStampsDevelopmentOnlyOnTheRecord() {
        let zone = SyncConstants.stateZoneID
        let dev = SyncConsumer.ownDevice(id: "p", name: "P", modelName: "iPhone", appVersion: "1",
                                         lastSeenAt: now, cloudKitEnvironment: .development)
        XCTAssertEqual(SyncedDevice(from: dev.toRecord(zoneID: zone))?.cloudKitEnvironment, .development)
        let prod = SyncConsumer.ownDevice(id: "p", name: "P", modelName: "iPhone", appVersion: "1",
                                          lastSeenAt: now, cloudKitEnvironment: .production)
        let record = prod.toRecord(zoneID: zone)
        XCTAssertNil(record["cloudKitEnvironment"], "Production schema has no such field: writing it drops the heartbeat")
        XCTAssertNil(SyncedDevice(from: record)?.cloudKitEnvironment)
    }

    func testBuildDeclaresProduction() {
        XCTAssertEqual(SyncConsumer.currentCloudKitEnvironment(), .production)
    }
}
