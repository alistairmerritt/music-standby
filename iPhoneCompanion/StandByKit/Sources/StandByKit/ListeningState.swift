import Foundation

// Adaptive listening (14 December 2026): Second Chair follows the person's
// listening, on the Mac or on this iPhone, instead of always the Mac.
//
// Each device's music is a `DeviceSession`: its song, playing or not, how
// current that is, and its `DeviceActivity`, which says when it last moved.
// `ListeningState.resolve` picks the primary session from them: the one
// playing, or, with neither or both playing, the one most recently made to
// play or pause. Home, the widgets and the Continue actions all read it, so
// they agree about which song they mean.
//
// Activity is meaningful playback only: a play, a pause, a skip, a seek. A
// state re-sent, a reconnection or a late push changes nothing, so the
// primary session doesn't jump about on its own.

/// Where music plays.
public enum ListeningDevice: String, Codable, Equatable, Sendable, CaseIterable {
    case mac
    case iPhone

    public var other: ListeningDevice { self == .mac ? .iPhone : .mac }

    /// The device's name as the app says it: "Mac", "iPhone".
    public var name: String { self == .mac ? "Mac" : ThisDevice.name }

    /// The SF Symbol for the device, as Home and the widgets draw it.
    public var symbol: String { self == .mac ? "laptopcomputer" : ThisDevice.symbol }
}

/// What a device's music is doing, as last seen.
public enum DevicePlayback: String, Codable, Equatable, Sendable {
    case playing
    case paused
    /// Nothing loaded to resume: Music quit on the Mac, or Apple Music here
    /// stopped at the end of its queue. The song is history.
    case stopped
}

/// How far a device's state can be trusted.
public enum DeviceFreshness: Equatable, Sendable {
    /// Current: the iPhone's own Apple Music, read just now, or the Mac over
    /// a live connection.
    case live
    /// Probably current, not confirmed: the connection to the Mac is coming
    /// back. Never said to be playing.
    case unconfirmed
    /// Known, but too long ago to say it's still so: a widget's picture past
    /// the time it can vouch for. Never said to be playing or paused.
    case stale
    /// Out of reach: the Mac asleep, quit or lost, or the relay unreachable.
    /// Its song is the last one it had.
    case unavailable(MacAway?)
}

/// A song as the sessions show it.
public struct ListeningTrack: Codable, Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    /// Apple Music's catalogue ID, when the device knows it.
    public var catalogID: String?
    public var duration: TimeInterval?

    public init(title: String, artist: String, album: String = "", catalogID: String? = nil, duration: TimeInterval? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.catalogID = catalogID
        self.duration = duration
    }

    /// The Mac's song as the relay describes it.
    public init(_ track: TrackMetadata) {
        self.init(title: track.title, artist: track.artist, album: track.album, catalogID: track.catalogID,
                  duration: track.duration > 0 ? track.duration : nil)
    }

    /// Whether `other` is the same song, by the strongest identity both
    /// have (14 December 2026): the catalogue ID when both have one, which
    /// tells a remaster from the original; otherwise the title and artist,
    /// and the album and length too when both know them, so a live take or
    /// another album's version of the same title isn't taken for it. It
    /// can't tell a song's place in a playlist from the same song elsewhere.
    public func isSameSong(as other: ListeningTrack) -> Bool {
        if let mine = catalogID, let theirs = other.catalogID { return mine == theirs }
        guard title == other.title, artist == other.artist else { return false }
        if !album.isEmpty, !other.album.isEmpty, album != other.album { return false }
        if let mine = duration, let theirs = other.duration, abs(mine - theirs) > Self.lengthTolerance { return false }
        return true
    }

    /// Lengths closer than this are the same recording, as two apps round it.
    static let lengthTolerance: TimeInterval = 2

    /// For telling one song from another in `DeviceActivity`.
    public var key: String { catalogID ?? "\(title)\u{1F}\(artist)" }
}

/// One device's music.
public struct DeviceSession: Equatable, Sendable {
    public var device: ListeningDevice
    public var track: ListeningTrack
    public var playback: DevicePlayback
    public var freshness: DeviceFreshness
    /// When it last moved; nil when Second Chair has never seen it move.
    public var activity: DeviceActivity?

    public init(device: ListeningDevice, track: ListeningTrack, playback: DevicePlayback,
                freshness: DeviceFreshness = .live, activity: DeviceActivity? = nil) {
        self.device = device
        self.track = track
        self.playback = playback
        self.freshness = freshness
        self.activity = activity
    }

    /// Playing, and known to be: a Mac that's reconnecting or away isn't.
    public var isPlaying: Bool { playback == .playing && freshness == .live }

    public var isLive: Bool { freshness == .live }

    public var isUnavailable: Bool {
        if case .unavailable = freshness { true } else { false }
    }

    /// The words above the song: where it is and whether it plays.
    /// "Playing on Mac", "Paused on iPhone", "Last played on Mac". The Mac's
    /// "On Mac" while its state is unconfirmed (direction R, 8 December 2026:
    /// never "Playing" from a state that may be out of date).
    public var label: String {
        let name = device.name
        switch freshness {
        case .unconfirmed: return "On \(name)"
        case .stale, .unavailable: return "Last played on \(name)"
        case .live:
            switch playback {
            case .playing: return "Playing on \(name)"
            case .paused: return "Paused on \(name)"
            case .stopped: return "Last played on \(name)"
            }
        }
    }
}

/// The two sessions and which one leads.
public struct ListeningState: Equatable, Sendable {
    public var mac: DeviceSession?
    public var iPhone: DeviceSession?
    /// The session Second Chair shows first. Nil when neither device has a song.
    public var primary: ListeningDevice?

    public init(mac: DeviceSession?, iPhone: DeviceSession?, primary: ListeningDevice?) {
        self.mac = mac
        self.iPhone = iPhone
        self.primary = primary
    }

    public func session(_ device: ListeningDevice) -> DeviceSession? {
        device == .mac ? mac : iPhone
    }

    public var primarySession: DeviceSession? { primary.flatMap(session) }

    /// The other device's session, when it has one.
    public var secondarySession: DeviceSession? { primary.flatMap { session($0.other) } }

    public var isEmpty: Bool { primary == nil }

    /// Two activity times closer than this are a tie: kept as they were.
    public static let tie: TimeInterval = 2

    /// Picks the primary session.
    ///
    /// | Mac | iPhone | Primary |
    /// |---|---|---|
    /// | playing | not playing | Mac |
    /// | not playing | playing | iPhone |
    /// | playing | playing | the one started last |
    /// | not playing | not playing | the one active last |
    /// | a song | none (or unreadable) | Mac |
    /// | none | a song | iPhone |
    ///
    /// A Mac that's reconnecting or away isn't playing. When the times can't
    /// tell them apart (a tie, or neither known), `previous` stays, so the
    /// choice is stable; with no previous, the Mac, as before 14 December.
    public static func resolve(mac: DeviceSession?, iPhone: DeviceSession?, previous: ListeningDevice? = nil) -> ListeningState {
        ListeningState(mac: mac, iPhone: iPhone, primary: primary(mac: mac, iPhone: iPhone, previous: previous))
    }

    static func primary(mac: DeviceSession?, iPhone: DeviceSession?, previous: ListeningDevice?) -> ListeningDevice? {
        switch (mac, iPhone) {
        case (nil, nil): return nil
        case (.some, nil): return .mac
        case (nil, .some): return .iPhone
        case (let mac?, let phone?):
            switch (mac.isPlaying, phone.isPlaying) {
            case (true, false): return .mac
            case (false, true): return .iPhone
            case (true, true):
                return startedLater(mac.activity, phone.activity) ?? previous ?? .mac
            case (false, false):
                return later(mac.activity?.lastActiveAt, phone.activity?.lastActiveAt) ?? previous ?? .mac
            }
        }
    }

    /// The device that started playing last, when that's known (14 December
    /// 2026). Each start is a range: exact when it was seen, otherwise no
    /// later than the first time it was seen playing (`playingBy`), and
    /// unknown before that. Only a start known to come after the other's
    /// latest possible start wins; anything else is a tie, so an unknown
    /// start never takes the lead from the previous primary.
    private static func startedLater(_ mac: DeviceActivity?, _ phone: DeviceActivity?) -> ListeningDevice? {
        if let macStart = mac?.startedAt, let phoneLatest = phone?.latestStart,
           macStart.timeIntervalSince(phoneLatest) >= tie { return .mac }
        if let phoneStart = phone?.startedAt, let macLatest = mac?.latestStart,
           phoneStart.timeIntervalSince(macLatest) >= tie { return .iPhone }
        return nil
    }

    /// The device whose time is later, or nil when that can't be told.
    private static func later(_ mac: Date?, _ phone: Date?) -> ListeningDevice? {
        switch (mac, phone) {
        case (nil, nil): return nil
        case (.some, nil): return .mac
        case (nil, .some): return .iPhone
        case (let mac?, let phone?):
            if abs(mac.timeIntervalSince(phone)) < tie { return nil }
            return mac > phone ? .mac : .iPhone
        }
    }
}

/// When a device's music last moved, worked out from what Second Chair saw.
///
/// The Mac's times are its own (`capturedAt`, when it read Music), so a push
/// arriving late, or the same state sent again, is dated when it happened,
/// not when it came. The iPhone's are read here: to the second while Second
/// Chair is open, and otherwise only known to be after the last look. Then
/// the time is the earliest the evidence allows (the position moved on by
/// so much since), so the iPhone is only taken to be more recent than the
/// Mac when it's known to be.
public struct DeviceActivity: Codable, Equatable, Sendable {
    /// The latest moment the music is known to have played, or been paused.
    public var lastActiveAt: Date?
    /// When the current run of playing began. Nil while not playing, or when
    /// it began before Second Chair first saw it.
    public var startedAt: Date?
    /// As last seen, to tell a change from a repeat.
    public var wasPlaying: Bool
    public var trackKey: String?
    public var position: TimeInterval?
    /// When it was last seen: the Mac's capture time, or the phone's read.
    public var seenAt: Date
    /// While playing from before Second Chair saw it start: when it was
    /// first seen playing, so the latest it can have started (14 December
    /// 2026). Nil once `startedAt` is known, and while not playing.
    public var playingBy: Date?

    public init(lastActiveAt: Date?, startedAt: Date?, wasPlaying: Bool, trackKey: String?, position: TimeInterval?, seenAt: Date,
                playingBy: Date? = nil) {
        self.lastActiveAt = lastActiveAt
        self.startedAt = startedAt
        self.wasPlaying = wasPlaying
        self.trackKey = trackKey
        self.position = position
        self.seenAt = seenAt
        self.playingBy = playingBy
    }

    /// The latest the current run of playing can have started.
    var latestStart: Date? { startedAt ?? playingBy }

    /// A position this far from the last one counts as moved: more than the
    /// drift of a paused song's estimate.
    static let moved: TimeInterval = 3
    /// The phone read this soon after the last read saw everything between.
    static let continuous: TimeInterval = 5

    /// The Mac's state at `capturedAt`, its own clock's time for it.
    /// - Parameter trackKey: nil when Music has nothing loaded (quit).
    public static func mac(after previous: DeviceActivity?, playing: Bool, trackKey: String?, position: TimeInterval,
                           capturedAt: Date) -> DeviceActivity {
        guard let previous else {
            // First sight. Playing is activity at the time it was read. A
            // paused song may have been paused for days: the Mac sends a
            // paused state again when it reconnects or restarts, with a
            // fresh capture time, so that time says nothing about when it
            // last played (14 December 2026, review §7). Unknown, as the
            // iPhone's paused song is without its library date.
            return DeviceActivity(lastActiveAt: playing && trackKey != nil ? capturedAt : nil, startedAt: nil, wasPlaying: playing,
                                  trackKey: trackKey, position: position, seenAt: capturedAt,
                                  playingBy: playing ? capturedAt : nil)
        }
        // An older state arriving after a newer one changes nothing.
        guard capturedAt >= previous.seenAt else { return previous }
        var next = previous
        next.seenAt = capturedAt
        next.position = position
        next.trackKey = trackKey
        next.wasPlaying = playing
        if playing {
            next.lastActiveAt = latest(previous.lastActiveAt, capturedAt)
            if !previous.wasPlaying {
                next.startedAt = capturedAt
                next.playingBy = nil
            }
            return next
        }
        next.startedAt = nil
        next.playingBy = nil
        if previous.wasPlaying {
            // Paused (or stopped) by the time of this read.
            next.lastActiveAt = latest(previous.lastActiveAt, capturedAt)
        } else if let trackKey, let before = previous.trackKey,
                  trackKey != before || abs(position - (previous.position ?? position)) > moved {
            // Paused both times, but somewhere else: it moved in between
            // (a skip or seek while paused, or a play the phone didn't see).
            // Not a song appearing after none: that's Music opening with its
            // last song, as after a restart (14 December 2026).
            next.lastActiveAt = latest(previous.lastActiveAt, capturedAt)
        }
        return next
    }

    /// Apple Music on this iPhone, read at `now`.
    /// - Parameter lastPlayedDate: the song's last played date in the
    ///   library, when it has one: evidence of a play between reads.
    /// - Parameter interrupted: stopped for a moment by the system (a call,
    ///   an alarm, Siri), and resuming by itself: still the same run of
    ///   playing, so the resume isn't taken for a new start (14 December
    ///   2026, review §7).
    public static func phone(after previous: DeviceActivity?, playing: Bool, trackKey: String?, position: TimeInterval,
                             now: Date, lastPlayedDate: Date? = nil, interrupted: Bool = false) -> DeviceActivity {
        let playing = playing || interrupted
        guard let previous else {
            // First sight. Playing is activity now; a paused song may have
            // been paused for weeks, so only its library date says when.
            return DeviceActivity(lastActiveAt: playing ? now : lastPlayedDate.map { min($0, now) }, startedAt: nil,
                                  wasPlaying: playing, trackKey: trackKey, position: position, seenAt: now,
                                  playingBy: playing ? now : nil)
        }
        guard now >= previous.seenAt else { return previous }
        let gap = now.timeIntervalSince(previous.seenAt)
        let watched = gap <= continuous
        let sameSong = trackKey == previous.trackKey
        let moved = !sameSong || abs(position - (previous.position ?? position)) > Self.moved
        // How long it must have played since the last read: what the song
        // moved on by, or, for another song, how far into it it is.
        let played = sameSong ? max(0, position - (previous.position ?? position)) : position
        // The earliest moment between the reads that fits what's seen now.
        let earliest = min(now, previous.seenAt.addingTimeInterval(played))
        var next = previous
        next.seenAt = now
        next.position = position
        next.trackKey = trackKey
        next.wasPlaying = playing
        if playing {
            next.lastActiveAt = now
            if !previous.wasPlaying {
                // Seen starting, or known only to have started since the last read.
                next.startedAt = watched ? now : earliest
                next.playingBy = nil
            }
            // Playing at both reads, even on another song: the same run, as
            // far as can be told. Apple Music moving on to its next song
            // isn't a start (14 December 2026, review §7: before, a new song
            // after a gap counted as one, so an album playing on could take
            // the lead from the Mac).
            return next
        }
        next.startedAt = nil
        next.playingBy = nil
        var evidence: Date?
        if previous.wasPlaying {
            evidence = watched ? now : earliest
        } else if moved {
            evidence = earliest
        }
        if let lastPlayedDate, lastPlayedDate > previous.seenAt, lastPlayedDate <= now, moved || previous.wasPlaying {
            evidence = latest(evidence, lastPlayedDate)
        }
        if let evidence { next.lastActiveAt = latest(previous.lastActiveAt, evidence) }
        return next
    }

    /// A hand-over moved the music here at `date`: it was chosen, so it
    /// started and was active then.
    public func chosen(at date: Date) -> DeviceActivity {
        var next = self
        next.lastActiveAt = Self.latest(lastActiveAt, date)
        next.startedAt = date
        next.playingBy = nil
        next.wasPlaying = true
        return next
    }

    private static func latest(_ a: Date?, _ b: Date?) -> Date? {
        switch (a, b) {
        case (nil, nil): nil
        case (let a?, nil): a
        case (nil, let b?): b
        case (let a?, let b?): max(a, b)
        }
    }

    /// The parts that matter to which session leads: not when it was seen.
    func settled() -> DeviceActivity {
        DeviceActivity(lastActiveAt: wasPlaying ? nil : lastActiveAt, startedAt: startedAt, wasPlaying: wasPlaying,
                       trackKey: trackKey, position: nil, seenAt: .distantPast, playingBy: playingBy)
    }
}
