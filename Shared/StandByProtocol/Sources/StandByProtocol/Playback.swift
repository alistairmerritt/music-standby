import Foundation

/// What Music.app is doing, as the Mac reports it. Raw values match the
/// prototype's `musicprobe.sh` JSON.
public enum PlaybackState: String, Codable, Sendable, CaseIterable {
    case playing
    case paused
    /// Music is running with nothing loaded, or playback was stopped.
    case stopped
    /// Music.app is not running. The Mac never launches it to find out.
    case notRunning = "not_running"
    /// AppleScript error -1743. Lasts until the user allows the companion in
    /// System Settings → Privacy & Security → Automation.
    case automationDenied = "automation_denied"
    /// Music is running but could not be read. Usually transient.
    case error

    public var isPlaying: Bool { self == .playing }

    /// Whether an open listening session survives this state. A pause or a
    /// one-off read error does not end listening; a stop, a quit or a refused
    /// permission does.
    public var continuesSession: Bool {
        switch self {
        case .playing, .paused, .error: true
        case .stopped, .notRunning, .automationDenied: false
        }
    }
}

/// One snapshot of the Mac's playback, sent whenever something visible changes.
///
/// Keeps every field of the iOS app's temporary `PlaybackMessage`, so existing
/// call sites compile unchanged, and adds `state`, `listeningSessionID` and
/// `detail`. JSON without `state` (the temporary contract) still decodes.
public struct PlaybackMessage: Codable, Equatable, Sendable {
    /// Strictly increasing for one Mac, across restarts of the companion app.
    /// See `RevisionCounter`. A re-send of an unchanged snapshot may repeat it.
    public var revision: UInt64
    public var state: PlaybackState
    /// Playback position in seconds at `capturedAt`.
    public var elapsedTime: TimeInterval
    /// When `elapsedTime` was read. Receivers extrapolate from here while playing.
    public var capturedAt: Date
    /// Nil when nothing is loaded, including whenever Music is not running.
    public var track: TrackMetadata?
    public var canGoNext: Bool
    public var canGoPrevious: Bool
    /// One run of listening: minted when playback starts with no session open,
    /// kept across track changes and pauses, cleared on stop or quit. Not the
    /// song (that is `track.id`) and not the relay's Now Playing session id.
    public var listeningSessionID: UUID?
    /// Diagnostic text for `.automationDenied` and `.error`. Never shown raw to
    /// a user on the phone.
    public var detail: String?
    /// Music's own output volume, 0 to 1. Nil from a Mac that doesn't report it.
    /// Added 11 November 2026, with `outputs`.
    public var volume: Double?
    /// Where Music can play to, and where it is playing now. Nil when unknown.
    public var outputs: [AudioOutput]?
    /// What Music will play after `track`, in order: at most `upNextLimit`
    /// songs. Nil when the Mac can't read it (see `TrackMetadata.catalogID`).
    /// Read with the song, and again every 15 s: on its own it isn't a
    /// visible change (see `hasVisibleChange`), or every reordering would
    /// cost the phone a push, so since 5 December 2026 a Mac re-sends an
    /// edited Up Next at the same revision (PROTOCOL.md §3). Added 12
    /// November 2026.
    public var upNext: [QueuedTrack]?
    /// Whether the Mac is connected to Music as a remote (its menu's Connect
    /// to Music…), which Continue Listening needs: without it the Mac sends
    /// no catalogue IDs or Up Next. The iPhone app shows it beside the Mac's
    /// status. Nil from a Mac before 16 November 2026.
    public var musicConnection: MusicConnection?
    /// The library playlist `track` plays from, when Up Next is the rest of
    /// it in order: not shuffled, and nothing added with Play Next ahead of
    /// it. Continue on iPhone then plays the playlist itself rather than the
    /// 25 songs of `upNext`. Nil otherwise, and from a Mac before 17 November
    /// 2026. Read with `upNext`, so it lags as `upNext` does.
    public var playlist: PlaylistPlace?
    /// The library album `track` plays from, when Up Next is the rest of it,
    /// in order or shuffled (`shuffled`). Added 17 November 2026.
    public var album: AlbumPlace?
    /// True when the Mac shuffles its whole library. Added 17 November 2026.
    public var shuffledLibrary: Bool?
    /// True when Up Next comes from outside the library: an Apple Music
    /// playlist or album that isn't in it, or a station. The Mac can't say
    /// which (Music doesn't name them), so the phone looks in Apple Music's
    /// recently played, which is account-wide. Added 17 November 2026.
    public var fromAppleMusic: Bool?
    /// Music's repeat setting. Added 17 November 2026.
    public var repeatMode: RepeatMode?
    /// Music's shuffle setting. Added 17 November 2026, for an Apple Music
    /// source (`fromAppleMusic`), when a library playlist or album said so
    /// in its place. A Mac that sends `queueControls` sends it whenever it
    /// reads Music's queue, for the queue's Shuffle button (7 December 2026).
    public var shuffled: Bool?
    /// When the Mac began playing from Apple Music outside its library, with
    /// `fromAppleMusic`. Apple Music's recently played, which the phone
    /// reads to tell what that is, took 25–40 s to list a station the Mac
    /// had started (17 November 2026), and named the one before meanwhile.
    public var appleMusicSince: Date?
    /// True when the Mac takes the queue's commands: `playQueueItem`,
    /// `setShuffle`, `setRepeat` and `clearUpNext`. Sent with `upNext`, so
    /// only while the Mac can read Music's queue. Added 7 December 2026.
    public var queueControls: Bool?
    /// Where Autoplay's songs begin in `upNext`, from 0: Music's Clear
    /// leaves them, and tops them up again. Absent when none are in it.
    /// Added 7 December 2026.
    public var autoplayFrom: Int?
    /// False when Music won't change its shuffle or repeat for what's
    /// playing: in Autoplay it takes the request and changes nothing (7
    /// December 2026). Sent with `queueControls`; absent means it can.
    public var canShuffle: Bool?
    public var canRepeat: Bool?

    /// The most `upNext` entries a Mac sends.
    public static let upNextLimit = 25

    /// Encoded for the temporary contract and for JavaScript readers. Always
    /// equal to `state == .playing`.
    public var isPlaying: Bool { state.isPlaying }

    public init(revision: UInt64, state: PlaybackState, elapsedTime: TimeInterval, capturedAt: Date, track: TrackMetadata?,
                canGoNext: Bool, canGoPrevious: Bool, listeningSessionID: UUID? = nil, detail: String? = nil,
                volume: Double? = nil, outputs: [AudioOutput]? = nil, upNext: [QueuedTrack]? = nil,
                musicConnection: MusicConnection? = nil, playlist: PlaylistPlace? = nil, album: AlbumPlace? = nil,
                shuffledLibrary: Bool? = nil, fromAppleMusic: Bool? = nil, repeatMode: RepeatMode? = nil, shuffled: Bool? = nil,
                appleMusicSince: Date? = nil, queueControls: Bool? = nil, autoplayFrom: Int? = nil,
                canShuffle: Bool? = nil, canRepeat: Bool? = nil) {
        self.revision = revision
        self.state = state
        self.elapsedTime = elapsedTime
        self.capturedAt = capturedAt
        self.track = track
        self.canGoNext = canGoNext
        self.canGoPrevious = canGoPrevious
        self.listeningSessionID = listeningSessionID
        self.detail = detail
        self.volume = volume
        self.outputs = outputs
        self.upNext = upNext
        self.musicConnection = musicConnection
        self.playlist = playlist
        self.album = album
        self.shuffledLibrary = shuffledLibrary
        self.fromAppleMusic = fromAppleMusic
        self.repeatMode = repeatMode
        self.shuffled = shuffled
        self.appleMusicSince = appleMusicSince
        self.queueControls = queueControls
        self.autoplayFrom = autoplayFrom
        self.canShuffle = canShuffle
        self.canRepeat = canRepeat
    }

    /// The temporary contract's initialiser. A non-playing message with a
    /// track is `.paused`; without one it is `.stopped`.
    public init(revision: UInt64, isPlaying: Bool, elapsedTime: TimeInterval, capturedAt: Date, track: TrackMetadata?, canGoNext: Bool, canGoPrevious: Bool) {
        self.init(revision: revision, state: Self.legacyState(isPlaying: isPlaying, track: track), elapsedTime: elapsedTime,
                  capturedAt: capturedAt, track: track, canGoNext: canGoNext, canGoPrevious: canGoPrevious)
    }

    private static func legacyState(isPlaying: Bool, track: TrackMetadata?) -> PlaybackState {
        isPlaying ? .playing : (track == nil ? .stopped : .paused)
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case revision, state, isPlaying, elapsedTime, capturedAt, track, canGoNext, canGoPrevious, listeningSessionID, detail, volume, outputs,
             upNext, musicConnection, playlist, album, shuffledLibrary, fromAppleMusic, repeatMode, shuffled, appleMusicSince,
             queueControls, autoplayFrom, canShuffle, canRepeat
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = try c.decode(UInt64.self, forKey: .revision)
        elapsedTime = try c.decode(TimeInterval.self, forKey: .elapsedTime)
        capturedAt = try c.decode(Date.self, forKey: .capturedAt)
        track = try c.decodeIfPresent(TrackMetadata.self, forKey: .track)
        canGoNext = try c.decode(Bool.self, forKey: .canGoNext)
        canGoPrevious = try c.decode(Bool.self, forKey: .canGoPrevious)
        listeningSessionID = try c.decodeIfPresent(UUID.self, forKey: .listeningSessionID)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        volume = try c.decodeIfPresent(Double.self, forKey: .volume)
        outputs = try c.decodeIfPresent([AudioOutput].self, forKey: .outputs)
        upNext = try c.decodeIfPresent([QueuedTrack].self, forKey: .upNext)
        musicConnection = try c.decodeIfPresent(MusicConnection.self, forKey: .musicConnection)
        playlist = try c.decodeIfPresent(PlaylistPlace.self, forKey: .playlist)
        album = try c.decodeIfPresent(AlbumPlace.self, forKey: .album)
        shuffledLibrary = try c.decodeIfPresent(Bool.self, forKey: .shuffledLibrary)
        fromAppleMusic = try c.decodeIfPresent(Bool.self, forKey: .fromAppleMusic)
        repeatMode = try c.decodeIfPresent(RepeatMode.self, forKey: .repeatMode)
        shuffled = try c.decodeIfPresent(Bool.self, forKey: .shuffled)
        appleMusicSince = try c.decodeIfPresent(Date.self, forKey: .appleMusicSince)
        queueControls = try c.decodeIfPresent(Bool.self, forKey: .queueControls)
        autoplayFrom = try c.decodeIfPresent(Int.self, forKey: .autoplayFrom)
        canShuffle = try c.decodeIfPresent(Bool.self, forKey: .canShuffle)
        canRepeat = try c.decodeIfPresent(Bool.self, forKey: .canRepeat)
        // `state` wins when present. Without it this is the temporary contract.
        if let state = try c.decodeIfPresent(PlaybackState.self, forKey: .state) {
            self.state = state
        } else {
            state = Self.legacyState(isPlaying: try c.decode(Bool.self, forKey: .isPlaying), track: track)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(revision, forKey: .revision)
        try c.encode(state, forKey: .state)
        try c.encode(isPlaying, forKey: .isPlaying)
        try c.encode(elapsedTime, forKey: .elapsedTime)
        try c.encode(capturedAt, forKey: .capturedAt)
        try c.encodeIfPresent(track, forKey: .track)
        try c.encode(canGoNext, forKey: .canGoNext)
        try c.encode(canGoPrevious, forKey: .canGoPrevious)
        try c.encodeIfPresent(listeningSessionID, forKey: .listeningSessionID)
        try c.encodeIfPresent(detail, forKey: .detail)
        try c.encodeIfPresent(volume, forKey: .volume)
        try c.encodeIfPresent(outputs, forKey: .outputs)
        try c.encodeIfPresent(upNext, forKey: .upNext)
        try c.encodeIfPresent(musicConnection, forKey: .musicConnection)
        try c.encodeIfPresent(playlist, forKey: .playlist)
        try c.encodeIfPresent(album, forKey: .album)
        try c.encodeIfPresent(shuffledLibrary, forKey: .shuffledLibrary)
        try c.encodeIfPresent(fromAppleMusic, forKey: .fromAppleMusic)
        try c.encodeIfPresent(repeatMode, forKey: .repeatMode)
        try c.encodeIfPresent(shuffled, forKey: .shuffled)
        try c.encodeIfPresent(appleMusicSince, forKey: .appleMusicSince)
        try c.encodeIfPresent(queueControls, forKey: .queueControls)
        try c.encodeIfPresent(autoplayFrom, forKey: .autoplayFrom)
        try c.encodeIfPresent(canShuffle, forKey: .canShuffle)
        try c.encodeIfPresent(canRepeat, forKey: .canRepeat)
    }
}

/// Whether the Mac is connected to Music as a remote. An open set, like
/// `ErrorCode`: an app that doesn't know a value shows nothing for it.
public struct MusicConnection: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
    public var description: String { rawValue }

    /// Paired with Music, which answers.
    public static let connected: MusicConnection = "connected"
    /// Never paired, or unpaired on the Mac.
    public static let notConnected: MusicConnection = "not_connected"
    /// Paired, but Music has forgotten the pairing (Forget All Remotes, or a
    /// changed library): connect again.
    public static let forgotten: MusicConnection = "forgotten"
}

extension PlaybackMessage {
    /// Position at `date`: extrapolated while playing, clamped to the track.
    /// Same rule as `MacPlaybackAttributes.elapsed(at:)` on iOS.
    public func elapsed(at date: Date) -> TimeInterval {
        let running = isPlaying ? max(0, date.timeIntervalSince(capturedAt)) : 0
        let position = max(0, elapsedTime + running)
        guard let duration = track?.duration, duration > 0 else { return position }
        return min(position, duration)
    }

    /// The receiver's ordering rule: take `incoming` unless it is older. An equal
    /// revision is a re-send of the same snapshot and is harmless to apply.
    public func isSuperseded(by incoming: PlaybackMessage) -> Bool {
        incoming.revision >= revision
    }

    /// Whether `self` differs from `previous` in a way a viewer could see.
    /// Ordinary progress is not a change; a seek is, once the position moves
    /// further than `positionTolerance` from where `previous` predicts. So are
    /// a new volume and a change among the outputs.
    /// The Mac sends only on these, and the relay can coalesce on the same rule.
    public func hasVisibleChange(from previous: PlaybackMessage?, positionTolerance: TimeInterval = 2) -> Bool {
        guard let previous else { return true }
        if state != previous.state || track != previous.track || canGoNext != previous.canGoNext
            || canGoPrevious != previous.canGoPrevious || listeningSessionID != previous.listeningSessionID
            || volume != previous.volume || outputs != previous.outputs || musicConnection != previous.musicConnection {
            return true
        }
        guard track != nil, state == .playing || state == .paused else { return false }
        return abs(elapsedTime - previous.elapsed(at: capturedAt)) > positionTolerance
    }
}
