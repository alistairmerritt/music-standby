import Foundation

/// Music's queue for a library playlist, against MediaPlayer's list of it
/// (6 December 2026). The queue counts the songs Apple Music no longer has;
/// the list (`MPMediaPlaylist.items`) leaves them out. Seen on this iPhone
/// with a playlist of 532 songs, 21 of them unavailable: the list's song 13
/// played at the queue's place 14 (counting from 0), as two unavailable
/// songs come before it.
public enum PlaylistQueue {
    /// The list's place for the song at `queueIndex` in the queue, given
    /// whether each of the playlist's songs can play (MusicKit's tracks, in
    /// order). Nil when that song can't play or the queue is past the end.
    public static func listIndex(ofQueueIndex queueIndex: Int, playable: [Bool]) -> Int? {
        guard playable.indices.contains(queueIndex), playable[queueIndex] else { return nil }
        return playable[..<queueIndex].filter { $0 }.count
    }
}
