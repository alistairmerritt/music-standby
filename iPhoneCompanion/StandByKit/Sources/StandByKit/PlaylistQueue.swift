import Foundation

/// Music's queue for a library playlist, against MediaPlayer's list of it
/// (6 December 2026). The queue counts the songs Apple Music no longer has;
/// the list (`MPMediaPlaylist.items`) leaves them out. Seen on this iPhone
/// with a playlist of 532 songs, 21 of them unavailable: the list's song 13
/// played at the queue's place 14 (counting from 0), as two unavailable
/// songs come before it.
public enum PlaylistQueue {
    /// One of the playlist's songs, as MusicKit lists them: every song, in
    /// order, with whether it can play.
    public struct Track: Equatable, Sendable {
        public var title: String
        public var canPlay: Bool

        public init(title: String, canPlay: Bool) {
            self.title = title
            self.canPlay = canPlay
        }
    }

    /// The list's place for the song at `queueIndex` in the queue.
    /// - Parameters:
    ///   - tracks: MusicKit's songs of the playlist, every one, in order.
    ///   - list: MediaPlayer's list of it, by title, in order.
    /// - Returns: nil unless the playable tracks are the list, one for one
    ///   by title, so both describe the same playlist as it is now (not
    ///   another of the same name, or one changed since); and nil when the
    ///   queue's song can't play or the queue is past the end.
    public static func listIndex(ofQueueIndex queueIndex: Int, tracks: [Track], list: [String?]) -> Int? {
        let playable = tracks.filter(\.canPlay)
        guard playable.count == list.count, zip(playable, list).allSatisfy({ $0.title == $1 }) else { return nil }
        guard tracks.indices.contains(queueIndex), tracks[queueIndex].canPlay else { return nil }
        return tracks[..<queueIndex].filter(\.canPlay).count
    }
}
