import Foundation

/// What "Get Now Playing on Mac" gives back (14 December 2026): the Mac's
/// song and state as the relay last heard them, and whether that's current.
///
/// It's read-only and never sends anything to the Mac. While the Mac is
/// connected the relay has every change it would show, so what it holds is
/// current even if nothing has changed for minutes. While the Mac is asleep,
/// closed or offline, it holds the last state the Mac sent: the song is kept,
/// as the last one known, but the state says Unavailable, `isCurrent` is
/// false, and the position is where the Mac last was, not where it would be
/// now. Old playback is never reported as if it were still happening.
public struct MacNowPlayingReport: Equatable, Sendable {
    /// The state Shortcuts shows. Raw values are a saved-shortcut contract.
    public enum State: String, Sendable, CaseIterable {
        case playing
        case paused
        /// Music is open with nothing playing, or stopped.
        case stopped
        case musicNotOpen
        /// Second Chair on the Mac isn't allowed to control Music.
        case needsPermission
        /// Not known now: the Mac isn't connected, or Music couldn't be read.
        case unavailable
    }

    /// Where the Mac is. Raw values are a saved-shortcut contract.
    public enum MacStatus: String, Sendable, CaseIterable {
        case connected
        case asleep
        /// Second Chair isn't open on the Mac.
        case closed
        /// Not heard from for another reason: no connection, or a lost one.
        case offline
    }

    public var title: String?
    public var artist: String?
    public var album: String?
    public var state: State
    /// The state the Mac last sent, current or not: what Siri's sentence
    /// about a Mac that's away describes. Never shown as `state`.
    public var lastKnownState: State?
    public var position: TimeInterval?
    public var duration: TimeInterval?
    /// 0 to 100, when the song's length is known.
    public var progress: Int?
    /// Music's own volume on the Mac, 0 to 100.
    public var volume: Int?
    /// The song in Apple Music, when the Mac knows its catalogue ID.
    public var appleMusicURL: URL?
    public var macStatus: MacStatus
    /// When the Mac's state was captured. Nil when it has never sent one.
    public var lastUpdated: Date?
    public var isCurrent: Bool
    /// For the cover in the phone's cache. Internal: never shown to users.
    public var artworkID: String?

    public init(title: String? = nil, artist: String? = nil, album: String? = nil, state: State, lastKnownState: State? = nil,
                position: TimeInterval? = nil, duration: TimeInterval? = nil, progress: Int? = nil, volume: Int? = nil,
                appleMusicURL: URL? = nil, macStatus: MacStatus, lastUpdated: Date? = nil, isCurrent: Bool, artworkID: String? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.state = state
        self.lastKnownState = lastKnownState
        self.position = position
        self.duration = duration
        self.progress = progress
        self.volume = volume
        self.appleMusicURL = appleMusicURL
        self.macStatus = macStatus
        self.lastUpdated = lastUpdated
        self.isCurrent = isCurrent
        self.artworkID = artworkID
    }

    public var hasSong: Bool { title != nil }

    /// From the relay's state. `now` is for the position of a playing song.
    public static func from(_ session: SessionState, now: Date = Date()) -> MacNowPlayingReport {
        let playback = session.playback
        let track = playback?.track
        let macStatus = status(of: session)
        let sent = playback.map { state(for: $0.state) } ?? .stopped
        // Music couldn't be read: as unknown as a Mac that's away.
        let isCurrent = session.macConnected && sent != .unavailable
        let duration = track.map(\.duration).flatMap { $0 > 0 ? $0 : nil }
        var position = playback.map { max(0, $0.elapsedTime) }
        if isCurrent, let playback, playback.state == .playing, let at = position {
            // Where it is now, from where it was when captured: only while current.
            position = at + max(0, now.timeIntervalSince(playback.capturedAt))
        }
        if let duration, let at = position { position = min(at, duration) }
        if track == nil { position = nil }
        let progress: Int? = if let duration, let at = position { Int((at / duration * 100).rounded()) } else { nil }
        return MacNowPlayingReport(
            title: nonEmpty(track?.title),
            artist: nonEmpty(track?.artist),
            album: nonEmpty(track?.album),
            state: isCurrent ? sent : .unavailable,
            lastKnownState: playback == nil ? nil : sent,
            position: position,
            duration: duration,
            progress: progress.map { min(max($0, 0), 100) },
            volume: playback?.volume.map { Int((min(max($0, 0), 1) * 100).rounded()) },
            appleMusicURL: appleMusicURL(for: track?.catalogID),
            macStatus: macStatus,
            lastUpdated: playback?.capturedAt,
            isCurrent: isCurrent,
            artworkID: nonEmpty(track?.artworkID)
        )
    }

    /// `https://music.apple.com/song/<id>`, as the Mac's ListenBrainz
    /// submissions link a song; Apple Music picks the person's storefront.
    static func appleMusicURL(for catalogID: String?) -> URL? {
        guard let catalogID, !catalogID.isEmpty, catalogID.allSatisfy(\.isNumber) else { return nil }
        return URL(string: "https://music.apple.com/song/\(catalogID)")
    }

    static func status(of session: SessionState) -> MacStatus {
        guard !session.macConnected else { return .connected }
        switch session.macAway {
        case .asleep?: return .asleep
        case .quit?: return .closed
        default: return .offline
        }
    }

    static func state(for state: PlaybackState) -> State {
        switch state {
        case .playing: .playing
        case .paused: .paused
        case .stopped: .stopped
        case .notRunning: .musicNotOpen
        case .automationDenied: .needsPermission
        case .error: .unavailable
        }
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    // MARK: Words

    /// “Low Sun” by Drift Hotel, or “Low Sun” without an artist.
    public var songPhrase: String? {
        guard let title else { return nil }
        return artist.map { "“\(title)” by \($0)" } ?? "“\(title)”"
    }

    /// One or two sentences for Siri and the action's result, from the same
    /// report the properties come from.
    public var summary: String {
        if isCurrent {
            switch state {
            case .playing: return songPhrase.map { "\($0) is playing on your Mac." } ?? "Your Mac is playing."
            case .paused: return songPhrase.map { "Your Mac is paused on \($0)." } ?? "Your Mac is paused."
            case .stopped: return "Nothing is playing on your Mac."
            case .musicNotOpen: return "Music isn’t open on your Mac."
            case .needsPermission: return "Second Chair on your Mac needs permission to control Music. Allow it in System Settings on your Mac."
            case .unavailable: return "Second Chair couldn’t read Music on your Mac just now."
            }
        }
        let away: String = switch macStatus {
        case .asleep: "Your Mac is asleep."
        case .closed: "Second Chair isn’t open on your Mac."
        case .offline, .connected: macStatus == .connected ? "Second Chair couldn’t read Music on your Mac just now." : "Your Mac isn’t connected."
        }
        guard let song = songPhrase else { return away }
        return lastKnownState == .playing ? "\(away) The last song playing was \(song)." : "\(away) The last song was \(song)."
    }
}
