import CloudKit
import Foundation
import OSLog

/// Where a CKSyncEngine event is handled. Most events (will/did fetch, will/did send, an empty
/// fetch page) carry nothing: hopping each onto the main actor froze the UI under memory
/// pressure (hangs.log, 2026-12-09). Only events that change app state reach main.
enum SyncEventRoute: Equatable {
    /// Nothing to do.
    case ignore
    /// Saved sync progress: written on `SyncStateWriter`'s serial queue, never on main.
    case persistState
    /// Changes app state; applied on the main actor.
    case mainActor
}

/// The parts of a CKSyncEngine event that decide its route (CKSyncEngine.Event itself
/// cannot be built in tests).
enum SyncEventKind: Equatable {
    case stateUpdate
    case accountChange
    case fetchedRecordZoneChanges(isEmpty: Bool)
    case sentRecordZoneChanges(isEmpty: Bool)
    case sentDatabaseChanges(hasFailures: Bool)
    case progress
    case unknown

    init(_ event: CKSyncEngine.Event) {
        switch event {
        case .stateUpdate: self = .stateUpdate
        case .accountChange: self = .accountChange
        case .fetchedRecordZoneChanges(let changes):
            self = .fetchedRecordZoneChanges(isEmpty: changes.modifications.isEmpty && changes.deletions.isEmpty)
        case .sentRecordZoneChanges(let sent):
            self = .sentRecordZoneChanges(isEmpty: sent.savedRecords.isEmpty && sent.failedRecordSaves.isEmpty
                && sent.deletedRecordIDs.isEmpty && sent.failedRecordDeletes.isEmpty)
        case .sentDatabaseChanges(let changes):
            self = .sentDatabaseChanges(hasFailures: !changes.failedZoneSaves.isEmpty)
        case .fetchedDatabaseChanges, .willFetchChanges, .didFetchChanges,
             .willFetchRecordZoneChanges, .didFetchRecordZoneChanges,
             .willSendChanges, .didSendChanges:
            self = .progress
        @unknown default:
            self = .unknown
        }
    }

    var route: SyncEventRoute {
        switch self {
        case .stateUpdate: return .persistState
        case .accountChange: return .mainActor
        case .fetchedRecordZoneChanges(let isEmpty), .sentRecordZoneChanges(let isEmpty):
            return isEmpty ? .ignore : .mainActor
        case .sentDatabaseChanges(let hasFailures): return hasFailures ? .mainActor : .ignore
        case .progress, .unknown: return .ignore
        }
    }
}

/// Writes CKSyncEngine's saved progress off the main thread. One serial queue, so writes land
/// in the order the engine reported them and the newest state is the one left on disk.
final class SyncStateWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.trungluong.FastTab.sync-state", qos: .utility)
    private let logger = Logger(subsystem: "com.trungluong.FastTab", category: "SyncService")

    private struct Box: @unchecked Sendable { let value: CKSyncEngine.State.Serialization }

    func write(_ serialization: CKSyncEngine.State.Serialization, to url: URL) {
        let box = Box(value: serialization)
        queue.async { [logger] in
            do {
                let data = try PropertyListEncoder().encode(box.value)
                try data.write(to: url, options: .atomic)
            } catch {
                logger.error("Failed to save sync engine state: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

}

/// Decides, off main, whether a poll tick must look for unsent reader/list edits.
/// Called from one serial timer queue only.
final class ReaderQueueGate: @unchecked Sendable {
    /// Ticks between forced passes (15 s poll → ~2.5 min), so a failed send is retried.
    static let retryEvery = 10
    private var lastSignature: String?
    private var ticksSinceQueue = 0

    func shouldQueue(signature: String) -> Bool {
        ticksSinceQueue += 1
        guard signature != lastSignature || ticksSinceQueue >= Self.retryEvery else { return false }
        lastSignature = signature
        ticksSinceQueue = 0
        return true
    }

    /// Name, size and modification time of every file in the reader folder and its comments.
    static func signature(of directory: URL) -> String {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let urls = [directory, directory.appendingPathComponent("comments", isDirectory: true)]
            .flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: keys)) ?? [] }
        return urls.map { url -> String in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return "\(url.lastPathComponent):\(values?.fileSize ?? -1):\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }.sorted().joined(separator: "|")
    }
}
