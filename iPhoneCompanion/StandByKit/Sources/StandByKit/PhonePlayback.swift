import Foundation

/// Home's player for this iPhone's session (14 December 2026, unified Now
/// Playing): the same playback state the Mac's player takes, and the rules
/// its buttons follow. Apple Music's own player does the playing.
public enum PhonePlayback {
    /// Previous goes back to the song's start once it has played this long,
    /// as Apple Music's own button does.
    public static let restartsAfter: TimeInterval = 3

    public enum Previous: Equatable, Sendable { case restart, songBefore }

    public static func previous(at position: TimeInterval) -> Previous {
        position > restartsAfter ? .restart : .songBefore
    }

    /// The session's song, at the position last read when the read is of
    /// that song, carried on from `readAt` while it plays. Until it is, for a
    /// moment after a hand-over, at `movedAt`: where the song was on the Mac
    /// (19 December 2026: its start, so the scrubber dropped to nought and
    /// back as the music landed).
    /// Previous and next are always offered: iOS doesn't say what's queued.
    public static func attributes(for session: DeviceSession, read: PhoneNowPlaying?, readAt: Date?,
                                  movedAt: TimeInterval? = nil, now: Date = Date()) -> MacPlaybackAttributes {
        let track = session.track
        let isRead = read?.track.map { track.isSameSong(as: $0) } == true
        return MacPlaybackAttributes(id: "iPhone", macName: "", revision: 0, isPlaying: session.playback == .playing,
                                     elapsedTime: isRead ? read?.position ?? 0 : movedAt ?? 0, timestamp: isRead ? readAt ?? now : now,
                                     track: SessionTrack(id: track.key, title: track.title, artist: track.artist,
                                                         album: track.album, duration: track.duration ?? read?.duration ?? 0,
                                                         artworkID: nil),
                                     canGoNext: true, canGoPrevious: true)
    }
}

/// The quick reads after one of the iPhone player's buttons: a reading
/// counts once the next agrees with it, so Apple Music's moment between
/// songs (no song, or paused) never shows on Home.
public struct PhoneControlReadings: Sendable {
    private var last: PhoneNowPlaying?

    public init() {}

    /// The reading to show now, if any.
    public mutating func observe(_ fresh: PhoneNowPlaying?) -> PhoneNowPlaying? {
        defer { last = fresh }
        guard let fresh, fresh.track != nil, let last, SteadyReadings.sameMusic(fresh, last) else { return nil }
        return fresh
    }
}
