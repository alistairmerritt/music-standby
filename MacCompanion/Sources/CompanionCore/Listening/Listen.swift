import Foundation

// Listening (5 December 2026): the foundation for scrobbling, kept apart
// from playback sync. Nothing in the app uses it yet: `Companion` doesn't
// create a tracker, so no listen is counted, saved or sent anywhere. Which
// service, and its account and terms, are still to be decided.
//
// The Mac counts listens because it's the one part that watches Music the
// whole time. The iPhone can't: iOS suspends the app while Apple Music
// plays there.

/// A song as a listening service needs it.
public struct ListenTrack: Codable, Equatable, Sendable {
    /// The wire's song identity (`TrackID`), the same one `PlaybackMessage` sends.
    public var trackID: String
    public var title: String
    public var artist: String
    public var album: String
    public var albumArtist: String?
    /// Seconds; 0 when Music doesn't know (a radio stream).
    public var duration: TimeInterval
    /// Apple Music's ID, when the Mac knows it. Lets a service match the song exactly.
    public var catalogID: String?

    public init(trackID: String, title: String, artist: String, album: String, albumArtist: String? = nil,
                duration: TimeInterval, catalogID: String? = nil) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.duration = duration
        self.catalogID = catalogID
    }

    public init(_ track: MusicTrack, catalogID: String? = nil) {
        self.init(trackID: track.trackID, title: track.title, artist: track.artist, album: track.album,
                  albumArtist: track.albumArtist.flatMap { $0.isEmpty ? nil : $0 }, duration: track.duration,
                  catalogID: catalogID)
    }

    /// Every service needs a title and an artist. Without them nothing is
    /// sent: a listen of "" by "" would only be noise in someone's history.
    public var isSubmittable: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// One counted play of a song.
public struct Listen: Codable, Equatable, Sendable, Identifiable {
    /// The song and when this play of it began, to the second: the same play
    /// always has the same ID, so it's never queued twice.
    public let id: String
    public var track: ListenTrack
    /// When the song started playing, as services want it.
    public var startedAt: Date
    /// Seconds actually heard when it was counted.
    public var heard: TimeInterval

    public init(track: ListenTrack, startedAt: Date, heard: TimeInterval) {
        self.id = "\(track.trackID)@\(Int(startedAt.timeIntervalSince1970.rounded()))"
        self.track = track
        self.startedAt = startedAt
        self.heard = heard
    }
}

/// When a play counts. Last.fm's rule, the stricter of the two services, so
/// one queue serves either: a song longer than 30 s, heard for half its
/// length or 4 minutes, whichever comes first. ListenBrainz has no 30 s floor.
public struct ListenRule: Equatable, Sendable {
    public var shortestSong: TimeInterval
    public var cap: TimeInterval

    public init(shortestSong: TimeInterval = 30, cap: TimeInterval = 240) {
        self.shortestSong = shortestSong
        self.cap = cap
    }

    public static let standard = ListenRule()

    /// Seconds to hear before the play counts; nil when it never can.
    public func threshold(forDuration duration: TimeInterval) -> TimeInterval? {
        // Unknown length (a stream): only 4 minutes heard says it was listened to.
        guard duration > 0 else { return cap }
        guard duration > shortestSong else { return nil }
        return min(duration / 2, cap)
    }
}
