import Testing
@testable import StandByKit

/// Music's queue counts a playlist's unavailable songs; MediaPlayer's list
/// leaves them out (6 December 2026).
@Suite struct PlaylistQueueTests {
    // Songs 7 and 9 (from 1) are unavailable, as on the phone.
    private let playable = [true, true, true, true, true, true, false, true, false, true, true, true, true, true, true]

    @Test func beforeAnyUnavailableSongTheyAgree() {
        #expect(PlaylistQueue.listIndex(ofQueueIndex: 0, playable: playable) == 0)
        #expect(PlaylistQueue.listIndex(ofQueueIndex: 5, playable: playable) == 5)
    }

    @Test func afterUnavailableSongsTheListIsBehindTheQueue() {
        // Seen on the phone: the list's song 13 at the queue's place 14.
        #expect(PlaylistQueue.listIndex(ofQueueIndex: 14, playable: playable) == 12)
        #expect(PlaylistQueue.listIndex(ofQueueIndex: 7, playable: playable) == 6)
        #expect(PlaylistQueue.listIndex(ofQueueIndex: 9, playable: playable) == 7)
    }

    @Test func anUnavailableSongOrPastTheEndIsNone() {
        #expect(PlaylistQueue.listIndex(ofQueueIndex: 6, playable: playable) == nil)
        #expect(PlaylistQueue.listIndex(ofQueueIndex: 15, playable: playable) == nil)
        #expect(PlaylistQueue.listIndex(ofQueueIndex: -1, playable: playable) == nil)
    }

    @Test func withEverySongAvailableTheyAgree() {
        #expect(PlaylistQueue.listIndex(ofQueueIndex: 3, playable: Array(repeating: true, count: 5)) == 3)
    }
}
