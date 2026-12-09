import Foundation
import Testing
@testable import FastTab

/// Poll ticks and no-op engine events must not reach the main actor (hangs.log, 2026-12-09).
struct SyncEventRoutingTests {
    @Test func progressAndEmptyEventsAreIgnored() {
        #expect(SyncEventKind.progress.route == .ignore)
        #expect(SyncEventKind.unknown.route == .ignore)
        #expect(SyncEventKind.fetchedRecordZoneChanges(isEmpty: true).route == .ignore)
        #expect(SyncEventKind.sentRecordZoneChanges(isEmpty: true).route == .ignore)
        #expect(SyncEventKind.sentDatabaseChanges(hasFailures: false).route == .ignore)
    }

    @Test func stateUpdateIsPersistedOffMain() {
        #expect(SyncEventKind.stateUpdate.route == .persistState)
    }

    @Test func realChangesReachMain() {
        #expect(SyncEventKind.accountChange.route == .mainActor)
        #expect(SyncEventKind.fetchedRecordZoneChanges(isEmpty: false).route == .mainActor)
        #expect(SyncEventKind.sentRecordZoneChanges(isEmpty: false).route == .mainActor)
        #expect(SyncEventKind.sentDatabaseChanges(hasFailures: true).route == .mainActor)
    }

    @Test func syncTimeIsPublishedOnlyWhenTheLabelCanChange() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(SyncService.shouldPublishSyncTime(previous: nil, new: t0))
        #expect(!SyncService.shouldPublishSyncTime(previous: t0, new: t0.addingTimeInterval(15)))
        #expect(SyncService.shouldPublishSyncTime(previous: t0, new: t0.addingTimeInterval(30)))
        // Clock moved backwards: take the new stamp rather than keep a future one.
        #expect(SyncService.shouldPublishSyncTime(previous: t0, new: t0.addingTimeInterval(-5)))
    }
}

struct ReaderQueueGateTests {
    @Test func queuesFirstTickThenOnlyOnChangeOrRetry() {
        let gate = ReaderQueueGate()
        #expect(gate.shouldQueue(signature: "a"))
        for _ in 1..<ReaderQueueGate.retryEvery { #expect(!gate.shouldQueue(signature: "a")) }
        #expect(gate.shouldQueue(signature: "a"))
        #expect(gate.shouldQueue(signature: "b"))
        #expect(!gate.shouldQueue(signature: "b"))
    }

    @Test func signatureChangesWhenAFileChanges() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("comments"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let before = ReaderQueueGate.signature(of: dir)
        try Data("x".utf8).write(to: dir.appendingPathComponent("comments/doc.jsonl"))
        #expect(ReaderQueueGate.signature(of: dir) != before)
    }
}
