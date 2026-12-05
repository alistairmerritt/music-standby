import Foundation

/// The listens waiting to be sent, and what's needed so none is sent twice
/// (5 December 2026). Saved as one file with the play in progress
/// (`ListeningFile`), so a relaunch, a crash or a night offline loses nothing.
///
/// Optionally keeps a private history of what was listened to, on this Mac
/// only, for as long as the user chooses. Off unless turned on.
public struct ListenLedger: Codable, Equatable, Sendable {
    /// Waiting to be sent, oldest first.
    public private(set) var pending: [Listen] = []
    /// Every listen queued in the last `keepFor`, by ID, for spotting a second
    /// copy of the same play. Not the history: only IDs and times.
    private(set) var seen: [String: Seen] = [:]
    /// Listens kept on this Mac for `historyRetention`; empty when that's nil.
    public private(set) var history: [Listen] = []
    /// How long to keep `history`. Nil keeps none (the default).
    public var historyRetention: TimeInterval? {
        didSet { if historyRetention == nil { history = [] } }
    }

    struct Seen: Codable, Equatable, Sendable {
        var trackID: String
        var startedAt: Date
    }

    /// Last.fm refuses listens older than 14 days, so older ones aren't kept waiting.
    public static let keepFor: TimeInterval = 14 * 86_400
    /// Two listens of the same song starting this close are the same play
    /// (a start time worked out a second apart after a relaunch).
    static let sameStartWithin: TimeInterval = 10
    /// A bound on the queue, past any real week offline (about 10 hours of
    /// music a day for 14 days). The oldest go first.
    public static let mostPending = 3_000

    public init(historyRetention: TimeInterval? = nil) {
        self.historyRetention = historyRetention
    }

    /// Queues a listen. False when it's the same play as one already queued.
    @discardableResult
    public mutating func add(_ listen: Listen) -> Bool {
        guard seen[listen.id] == nil else { return false }
        let near = seen.values.contains {
            $0.trackID == listen.track.trackID && abs($0.startedAt.timeIntervalSince(listen.startedAt)) < Self.sameStartWithin
        }
        guard !near else { return false }
        seen[listen.id] = Seen(trackID: listen.track.trackID, startedAt: listen.startedAt)
        Self.insert(listen, into: &pending)
        if pending.count > Self.mostPending { pending.removeFirst(pending.count - Self.mostPending) }
        if historyRetention != nil { Self.insert(listen, into: &history) }
        return true
    }

    /// In order of start; listens nearly always arrive in order, so this
    /// looks only at the end.
    private static func insert(_ listen: Listen, into list: inout [Listen]) {
        let index = list.lastIndex { $0.startedAt <= listen.startedAt }.map { $0 + 1 } ?? 0
        list.insert(listen, at: index)
    }

    /// The oldest waiting listens, at most `limit`.
    public func next(_ limit: Int) -> [Listen] {
        Array(pending.prefix(max(0, limit)))
    }

    /// Takes listens off the queue: sent, or refused for good. They stay
    /// `seen`, so the same play isn't queued again.
    public mutating func remove(_ ids: Set<String>) {
        pending.removeAll { ids.contains($0.id) }
    }

    /// Drops what no service would take any more, and history past its time.
    public mutating func prune(now: Date) {
        let oldest = now.addingTimeInterval(-Self.keepFor)
        pending.removeAll { $0.startedAt < oldest }
        seen = seen.filter { $0.value.startedAt >= oldest }
        if let historyRetention {
            let kept = now.addingTimeInterval(-historyRetention)
            history.removeAll { $0.startedAt < kept }
        }
    }

    /// Forgets the history now, as Clear History would. The queue is kept.
    public mutating func clearHistory() {
        history = []
    }
}

/// The ledger and the play in progress, as one JSON file. Written whole
/// each time, atomically, so a crash mid-write leaves the last good copy.
public struct ListeningFile: Sendable {
    public struct Contents: Codable, Equatable, Sendable {
        public var ledger: ListenLedger
        public var play: ListenTracker.Play?

        public init(ledger: ListenLedger = ListenLedger(), play: ListenTracker.Play? = nil) {
            self.ledger = ledger
            self.play = play
        }
    }

    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// Nil when there's no file yet, or it can't be read (then it's started afresh).
    public func load() -> Contents? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? Self.decoder.decode(Contents.self, from: data)
    }

    public func save(_ contents: Contents) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder.encode(contents).write(to: url, options: .atomic)
    }

    /// Removes the file: Disconnect, or turning listening off.
    public func erase() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}
