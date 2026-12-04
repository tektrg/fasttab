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

    /// How far out of time order a line may be and still be found.
    static let lateWriteSlack: TimeInterval = 24 * 3600

    /// Only the timestamp, to find where today starts.
    private struct Stamp: Decodable { var timestamp: Date }

    /// Result of a backward scan: today's words, and how many lines were decoded (bounded by today's lines).
    struct Scan: Equatable { var words: Double; var linesDecoded: Int }

    /// Today's words from the log file, read backward from the end in fixed-size chunks and
    /// stopping at the first event before today: memory stays bounded however long the history
    /// (the monitor extension is capped at ~6 MB). The log is append-only in time order, so
    /// everything before that line is older. Nil when the file is missing or unreadable.
    static func scanToday(fileURL: URL, now: Date, calendar: Calendar, chunkSize: Int = 64 * 1024) -> Scan? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        guard var offset = try? handle.seekToEnd() else { return nil }
        let start = calendar.startOfDay(for: now)
        // Lines are appended roughly in time order; a late write may carry an older stamp. Old lines
        // are skipped, and the scan stops only past a day before today (still bounded: ~2 days read).
        let stopBefore = start.addingTimeInterval(-lateWriteSlack)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let needle = Data("\"\(wordsMetric)\"".utf8)
        var scan = Scan(words: 0, linesDecoded: 0)
        var carry = Data()  // the partial first line of the chunk read last (continues into the next chunk)

        /// Handles one complete line; false once a line before today is found.
        func take(_ line: Data) -> Bool {
            guard !line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) else { return true }
            scan.linesDecoded += 1
            if line.range(of: needle) != nil, let e = try? decoder.decode(Entry.self, from: line) {
                if e.timestamp < stopBefore { return false }
                if e.metric == wordsMetric, e.timestamp >= start, e.timestamp <= now { scan.words += e.value }
                return true
            }
            guard let stamp = try? decoder.decode(Stamp.self, from: line) else { return true }  // partial / bad line
            return stamp.timestamp >= stopBefore
        }

        while offset > 0 {
            let size = UInt64(min(UInt64(chunkSize), offset))
            offset -= size
            do {
                try handle.seek(toOffset: offset)
                guard let chunk = try handle.read(upToCount: Int(size)) else { break }
                var lines = (chunk + carry).split(separator: 0x0A, omittingEmptySubsequences: false)
                // The first piece may continue in the previous chunk, unless we are at the file start.
                carry = offset > 0 ? Data(lines.removeFirst()) : Data()
                for line in lines.reversed() where !take(Data(line)) { return scan }
            } catch { return nil }
        }
        if !carry.isEmpty { _ = take(carry) }
        return scan
    }

    /// Today's words from the log file; nil when the file is missing or unreadable.
    static func wordsToday(fileURL: URL, now: Date, calendar: Calendar) -> Double? {
        scanToday(fileURL: fileURL, now: now, calendar: calendar)?.words
    }
}
