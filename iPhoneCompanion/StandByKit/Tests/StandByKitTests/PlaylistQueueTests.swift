import Testing
@testable import StandByKit

/// Music's queue counts a playlist's unavailable songs; MediaPlayer's list
/// leaves them out (6 December 2026).
@Suite struct PlaylistQueueTests {
    private typealias Track = PlaylistQueue.Track

    /// A playlist of seven songs whose third and fifth can't play.
    private let tracks: [Track] = [
        Track(title: "Lit Windows", canPlay: true),
        Track(title: "Harbour Lights", canPlay: true),
        Track(title: "Gone Song", canPlay: false),
        Track(title: "Slow Tide", canPlay: true),
        Track(title: "Another Gone", canPlay: false),
        Track(title: "Paper Boats", canPlay: true),
        Track(title: "Low Sun", canPlay: true),
    ]
    /// MediaPlayer's list of it: the playable songs only.
    private let list: [String?] = ["Lit Windows", "Harbour Lights", "Slow Tide", "Paper Boats", "Low Sun"]

    private func listIndex(_ queueIndex: Int, _ tracks: [Track]? = nil, _ list: [String?]? = nil) -> Int? {
        PlaylistQueue.listIndex(ofQueueIndex: queueIndex, tracks: tracks ?? self.tracks, list: list ?? self.list)
    }

    @Test func beforeAnyUnavailableSongTheyAgree() {
        #expect(listIndex(0) == 0)
        #expect(listIndex(1) == 1)
    }

    @Test func afterUnavailableSongsTheListIsBehindTheQueue() {
        #expect(listIndex(3) == 2)
        #expect(listIndex(5) == 3)
        #expect(listIndex(6) == 4)
    }

    @Test func anUnavailableSongOrPastTheEndIsNone() {
        #expect(listIndex(2) == nil)
        #expect(listIndex(4) == nil)
        #expect(listIndex(7) == nil)
        #expect(listIndex(-1) == nil)
    }

    @Test func withEverySongAvailableTheyAgree() {
        let all = list.map { Track(title: $0!, canPlay: true) }
        #expect(listIndex(3, all) == 3)
    }

    @Test func aSongInThePlaylistTwiceMapsToTheQueuesCopy() {
        // "Low Sun" at the list's 1 and 4: the queue's place 6 is the second copy.
        let twice = [Track(title: "Lit Windows", canPlay: true), Track(title: "Low Sun", canPlay: true),
                     Track(title: "Gone Song", canPlay: false), Track(title: "Slow Tide", canPlay: true),
                     Track(title: "Another Gone", canPlay: false), Track(title: "Paper Boats", canPlay: true),
                     Track(title: "Low Sun", canPlay: true)]
        let twiceList: [String?] = ["Lit Windows", "Low Sun", "Slow Tide", "Paper Boats", "Low Sun"]
        #expect(listIndex(6, twice, twiceList) == 4)
        #expect(listIndex(1, twice, twiceList) == 1)
    }

    @Test func anotherPlaylistOfTheSameSizeIsRefused() {
        // As many playable songs, but not the same ones: another playlist of that name.
        let other: [String?] = ["Lit Windows", "Harbour Lights", "Slow Tide", "Night Bus", "Low Sun"]
        #expect(listIndex(3, nil, other) == nil)
    }

    @Test func aPlaylistChangedOnOneSideIsRefused() {
        // A song added in Music here that MusicKit doesn't have yet, or one removed.
        #expect(listIndex(3, nil, list + ["Night Bus"]) == nil)
        #expect(listIndex(3, nil, Array(list.dropLast())) == nil)
        // The same songs in another order.
        #expect(listIndex(3, nil, ["Harbour Lights", "Lit Windows", "Slow Tide", "Paper Boats", "Low Sun"]) == nil)
    }

    @Test func aSongWithoutATitleHereIsRefused() {
        #expect(listIndex(3, nil, ["Lit Windows", nil, "Slow Tide", "Paper Boats", "Low Sun"]) == nil)
    }
}
