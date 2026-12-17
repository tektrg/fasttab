import Foundation

/// The one way the iPhone calls `CKSyncEngine.fetchChanges()` / `sendChanges()`.
///
/// CKSyncEngine marks its delegate callbacks with a task-local value, and an ordinary
/// `Task { }` started inside `handleEvent` inherits it. Calling the engine from such a task
/// trips CloudKit's "cannot guarantee serial delegate callbacks if you recurse" trap and
/// kills the app (TestFlight build 9: an iCloud account change fetched from inside the
/// account-change event). Every call here runs in a detached task, which inherits no
/// task-locals, so where a request comes from no longer matters.
///
/// `run` is also single-flight: a request made while a call is running does not start a
/// second one. It marks that one more round is owed, and every caller waits for that
/// trailing round, so nothing asked for mid-call is missed.
@MainActor
public final class SyncEngineCallGate {
    private var inFlight: Task<Result<Void, Error>, Never>?
    private var owesAnotherRound = false

    public init() {}

    /// Runs `call` outside any engine callback. Joins the running round if there is one.
    public func run(_ call: @escaping @Sendable () async throws -> Void) async -> Result<Void, Error> {
        if let inFlight {
            owesAnotherRound = true
            return await inFlight.value
        }
        let rounds = Task.detached { [weak self] () -> Result<Void, Error> in
            var result: Result<Void, Error>
            repeat {
                result = await Self.detached(call)
            } while await self?.takeOwedRound() == true
            return result
        }
        inFlight = rounds
        let result = await rounds.value
        inFlight = nil
        return result
    }

    private func takeOwedRound() -> Bool {
        defer { owesAnotherRound = false }
        return owesAnotherRound
    }

    /// One engine call in a detached task, for callers that keep their own ordering.
    public nonisolated static func detached(
        _ call: @escaping @Sendable () async throws -> Void
    ) async -> Result<Void, Error> {
        await Task.detached {
            do { try await call(); return .success(()) } catch { return .failure(error) }
        }.value
    }
}
