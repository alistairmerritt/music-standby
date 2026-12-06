import Foundation
import os

/// A listening service (5 December 2026). ListenBrainz is built
/// (`ListenBrainz`, 6 December 2026); Last.fm waits on its terms, which are
/// the app owner's to agree to.
public protocol ScrobbleProvider: Sendable {
    /// For the status line and logs.
    var name: String { get }
    /// The most listens one request takes: Last.fm 50, ListenBrainz 1,000.
    var batchLimit: Int { get }
    /// Shows the song as playing now. Best effort: never queued or retried.
    func nowPlaying(_ track: ListenTrack) async throws
    /// Sends listens. Returns the IDs the service took but chose not to
    /// count (too old, or a song it won't accept). Those aren't sent again.
    /// Throws a `ScrobbleError`; anything else counts as `.tryAgainLater`.
    func submit(_ listens: [Listen]) async throws -> Set<String>
}

public enum ScrobbleError: Error, Equatable, Sendable {
    /// Offline, the service is down, or it asked to slow down: try again
    /// later, after `after` seconds when it said.
    case tryAgainLater(after: TimeInterval?)
    /// The sign-in no longer works (revoked or expired). Nothing more is
    /// sent until the user signs in again; the queue is kept.
    case signInAgain
    /// The service won't take this request as it is. One bad listen
    /// mustn't hold up the rest, so they're sent singly to find it.
    case refused
}

/// Sends the queue to one service, one request at a time, keeping
/// everything until the service has it (5 December 2026). The caller saves
/// the ledger after each change (`onChange`) and calls `flush` when a listen
/// is queued, on a timer, on waking and when the network returns.
public actor ScrobbleSubmitter {
    public enum Status: Equatable, Sendable {
        case idle
        case sending
        /// Will try again at this time.
        case waiting(until: Date)
        case needsSignIn
    }

    public private(set) var ledger: ListenLedger
    public private(set) var status: Status = .idle
    private let provider: any ScrobbleProvider
    private let now: @Sendable () -> Date
    private let onChange: @Sendable (ListenLedger) -> Void
    private var failures = 0
    /// After a batch was refused, its listens go one at a time to find the
    /// bad one; this many are left to go singly.
    private var singlesLeft = 0
    /// Listens refused on their own while looking for the bad one. Dropped
    /// only once the service has taken something else: a service refusing
    /// everything (a bad key, say) is the service's fault, not theirs, and
    /// the queue is kept.
    private var suspects: Set<String> = []
    private var acceptedSinceRefusal = false
    private var isFlushing = false
    /// Set on disconnecting, or a new token: nothing more is sent, not even
    /// the rest of a flush under way (review, 6 December 2026).
    private var stopped = false
    /// The request under way, so stopping can cancel it.
    private var inFlight: Task<Set<String>, any Error>?

    /// Waits after failures: 1, 2, 4… minutes, up to an hour.
    static func backoff(failures: Int) -> TimeInterval {
        min(60 * pow(2, Double(max(0, failures - 1))), 3600)
    }

    public init(provider: any ScrobbleProvider, ledger: ListenLedger, now: @escaping @Sendable () -> Date = Date.init,
                onChange: @escaping @Sendable (ListenLedger) -> Void = { _ in }) {
        self.provider = provider
        self.ledger = ledger
        self.now = now
        self.onChange = onChange
    }

    /// Queues a listen. False when the same play was queued already.
    @discardableResult
    public func record(_ listen: Listen) -> Bool {
        let added = ledger.add(listen)
        if added { onChange(ledger) }
        return added
    }

    /// Sends nothing more, and cancels a request under way. One the service
    /// has already received may still count there: nothing can take it back.
    public func stop() {
        stopped = true
        inFlight?.cancel()
    }

    public func nowPlaying(_ track: ListenTrack) async {
        guard !stopped, status != .needsSignIn else { return }
        do {
            try await provider.nowPlaying(track)
        } catch ScrobbleError.signInAgain {
            status = .needsSignIn
        } catch {
            // Playing-now only matters this minute: dropped, not retried.
        }
    }

    /// The bad listens found, once the service has shown it takes others.
    private func dropSuspects() {
        guard !suspects.isEmpty, acceptedSinceRefusal else { return }
        listeningLog.error("dropped \(self.suspects.count, privacy: .public) listens the service refused while taking others")
        ledger.remove(suspects)
        suspects = []
    }

    /// After signing in again.
    public func signedIn() {
        if status == .needsSignIn { status = .idle }
        failures = 0
    }

    /// Sends what's waiting, oldest first, until the queue is empty or the
    /// service fails. Only one at a time: a call while one is running
    /// returns at once, and the running one picks up what was queued since.
    public func flush() async {
        guard !isFlushing, !stopped, status != .needsSignIn else { return }
        if case .waiting(let until) = status, now() < until { return }
        isFlushing = true
        defer { isFlushing = false }
        let before = ledger.pending.count
        ledger.prune(now: now())
        if ledger.pending.count < before {
            listeningLog.log("dropped \(before - self.ledger.pending.count, privacy: .public) listens waiting over 14 days")
        }
        while !stopped {
            let waiting = ledger.pending.filter { !suspects.contains($0.id) }
            guard !waiting.isEmpty else { break }
            let batch = Array(waiting.prefix(singlesLeft > 0 ? 1 : max(1, provider.batchLimit)))
            status = .sending
            let outcome: ScrobbleError?
            do {
                let provider = provider
                let request = Task { try await provider.submit(batch) }
                inFlight = request
                defer { inFlight = nil }
                _ = try await request.value
                outcome = nil
            } catch let error as ScrobbleError {
                outcome = error
            } catch {
                outcome = .tryAgainLater(after: nil)
            }
            switch outcome {
            case nil:
                // Counted or not, the service has them: off the queue.
                ledger.remove(Set(batch.map(\.id)))
                listeningLog.log("sent \(batch.count, privacy: .public); \(self.ledger.pending.count, privacy: .public) waiting")
                acceptedSinceRefusal = true
                failures = 0
                singlesLeft = max(0, singlesLeft - 1)
                dropSuspects()
                onChange(ledger)
            case .tryAgainLater(let after)?:
                failures += 1
                let wait = max(after ?? 0, Self.backoff(failures: failures))
                listeningLog.log("not sent; trying again in \(Int(wait), privacy: .public) s (failure \(self.failures, privacy: .public))")
                status = .waiting(until: now().addingTimeInterval(wait))
                return
            case .signInAgain?:
                listeningLog.error("the token is no longer accepted; \(self.ledger.pending.count, privacy: .public) waiting")
                status = .needsSignIn
                return
            case .refused?:
                listeningLog.log("refused \(batch.count == 1 ? "a listen" : "a batch of \(batch.count)", privacy: .public)\(batch.count == 1 ? ", set aside" : "; sending one at a time", privacy: .public)")
                if batch.count > 1 {
                    singlesLeft = batch.count
                    acceptedSinceRefusal = false
                } else {
                    suspects.insert(batch[0].id)
                    singlesLeft = max(0, singlesLeft - 1)
                }
            }
        }
        if !suspects.isEmpty {
            if acceptedSinceRefusal {
                dropSuspects()
                onChange(ledger)
            } else {
                // Everything refused: kept, and tried again later.
                listeningLog.log("every listen refused; all kept, and tried again later")
                suspects = []
                singlesLeft = 0
                failures += 1
                status = .waiting(until: now().addingTimeInterval(Self.backoff(failures: failures)))
                return
            }
        }
        singlesLeft = 0
        status = .idle
    }
}
