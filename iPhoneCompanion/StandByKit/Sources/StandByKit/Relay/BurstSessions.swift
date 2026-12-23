import Foundation

/// One URLSession for a burst of requests, then a fresh one. Requests while
/// another is in flight, or within `window` of the last one ending, share the
/// session (and over HTTP/2 one connection to the relay); after that the
/// session is let go, since iOS kills a suspended extension's sockets. Added
/// 16 November 2026 for the Now Playing extension's memory. Since 23 December
/// 2026 it's let go once the burst is over, not when the next one starts: until
/// then a connection stayed counted against the extension while iOS asked it
/// for the next cover.
final class BurstSessions: @unchecked Sendable {
    /// Well inside the ~2 s after which iOS was seen to kill a kept socket.
    static let defaultWindow: TimeInterval = 1

    private let lock = NSLock()
    private let window: TimeInterval
    private let now: @Sendable () -> Date
    private let make: @Sendable () -> URLSession
    private let sleep: @Sendable (TimeInterval) async -> Void
    private let released: @Sendable () -> Void
    private var session: URLSession?
    private var inFlight = 0
    private var idleSince: Date?

    init(window: TimeInterval = defaultWindow, now: @escaping @Sendable () -> Date = { Date() },
         sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
         released: @escaping @Sendable () -> Void = {},
         make: @escaping @Sendable () -> URLSession = { URLSession(configuration: URLSessionHTTP.configuration()) }) {
        self.window = window
        self.sleep = sleep
        self.released = released
        self.now = now
        self.make = make
    }

    /// The session for a request about to start. Pair with `end()`.
    func begin() -> URLSession {
        lock.withLock {
            if let session, inFlight > 0 || idleSince.map({ now().timeIntervalSince($0) < window }) == true {
                inFlight += 1
                return session
            }
            session?.finishTasksAndInvalidate()
            let fresh = make()
            session = fresh
            inFlight = 1
            idleSince = nil
            return fresh
        }
    }

    func end() {
        let over = lock.withLock {
            inFlight = max(0, inFlight - 1)
            guard inFlight == 0 else { return false }
            idleSince = now()
            return true
        }
        guard over else { return }
        Task { [window, sleep, released] in
            await sleep(window + 0.05)
            guard self.letGoIfIdle() else { return }
            // The connection closes in its own time; then what it held is given back.
            await sleep(0.2)
            released()
        }
    }

    /// Suspended meanwhile, this runs when iOS next wakes the extension: later, but no worse than before.
    private func letGoIfIdle() -> Bool {
        let old: URLSession? = lock.withLock {
            guard inFlight == 0, let idleSince, now().timeIntervalSince(idleSince) >= window else { return nil }
            defer { session = nil }
            return session
        }
        old?.finishTasksAndInvalidate()
        return old != nil
    }

    /// For tests.
    var holdsSession: Bool { lock.withLock { session != nil } }
}
