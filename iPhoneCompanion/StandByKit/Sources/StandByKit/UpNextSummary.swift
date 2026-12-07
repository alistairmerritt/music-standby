import Foundation

/// What Home's Up Next row says (8 December 2026): the next song, or a short
/// state. The Queue sheet explains the states; the row only names them.
///
/// Built from the queue the sheet shows (`AppModel.queueUpNext` and
/// `queueSongStarting`), so the row and the sheet agree as soon as Shuffle,
/// Repeat, Clear or a tapped song is used, and both follow the Mac's state
/// once it arrives. Nothing new is asked of the Mac for it. It never guesses:
/// until the Mac has said what's next, the row says it's waiting.
public enum UpNextSummary: Equatable, Sendable {
    /// The song that plays next.
    case song(title: String, artist: String)
    /// Repeat One: the song playing comes round again.
    case repeatOne(title: String)
    /// The Mac reads its queue with each song and sends it at the same
    /// revision when the read is slow (PROTOCOL.md §3): it's on its way.
    case loading
    /// Nothing is queued after this song.
    case empty
    /// The Mac can't say: Music isn't connected to Second Chair on it, a Mac
    /// before Up Next, or a read that hasn't come in `patience`.
    case unavailable

    /// How long the row says "Loading queue…" before "Queue unavailable".
    /// The app reads the Mac's state every 5 s, so a slow first read is
    /// normally here within that; a failed one is retried every 15 s and
    /// still replaces "unavailable" when it comes.
    public static let patience: Duration = .seconds(10)

    /// - Parameters:
    ///   - queue: The queue as the sheet shows it, pending controls applied.
    ///   - starting: A song tapped in the queue, until the Mac plays it. It
    ///     plays next, so it's what the row names.
    ///   - currentTitle: The song playing, which Repeat One plays again; nil
    ///     when Music on the Mac has no song (stopped), so nothing comes next.
    ///   - waitedTooLong: The read has been awaited for `patience`.
    public init(queue: MacUpNext?, starting: QueuedTrack?, currentTitle: String?,
                musicConnection: MusicConnection?, waitedTooLong: Bool) {
        if let starting {
            self = .song(title: starting.title, artist: starting.artist)
        } else if let queue {
            if queue.repeatsCurrentSong {
                self = .repeatOne(title: currentTitle ?? "")
            } else if let next = queue.songs.first {
                self = .song(title: next.title, artist: next.artist)
            } else {
                self = .empty
            }
        } else if musicConnection != .connected {
            // Only a Mac connected to Music sends Up Next (`PlaybackMessage.upNext`).
            self = .unavailable
        } else if currentTitle == nil {
            // Music stopped: the Mac sends no Up Next without a song.
            self = .empty
        } else {
            self = waitedTooLong ? .unavailable : .loading
        }
    }

    /// The row's words when there's no song to name.
    public var note: String? {
        switch self {
        case .song, .repeatOne: nil
        case .loading: "Loading queue…"
        case .empty: "No upcoming songs"
        case .unavailable: "Queue unavailable"
        }
    }

    /// For VoiceOver: "Up Next: Small Hours, Fen Lights".
    public var spokenText: String {
        switch self {
        case .song(let title, let artist): artist.isEmpty ? "Up Next: \(title)" : "Up Next: \(title), \(artist)"
        case .repeatOne(let title): "Up Next: \(title), Repeat One"
        case .loading, .empty, .unavailable: "Up Next. \(note ?? "")"
        }
    }
}

extension AppModel {
    /// What Home's Up Next row says now. `waitedTooLong` is the row's own
    /// clock: true once it has said "Loading queue…" for `UpNextSummary.patience`.
    public func upNextSummary(waitedTooLong: Bool = false) -> UpNextSummary {
        UpNextSummary(queue: queueUpNext, starting: queueSongStarting, currentTitle: macTrack?.title,
                      musicConnection: macMusicConnection, waitedTooLong: waitedTooLong)
    }
}
