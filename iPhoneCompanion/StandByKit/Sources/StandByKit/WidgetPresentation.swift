import Foundation

/// How far a widget can trust its snapshot at a given moment, and what it
/// says (13 December 2026). A widget is drawn ahead of time and isn't woken
/// to change, so the timeline carries the moments `changeDates` names, and
/// each is drawn from `phase(at:)`: nothing is polled.
///
/// The words follow Home's (direction R, 8 December 2026): "Playing on Mac"
/// and "Paused on Mac" only while that's known to be current, "Last played on
/// Mac" once it isn't, and never the Mac's own name.
public enum WidgetPhase: Equatable, Sendable {
    /// Nothing has been written: Second Chair isn't paired, or hasn't run.
    case notPaired
    /// The Mac has no song.
    case nothingPlaying
    case playing
    case paused
    /// Continue on iPhone took the song.
    case onIPhone
    /// The song is known; whether the Mac plays it isn't any more.
    case lastKnown
    /// The Mac isn't connected, as last heard.
    case macAway(MacAway)

    /// Above the title in the medium sizes, and for VoiceOver.
    public var label: String {
        switch self {
        case .notPaired: "Second Chair"
        case .nothingPlaying: "Mac"
        case .playing: MacSessionWording.playing.text
        case .paused: MacSessionWording.paused.text
        case .onIPhone: "On iPhone"
        case .lastKnown: "Last played on Mac"
        case .macAway(.asleep): "Mac asleep"
        case .macAway: "Mac unavailable"
        }
    }

    /// Whether the picture is the Mac's current state.
    public var isLive: Bool {
        switch self {
        case .playing, .paused, .onIPhone, .nothingPlaying: true
        case .notPaired, .lastKnown, .macAway: false
        }
    }
}

extension WidgetSnapshot {
    /// A paused song is trusted this long after it was last heard. The relay
    /// doesn't say when a paused Mac sleeps or closes, so after this it's
    /// "Last played on Mac": true either way.
    public static let pausedTrustedFor: TimeInterval = 20 * 60
    /// A playing song is trusted until it should have ended, and this long
    /// after: the next song's update is due by then.
    public static let songEndGrace: TimeInterval = 90
    /// Without a length to go by, a playing song is trusted this long.
    public static let playingTrustedFor: TimeInterval = 10 * 60

    /// When the playing song should end, from the position last reported.
    public var expectedEnd: Date? {
        guard let duration, duration > 0, let elapsed, let capturedAt else { return nil }
        return capturedAt.addingTimeInterval(max(duration - elapsed, 0))
    }

    /// When "Playing on Mac" or "Paused on Mac" stops being known; nil when
    /// the picture doesn't age (on iPhone, or nothing to age).
    public var trustedUntil: Date? {
        guard title != nil, !onIPhone, macConnected != false else { return nil }
        if macPlaying {
            if let end = expectedEnd { return end.addingTimeInterval(Self.songEndGrace) }
            return updatedAt.addingTimeInterval(Self.playingTrustedFor)
        }
        return updatedAt.addingTimeInterval(Self.pausedTrustedFor)
    }

    /// What the widget can say at `date`.
    public func phase(at date: Date) -> WidgetPhase {
        if macConnected == false { return .macAway(macAway ?? .lost) }
        guard title != nil else { return .nothingPlaying }
        if onIPhone { return .onIPhone }
        if let trustedUntil, date >= trustedUntil { return .lastKnown }
        return macPlaying ? .playing : .paused
    }

    /// The note to show at `date`, if one is fresh.
    public func note(at date: Date) -> WidgetNote? {
        guard let note, date >= note.at, date < note.at.addingTimeInterval(WidgetNote.shownFor) else { return nil }
        return note
    }

    /// The moments after `date` when the widget should look different with
    /// nothing new written: the song stops being trusted, a note clears.
    public func changeDates(after date: Date) -> [Date] {
        var dates: [Date] = availabilityChangeDates(after: date)
        if let trustedUntil, trustedUntil > date { dates.append(trustedUntil) }
        if let note, note.at.addingTimeInterval(WidgetNote.shownFor) > date {
            dates.append(note.at.addingTimeInterval(WidgetNote.shownFor))
        }
        return dates.sorted()
    }
}

/// Whether a widget can send the music to the Mac (14 December 2026,
/// review §10): known to be away, away a while ago and maybe back since,
/// or not known to be away.
public enum MacAvailability: Equatable, Sendable {
    case available
    /// Away, as heard within `WidgetSnapshot.awayKnownFor`.
    case away(MacAway)
    /// Away when last heard, long enough ago that it may be back.
    case mayBeBack(MacAway)
}

extension WidgetSnapshot {
    /// A Mac heard to be away is taken to be away this long; after that a
    /// widget tries it again rather than ruling it out on old news.
    public static let awayKnownFor: TimeInterval = 15 * 60

    public func macAvailability(at date: Date) -> MacAvailability {
        guard macConnected == false else { return .available }
        let away = macAway ?? .lost
        return date < updatedAt.addingTimeInterval(Self.awayKnownFor) ? .away(away) : .mayBeBack(away)
    }

    /// When `macAvailability` turns from away to maybe back.
    func availabilityChangeDates(after date: Date) -> [Date] {
        guard macConnected == false else { return [] }
        let change = updatedAt.addingTimeInterval(Self.awayKnownFor)
        return change > date ? [change] : []
    }
}

extension Optional where Wrapped == WidgetSnapshot {
    /// Not paired when nothing was ever written.
    public func phase(at date: Date) -> WidgetPhase {
        switch self {
        case .none: .notPaired
        case .some(let snapshot): snapshot.phase(at: date)
        }
    }
}
