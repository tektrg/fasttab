import Foundation

/// A value computed on demand and reused for `ttl` seconds. For answers that are slow to get and
/// rarely change (is a browser installed?), asked while a screen draws: the open of the command bar
/// asked once per result row and froze the bar for ~0.5 s (2026-12-05 stall log).
struct ExpiringValue<Value> {
    let ttl: TimeInterval
    private var stored: (at: Date, value: Value)?

    init(ttl: TimeInterval) { self.ttl = ttl }

    mutating func value(now: Date = Date(), load: () -> Value) -> Value {
        if let stored, now.timeIntervalSince(stored.at) < ttl { return stored.value }
        let fresh = load()
        stored = (now, fresh)
        return fresh
    }
}
