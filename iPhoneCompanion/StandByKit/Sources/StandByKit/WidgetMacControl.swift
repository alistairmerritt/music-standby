import Foundation

/// A widget button's command to the Mac (13 December 2026): play or pause,
/// next, previous, or a fresh look.
///
/// It runs in the widget extension, not the app: straight to the relay with
/// the pairing's credential, as the Now Playing extension does, so it works
/// whether the app is running, suspended or closed. It reads the relay
/// first (a widget's picture may be old), sends under the session it read,
/// then reads again until the Mac's own result arrives, so the widget then
/// shows what the Mac did rather than what was asked. If the result doesn't
/// arrive in time, it says so: the widget shows the state it last read, never
/// a guess.
public struct WidgetMacControl: Sendable {
    public typealias Client = CommandSender & SessionReading

    public enum Command: String, Sendable, CaseIterable {
        case playPause
        case next
        case previous
        /// Reads the relay and sends nothing: "Check Again".
        case refresh
    }

    /// The Mac isn't connected, so nothing was sent. Carries the relay's
    /// state, so the widget can say where the Mac is (asleep, quit, lost)
    /// rather than keep showing it playing beside an error (seen in the
    /// simulator, 13 December 2026).
    public struct MacAway: Error, Sendable {
        public let state: SessionState
    }

    public struct Outcome: Sendable, Equatable {
        /// The relay's state after the command: the Mac's result when `confirmed`.
        public var state: SessionState
        /// Whether the Mac's state after the command was seen.
        public var confirmed: Bool
    }

    /// The Mac acknowledges when Music takes a command and re-reads it about
    /// 0.4 s later. Under two seconds in all, well inside an intent's time.
    public static let resultWaits: [TimeInterval] = [0.5, 0.6, 0.8]
    public static let readTimeout: TimeInterval = 4

    private let client: any Client
    /// For the next song's artwork, when the command changed the song.
    private let artwork: (any ArtworkFetching)?
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let waits: [TimeInterval]

    public init(client: any Client, artwork: (any ArtworkFetching)? = nil, now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
                waits: [TimeInterval] = WidgetMacControl.resultWaits) {
        self.client = client
        self.artwork = artwork
        self.now = now
        self.sleep = sleep
        self.waits = waits
    }

    /// From the pairing on this device, as the Now Playing extension makes it.
    public static func paired(credentials: any CredentialStore, http: any HTTPSending = URLSessionHTTP(reuseConnections: false)) throws -> WidgetMacControl {
        guard let credential = try credentials.load() else { throw TransportError.notPaired }
        let client = RelayClient(credential: credential, http: http, artworkPolicy: .forExtension)
        return WidgetMacControl(client: client, artwork: client)
    }

    public func perform(_ command: Command) async throws -> Outcome {
        let state = try await client.fetchSession(timeout: Self.readTimeout)
        guard command != .refresh else { return Outcome(state: state, confirmed: true) }
        let kind: CommandKind = switch command {
        case .playPause: state.playback?.state == .playing ? .pause : .play
        case .next: .next
        case .previous: .previous
        case .refresh: .play // unreachable
        }
        return try await send(after: state) { RemoteCommand(kind: kind, issuedAt: $0) }
    }

    /// Plays a song from Up Next, named as the widget showed it (14 December
    /// 2026). The command carries the song's title and catalogue ID as well as
    /// its place, so if Up Next has moved since the widget's read, the Mac
    /// plays that song where it is now, or answers `queue_changed` when it's
    /// gone: never a different song.
    public func playFromUpNext(_ song: WidgetUpNext.Song) async throws -> Outcome {
        let state = try await client.fetchSession(timeout: Self.readTimeout)
        guard state.macConnected else { throw MacAway(state: state) }
        guard state.playback?.queueControls == true else { throw TransportError.commandRejected(.unavailable) }
        return try await send(after: state) {
            .playQueueItem(at: song.position, title: song.title, catalogID: song.catalogID, issuedAt: $0)
        }
    }

    /// Sends under the session `state` names, then waits for the Mac's result.
    private func send(after read: SessionState,
                      _ make: @Sendable (Date) -> RemoteCommand) async throws -> Outcome {
        var state = read
        guard state.macConnected else { throw MacAway(state: state) }
        guard state.playback?.track != nil else { throw TransportError.commandRejected(.noSession) }
        let ack: CommandAck
        do {
            ack = try await client.send(make(now()), sessionID: state.sessionID)
        } catch TransportError.commandRejected(.sessionMismatch) {
            // The relay moved to another session since the read: once more.
            state = try await client.fetchSession(timeout: Self.readTimeout)
            ack = try await client.send(make(now()), sessionID: state.sessionID)
        }
        guard ack.accepted else { throw TransportError.commandRejected(ack.error?.code ?? .commandFailed) }
        // The command has worked by now. Failing to see its result changes nothing.
        for wait in waits {
            do { try await sleep(wait) } catch { break }
            guard let fresh = try? await client.fetchSession(timeout: Self.readTimeout) else { continue }
            state = fresh
            if Self.revision(of: fresh) > ack.revision { return Outcome(state: fresh, confirmed: true) }
        }
        return Outcome(state: state, confirmed: false)
    }

    /// Puts the song's artwork in the shared cache if it isn't there, so the
    /// widget can draw the song the command moved to. Failing is fine: the
    /// widget draws no cover, and the Now Playing extension fetches it too.
    public func cacheArtwork(for state: SessionState, in container: SharedContainer) async {
        guard let artwork, let track = state.attributes?.track, !track.artworkID.isEmpty,
              !MockArtwork.isMockID(track.artworkID) else { return }
        let store = ArtworkStore(container: container, fetcher: artwork)
        guard !store.isCached(id: track.artworkID) else { return }
        _ = try? await store.resolve(id: track.artworkID, remoteURL: track.artworkURL)
    }

    static func revision(of state: SessionState) -> UInt64 {
        max(state.playback?.revision ?? 0, state.attributes?.revision ?? 0)
    }

    /// Short words for a widget, where the full sentence doesn't fit.
    public static func message(for error: any Error) -> String {
        switch error {
        case TransportError.notPaired: "Pair in Second Chair"
        case TransportError.notConnected, is MacAway: "Mac isn’t connected"
        case TransportError.commandRejected(.noSession): "Nothing to play on Mac"
        case TransportError.commandRejected(.queueChanged): "No longer in Up Next"
        case TransportError.commandRejected(.unavailable): "Mac can’t do that now"
        case TransportError.macUnreachable: "Mac didn’t answer"
        case TransportError.timedOut, TransportError.network: "iPhone is offline"
        case TransportError.rateLimited: "Try again in a moment"
        default: "Mac didn’t respond"
        }
    }
}
