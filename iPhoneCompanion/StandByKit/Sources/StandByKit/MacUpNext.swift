import Foundation

/// What Music on the Mac plays after its current song, for the Up Next sheet
/// (5 December 2026). It shows Music's own queue, as Music's remote protocol
/// gives it, in the order Music will play it (shuffled already when Music
/// shuffles). Read-only until 7 December 2026; since then a Mac that says
/// `queueControls` takes the queue's controls (`QueueAction`).
///
/// Built from the Mac's latest state. Up Next on its own isn't a visible
/// change, so a Mac re-sends an edited queue at the same revision about every
/// 15 s; the app's 5 s poll then brings it here.
public struct MacUpNext: Equatable, Sendable {
    /// Where the music plays from, as far as the Mac can tell. Music names a
    /// library playlist or album; Apple Music outside the library it doesn't.
    public enum Source: Equatable, Sendable {
        case playlist(name: String)
        case album(title: String)
        case library
        case appleMusic
    }

    /// The Mac's current song (`TrackMetadata.id`), which `songs` follow.
    public var trackID: String
    /// In playing order. Empty when nothing is queued; at most
    /// `PlaybackMessage.upNextLimit`.
    public var songs: [QueuedTrack]
    public var source: Source?
    /// The library playlist itself, as the Mac sent it, when `source` is
    /// one: its name, size and the song's place, so this iPhone can find it
    /// in its own library to open it in Apple Music (18 December 2026).
    public var playlistPlace: PlaylistPlace?
    public var isShuffled: Bool
    public var repeatMode: RepeatMode
    /// True when the Mac takes the queue's controls: a song tapped plays,
    /// and Shuffle, Repeat and Clear change Music's queue (7 December 2026).
    public var takesCommands: Bool
    /// Where Autoplay's songs begin in `songs`, from 0, or nil when none
    /// are there. Music's Clear leaves them (7 December 2026).
    public var autoplayFrom: Int?
    /// False when Music won't change its shuffle or repeat for what's
    /// playing, as in Autoplay: the buttons are dimmed (7 December 2026).
    public var canShuffle: Bool
    public var canRepeat: Bool

    /// Nil when the Mac has no song, or can't read its queue (it isn't
    /// connected to Music, or the read failed).
    public init?(_ message: PlaybackMessage) {
        guard let track = message.track, let upNext = message.upNext else { return nil }
        trackID = track.id
        songs = Array(upNext.prefix(PlaybackMessage.upNextLimit))
        playlistPlace = message.playlist
        if let playlist = message.playlist {
            source = .playlist(name: playlist.name)
            isShuffled = playlist.isShuffled
        } else if let album = message.album {
            source = .album(title: album.title)
            isShuffled = album.isShuffled
        } else if message.shuffledLibrary == true {
            source = .library
            isShuffled = true
        } else if message.fromAppleMusic == true {
            source = .appleMusic
            isShuffled = message.shuffled == true
        } else {
            source = nil
            isShuffled = message.shuffled == true
        }
        // Music's own shuffle, from a Mac that sends it for every source.
        if let shuffled = message.shuffled { isShuffled = shuffled }
        repeatMode = message.repeatMode ?? .off
        takesCommands = message.queueControls == true
        canShuffle = message.canShuffle ?? true
        canRepeat = message.canRepeat ?? true
        autoplayFrom = message.autoplayFrom.flatMap { songs.indices.contains($0) ? $0 : nil }
    }

    /// True when Clear has songs to take: Up Next's own, not Autoplay's.
    /// Not for a station, where clearing ends it when the song playing does
    /// (7 December 2026): Music won't shuffle one, and it has no Autoplay.
    public var clearable: Bool { (autoplayFrom ?? songs.count) > 0 && (canShuffle || autoplayFrom != nil) }

    /// The Mac sends at most `PlaybackMessage.upNextLimit` songs, so a full
    /// list may go on past its end.
    public var mayHaveMore: Bool { songs.count >= PlaybackMessage.upNextLimit }

    /// Repeat One plays the current song again before any of `songs`.
    public var repeatsCurrentSong: Bool { repeatMode == .one }

    /// What the Up Next line on Home names (7 December 2026): the next song
    /// and its artist, or under Repeat One the song playing, again. Nil when
    /// there's none to name, and the line says only "Up Next".
    public func nextLine(currentTitle: String) -> String? {
        if repeatsCurrentSong { return "\(currentTitle) · Repeat One" }
        guard let next = songs.first else { return nil }
        return "\(next.title) · \(next.artist)"
    }

    /// Under the queue's Up Next heading: where the music plays from, when
    /// that says something, then shuffle and repeat. Apple Music, without a
    /// playlist or album, says nothing, so it's left out (7 December 2026).
    /// When the Mac takes the queue's controls, their buttons show shuffle
    /// and repeat, and only the source is left here, as in Apple Music.
    public var context: String? {
        var parts: [String] = []
        switch source {
        case .playlist(let name)?: parts.append("From \(name)")
        case .album(let title)?: parts.append("From \(title)")
        case .library?: parts.append("From your library")
        case .appleMusic?, nil: break
        }
        if takesCommands { return parts.first }
        if isShuffled { parts.append("Shuffle") }
        switch repeatMode {
        case .one: parts.append("Repeat One")
        case .all: parts.append("Repeat")
        default: break
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// A row's identity: the same song can be queued twice, so its place counts.
    public struct Row: Identifiable, Equatable, Sendable {
        public var id: String
        public var position: Int
        public var song: QueuedTrack
    }

    /// The songs as rows. A row keeps its identity while its song keeps its
    /// place among songs of the same name, so an edit above it animates as a
    /// move, not as every row changing.
    public var rows: [Row] {
        var seen: [String: Int] = [:]
        return songs.enumerated().map { index, song in
            let key = song.catalogID ?? "\(song.title)|\(song.artist)"
            let occurrence = seen[key, default: 0]
            seen[key] = occurrence + 1
            return Row(id: "\(key)#\(occurrence)", position: index, song: song)
        }
    }
}
