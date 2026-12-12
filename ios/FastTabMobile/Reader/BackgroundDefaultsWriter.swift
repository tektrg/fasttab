import Foundation

/// Writes an encoded snapshot to `UserDefaults` off the main thread (UI never waits).
/// One serial queue per writer, latest-wins: a burst of saves encodes and stores only the
/// newest snapshot. Each store owns one writer for its key.
final class BackgroundDefaultsWriter<Value: Encodable & Sendable>: @unchecked Sendable {
    private let key: String
    private let defaults: UserDefaults
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending: Value?

    init(key: String, defaults: UserDefaults = .standard) {
        self.key = key
        self.defaults = defaults
        self.queue = DispatchQueue(label: "app.theindie.FastTabMobile.defaults.\(key)", qos: .utility)
    }

    /// Queues `value`; replaces a snapshot still waiting to be written.
    func save(_ value: Value) {
        lock.lock()
        let wasIdle = pending == nil
        pending = value
        lock.unlock()
        guard wasIdle else { return }
        queue.async { [self] in
            lock.lock()
            let next = pending
            pending = nil
            lock.unlock()
            guard let next, let data = try? JSONEncoder().encode(next) else { return }
            defaults.set(data, forKey: key)
        }
    }

    /// Waits for queued writes. Only for a re-read from disk (rare) and tests.
    func drain() {
        queue.sync {}
    }
}
