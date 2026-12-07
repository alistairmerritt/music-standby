/// A small cache in memory that forgets the least recently used entry past
/// its limit (5 December 2026). Add to Library keeps its Apple Music lookups
/// here, so a song played again (Repeat, going back, an album heard twice)
/// isn't asked about twice. Nothing is written anywhere: it ends with the app.
public struct RecentCache<Key: Hashable, Value> {
    public let limit: Int
    private var values: [Key: Value] = [:]
    /// Least recently used first.
    private var order: [Key] = []

    public init(limit: Int) {
        precondition(limit > 0)
        self.limit = limit
    }

    public var count: Int { values.count }

    /// The value, which becomes the most recently used.
    public mutating func value(for key: Key) -> Value? {
        guard let value = values[key] else { return nil }
        touch(key)
        return value
    }

    public mutating func insert(_ value: Value, for key: Key) {
        values[key] = value
        touch(key)
        while order.count > limit {
            values[order.removeFirst()] = nil
        }
    }

    private mutating func touch(_ key: Key) {
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
    }
}
