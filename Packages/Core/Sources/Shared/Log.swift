// The session log: short event lines for the app's Log screen and the core's raw lines for
// diagnosis. The extension keeps it in a bounded buffer and writes a snapshot to a file
// when the session ends, so that the app can show it after the extension has gone.

import Foundation

public struct LogEntry: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// A short readable line, such as "Connected".
        case event
        /// A raw log line of the core.
        case detail
    }

    /// Increases by one per entry within a session, starting at 1.
    public let sequence: UInt64
    public let date: Date
    public let kind: Kind
    public let text: String

    public init(sequence: UInt64, date: Date, kind: Kind, text: String) {
        self.sequence = sequence
        self.date = date
        self.kind = kind
        self.text = text
    }
}

// MARK: - Buffer

/// A bounded log in memory. Events and details have rings of their own, so that a chatty
/// core cannot push the few event lines out. Lines longer than `maximumLineLength` bytes
/// of UTF-8 are cut. The defaults keep the whole buffer well under 512 KB.
public struct LogBuffer: Sendable {
    public static let defaultEventCapacity = 250
    public static let defaultDetailCapacity = 750
    public static let defaultMaximumLineLength = 300

    public let maximumLineLength: Int
    /// The sequence number of the newest entry, or 0 before the first.
    public private(set) var lastSequence: UInt64 = 0
    private var events: Ring
    private var details: Ring

    public init(eventCapacity: Int = defaultEventCapacity,
                detailCapacity: Int = defaultDetailCapacity,
                maximumLineLength: Int = defaultMaximumLineLength) {
        events = Ring(capacity: max(1, eventCapacity))
        details = Ring(capacity: max(1, detailCapacity))
        self.maximumLineLength = max(8, maximumLineLength)
    }

    @discardableResult
    public mutating func append(_ kind: LogEntry.Kind, _ text: String, date: Date = Date()) -> LogEntry {
        lastSequence += 1
        let entry = LogEntry(sequence: lastSequence, date: date, kind: kind,
                             text: Self.truncated(text, maximumBytes: maximumLineLength))
        switch kind {
        case .event: events.append(entry)
        case .detail: details.append(entry)
        }
        return entry
    }

    /// The number of entries held.
    public var count: Int { events.count + details.count }

    /// The sequence number of the oldest entry held, or nil when empty.
    public var oldestSequence: UInt64? {
        switch (events.first?.sequence, details.first?.sequence) {
        case let (a?, b?): return min(a, b)
        case let (a, b): return a ?? b
        }
    }

    /// All entries held, oldest first.
    public var entries: [LogEntry] {
        entries(after: 0, limit: Int.max).entries
    }

    /// Up to `limit` entries with a sequence number above `sequence`, oldest first, and
    /// whether more follow.
    public func entries(after sequence: UInt64, limit: Int) -> (entries: [LogEntry], hasMore: Bool) {
        var e = events.firstIndex(after: sequence)
        var d = details.firstIndex(after: sequence)
        var result: [LogEntry] = []
        result.reserveCapacity(min(max(0, limit), events.count - e + details.count - d))
        while result.count < limit {
            if e < events.count, d < details.count {
                if events[e].sequence < details[d].sequence {
                    result.append(events[e]); e += 1
                } else {
                    result.append(details[d]); d += 1
                }
            } else if e < events.count {
                result.append(events[e]); e += 1
            } else if d < details.count {
                result.append(details[d]); d += 1
            } else {
                break
            }
        }
        return (result, e < events.count || d < details.count)
    }

    /// `text` cut to at most `maximumBytes` bytes of UTF-8 on a scalar boundary, with an
    /// ellipsis when cut.
    static func truncated(_ text: String, maximumBytes: Int) -> String {
        if text.utf8.count <= maximumBytes { return text }
        let ellipsis = "\u{2026}"
        let budget = maximumBytes - ellipsis.utf8.count
        var bytes = 0
        var end = text.unicodeScalars.startIndex
        for index in text.unicodeScalars.indices {
            let length = UTF8.width(text.unicodeScalars[index])
            if bytes + length > budget { break }
            bytes += length
            end = text.unicodeScalars.index(after: index)
        }
        return String(text.unicodeScalars[..<end]) + ellipsis
    }

    /// A fixed-capacity ring of entries in sequence order.
    private struct Ring: Sendable {
        let capacity: Int
        private var storage: [LogEntry] = []
        private var head = 0

        init(capacity: Int) {
            self.capacity = capacity
        }

        var count: Int { storage.count }
        var first: LogEntry? { storage.isEmpty ? nil : self[0] }

        subscript(index: Int) -> LogEntry {
            storage[(head + index) % storage.count]
        }

        mutating func append(_ entry: LogEntry) {
            if storage.count < capacity {
                storage.append(entry)
            } else {
                storage[head] = entry
                head = (head + 1) % capacity
            }
        }

        /// The index of the first entry with a sequence number above `sequence`.
        func firstIndex(after sequence: UInt64) -> Int {
            var low = 0
            var high = count
            while low < high {
                let middle = (low + high) / 2
                if self[middle].sequence <= sequence { low = middle + 1 } else { high = middle }
            }
            return low
        }
    }
}

// MARK: - Snapshot

/// The log of one session, as written to a file when the session ends.
public struct LogSnapshot: Codable, Equatable, Sendable {
    public static let formatVersion = 1

    public var profileName: String
    public var sessionStart: Date
    public var entries: [LogEntry]

    public init(profileName: String, sessionStart: Date, entries: [LogEntry]) {
        self.profileName = profileName
        self.sessionStart = sessionStart
        self.entries = entries
    }

    /// Writes the snapshot atomically: a reader sees the old file or the new one. Creates
    /// the folder if it is missing, as a container's Library/Caches may be.
    public func write(to url: URL) throws {
        let data = try VersionedCoding.encode(self, version: Self.formatVersion)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Reads a snapshot; nil if the file is missing, damaged or of another version.
    public static func read(from url: URL) -> LogSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return VersionedCoding.decode(LogSnapshot.self, from: data, version: formatVersion)
    }
}
