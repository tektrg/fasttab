import Foundation

/// Today's words read, recounted straight from the app group's reading log
/// (`reading_metrics.jsonl`, written by the app's `ReadingStatsRecorder` through IndieMetrics'
/// `FileMetricEventLog`). The extensions use it so reading that landed while the app was closed
/// (synced, or written just before the app was killed) still unlocks, without trusting only the
/// app's cached count. Import-free (no IndieMetrics) to keep the extensions small; a test checks
/// it reads what `FileMetricEventLog` writes.
enum FocusReadingLog {
    static let fileName = "reading_metrics.jsonl"
    /// Same string as `ReadingMetric.words` (a test checks they match).
    static let wordsMetric = "read.words"

    /// The fields of a log line this needs. Other fields are ignored.
    struct Entry: Decodable, Equatable {
        var timestamp: Date
        var metric: String
        var value: Double
    }

    /// Sum of today's word events, from the start of `now`'s day up to `now`. The one rule the app
    /// (`FocusCoordinator`) and the extensions share.
    static func wordsToday<S: Sequence>(_ entries: S, now: Date, calendar: Calendar) -> Double where S.Element == Entry {
        let start = calendar.startOfDay(for: now)
        return entries.lazy.filter { $0.metric == wordsMetric && $0.timestamp >= start && $0.timestamp <= now }
            .reduce(0) { $0 + $1.value }
    }

    /// Word entries of a JSON-lines log. Lines without the words metric are skipped before decoding
    /// (cheap for the memory-capped monitor); bad or partial lines are skipped.
    static func wordEntries(jsonl data: Data) -> [Entry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let needle = Data("\"\(wordsMetric)\"".utf8)
        var out: [Entry] = []
        for line in data.split(separator: 0x0A) where line.range(of: needle) != nil {
            if let e = try? decoder.decode(Entry.self, from: Data(line)), e.metric == wordsMetric { out.append(e) }
        }
        return out
    }

    /// Today's words from the log file; nil when the file is missing or unreadable.
    static func wordsToday(fileURL: URL, now: Date, calendar: Calendar) -> Double? {
        guard let data = try? Data(contentsOf: fileURL, options: .alwaysMapped) else { return nil }
        return wordsToday(wordEntries(jsonl: data), now: now, calendar: calendar)
    }
}
