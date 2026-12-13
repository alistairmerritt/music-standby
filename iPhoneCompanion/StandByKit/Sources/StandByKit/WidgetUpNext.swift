import Foundation

/// The first few songs of the Mac's Up Next, for the large Mac Playback
/// widget (14 December 2026).
///
/// Up Next belongs to one song: when the song changes, the queue the Mac sent
/// with the last one says nothing reliable about what follows the new one
/// (the queue may have been edited, shuffled or cleared). So it's kept with
/// the song it follows, and the widget shows it only while that song is the
/// Mac's, and only while the Mac's state is current. Never an old queue.
public struct WidgetUpNext: Codable, Equatable, Sendable {
    public struct Song: Codable, Equatable, Sendable {
        /// Its place in the Mac's Up Next, from 0, for `playQueueItem`.
        public var position: Int
        public var title: String
        public var artist: String
        /// Apple Music catalogue ID; nil for a song of the Mac's own.
        public var catalogID: String?

        public init(position: Int, title: String, artist: String, catalogID: String? = nil) {
            self.position = position
            self.title = title
            self.artist = artist
            self.catalogID = catalogID
        }
    }

    /// The song this queue follows.
    public var afterTitle: String?
    public var afterArtist: String?
    /// In playing order, at most `shown`. Empty when nothing is queued.
    public var songs: [Song]
    /// Whether the Mac plays a song tapped (`PlaybackMessage.queueControls`).
    public var takesCommands: Bool
    /// False when the Mac can't read Music's queue: it isn't connected to
    /// Music as a remote (its menu's Connect to Music…).
    public var readable: Bool

    /// As many as the large widget has rows for.
    public static let shown = 3

    public init(afterTitle: String?, afterArtist: String?, songs: [Song], takesCommands: Bool, readable: Bool = true) {
        self.afterTitle = afterTitle
        self.afterArtist = afterArtist
        self.songs = songs
        self.takesCommands = takesCommands
        self.readable = readable
    }

    /// From the Mac's state. Nil when it has no song, or hasn't read its
    /// queue yet: a Mac connected to Music sends a song's state without Up
    /// Next when the read is slow, then the queue at the same revision.
    public init?(_ message: PlaybackMessage) {
        guard let track = message.track else { return nil }
        if let upNext = message.upNext {
            let songs = upNext.prefix(Self.shown).enumerated().map { index, song in
                Song(position: index, title: song.title, artist: song.artist, catalogID: song.catalogID.flatMap { $0.isEmpty ? nil : $0 })
            }
            self.init(afterTitle: track.title, afterArtist: track.artist, songs: songs, takesCommands: message.queueControls == true)
        } else if message.musicConnection == .connected {
            return nil
        } else {
            self.init(afterTitle: track.title, afterArtist: track.artist, songs: [], takesCommands: false, readable: false)
        }
    }

    /// Whether it's the queue after this song.
    public func follows(title: String?, artist: String?) -> Bool {
        title != nil && afterTitle == title && afterArtist == artist
    }
}

extension WidgetSnapshot {
    /// The queue to show at `date`: only while the Mac's state is current
    /// (playing or paused) and the queue follows its song.
    public func upNext(at date: Date) -> WidgetUpNext? {
        switch phase(at: date) {
        case .playing, .paused: break
        default: return nil
        }
        guard let upNext, upNext.follows(title: title, artist: artist) else { return nil }
        return upNext
    }

    /// Whether the large widget should read the relay for the queue: the
    /// Mac's state is current but its queue isn't known.
    public func needsUpNext(at date: Date) -> Bool {
        switch phase(at: date) {
        case .playing, .paused: upNext(at: date) == nil
        default: false
        }
    }

    /// Whether a widget would draw anything different apart from Up Next.
    public func differsBeyondUpNext(from other: WidgetSnapshot?) -> Bool {
        var mine = self
        mine.upNext = nil
        var theirs = other
        theirs?.upNext = nil
        return mine.looksDifferent(from: theirs)
    }

    /// The previous queue, if it follows this snapshot's song.
    func carryingUpNext(from previous: WidgetSnapshot?) -> WidgetSnapshot {
        var snapshot = self
        if snapshot.upNext == nil, let queue = previous?.upNext, queue.follows(title: title, artist: artist) {
            snapshot.upNext = queue
        }
        return snapshot
    }
}
