import Foundation
import Testing
@testable import StandByKit

/// The Up Next sheet's model (5 December 2026).
@Suite struct MacUpNextTests {
    private func queued(_ title: String, id: String? = nil) -> QueuedTrack {
        QueuedTrack(catalogID: id, title: title, artist: "Fen Lights", album: "Lit Windows", duration: 200)
    }

    private func state(_ upNext: [QueuedTrack]?, track trackValue: TrackMetadata? = track()) -> PlaybackMessage {
        var m = message(track: trackValue)
        m.upNext = upNext
        return m
    }

    @Test func nothingWithoutASongOrAQueue() {
        #expect(MacUpNext(state(nil)) == nil, "the Mac can't read its queue")
        #expect(MacUpNext(state([queued("A")], track: nil)) == nil, "no song")
    }

    @Test func theUpNextLineNamesTheNextSong() throws {
        var upNext = try #require(MacUpNext(state([queued("Tidewater"), queued("Allotment")])))
        #expect(upNext.nextLine(currentTitle: "Rooftop Season") == "Tidewater · Fen Lights")
        upNext.repeatMode = .one
        #expect(upNext.nextLine(currentTitle: "Rooftop Season") == "Rooftop Season · Repeat One",
                "Repeat One plays this song again first")
        upNext.repeatMode = .all
        upNext.songs = []
        #expect(upNext.nextLine(currentTitle: "Rooftop Season") == nil, "nothing queued: nothing to name")
    }

    @Test func theQueuesContextSaysWhereFromAndHow() throws {
        var upNext = try #require(MacUpNext(state([queued("A")])))
        upNext.source = .appleMusic
        upNext.isShuffled = false
        upNext.repeatMode = .off
        #expect(upNext.context == nil, "Apple Music alone says nothing")
        upNext.source = .playlist(name: "Sunday Kitchen")
        upNext.isShuffled = true
        upNext.repeatMode = .all
        #expect(upNext.context == "From Sunday Kitchen · Shuffle · Repeat")
        upNext.source = .album(title: "Daylight Savings")
        upNext.isShuffled = false
        upNext.repeatMode = .one
        #expect(upNext.context == "From Daylight Savings · Repeat One")
        upNext.source = .library
        upNext.isShuffled = true
        upNext.repeatMode = .off
        #expect(upNext.context == "From your library · Shuffle")
        upNext.source = nil
        #expect(upNext.context == "Shuffle")
    }

    @Test func anEmptyQueueIsNotUnknown() throws {
        let upNext = try #require(MacUpNext(state([])))
        #expect(upNext.songs.isEmpty)
        #expect(!upNext.mayHaveMore)
    }

    @Test func keepsMusicsOrderAndTheSong() throws {
        let upNext = try #require(MacUpNext(state([queued("B"), queued("A"), queued("C")])))
        #expect(upNext.songs.map(\.title) == ["B", "A", "C"])
        #expect(upNext.trackID == "t1")
        #expect(upNext.source == nil)
        #expect(!upNext.isShuffled)
        #expect(upNext.repeatMode == .off)
    }

    @Test func saysWhereTheMusicComesFrom() throws {
        var m = state([queued("A")])
        m.playlist = PlaylistPlace(name: "Evening", count: 10, index: 2, shuffled: true)
        var upNext = try #require(MacUpNext(m))
        #expect(upNext.source == .playlist(name: "Evening"))
        #expect(upNext.isShuffled)

        m.playlist = nil
        m.album = AlbumPlace(title: "Lit Windows", count: 9, index: 0)
        upNext = try #require(MacUpNext(m))
        #expect(upNext.source == .album(title: "Lit Windows"))
        #expect(!upNext.isShuffled)

        m.album = nil
        m.shuffledLibrary = true
        upNext = try #require(MacUpNext(m))
        #expect(upNext.source == .library)
        #expect(upNext.isShuffled)

        m.shuffledLibrary = nil
        m.fromAppleMusic = true
        m.shuffled = true
        upNext = try #require(MacUpNext(m))
        #expect(upNext.source == .appleMusic)
        #expect(upNext.isShuffled)
    }

    @Test func repeatOneComesFirst() throws {
        var m = state([queued("A")])
        m.repeatMode = .one
        #expect(try #require(MacUpNext(m)).repeatsCurrentSong)
        m.repeatMode = .all
        #expect(try #require(MacUpNext(m)).repeatsCurrentSong == false)
    }

    @Test func aFullListMayGoOn() throws {
        let songs = (0..<PlaybackMessage.upNextLimit).map { queued("Song \($0)") }
        #expect(try #require(MacUpNext(state(songs))).mayHaveMore)
        #expect(try #require(MacUpNext(state(Array(songs.dropLast())))).mayHaveMore == false)
    }

    @Test func rowsStayDistinctForTheSameSongTwice() throws {
        let upNext = try #require(MacUpNext(state([queued("A", id: "1"), queued("B"), queued("A", id: "1")])))
        let ids = upNext.rows.map(\.id)
        #expect(Set(ids).count == 3)
        #expect(ids[0] != ids[2])
    }

    @Test func aRowKeepsItsIdentityWhenASongIsAddedAboveIt() throws {
        let before = try #require(MacUpNext(state([queued("A", id: "1"), queued("B", id: "2")])))
        let after = try #require(MacUpNext(state([queued("C", id: "3"), queued("A", id: "1"), queued("B", id: "2")])))
        #expect(Set(before.rows.map(\.id)).isSubset(of: Set(after.rows.map(\.id))))
    }
}

@MainActor
@Suite struct AppModelUpNextTests {
    @Test func followsTheMacsStateAndItsSameRevisionResends() async throws {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        var first = message(revision: 5)
        first.upNext = [QueuedTrack(catalogID: "1", title: "Low Sun", artist: "Drift Hotel", duration: 214)]
        await h.transport.emit(.playback(first))
        await eventually("Up Next") { h.model.macUpNext?.songs.count == 1 }

        // The Mac's re-read of an edited queue, at the same revision.
        var again = first
        again.upNext?.insert(QueuedTrack(catalogID: "2", title: "Small Hours", artist: "Fen Lights", duration: 252), at: 0)
        await h.transport.emit(.playback(again))
        await eventually("the edit") { h.model.macUpNext?.songs.first?.title == "Small Hours" }

        // A Mac that can no longer read its queue.
        var unknown = message(revision: 6)
        unknown.upNext = nil
        await h.transport.emit(.playback(unknown))
        await eventually("unknown") { h.model.macUpNext == nil }
    }

    @Test func anUpNextResendTouchesNothingElse() async throws {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        var first = message(revision: 5)
        first.upNext = [QueuedTrack(catalogID: "1", title: "Low Sun", artist: "Drift Hotel", duration: 214)]
        await h.transport.emit(.playback(first))
        await eventually("Up Next") { h.model.macUpNext?.songs.count == 1 }
        await eventually("the session") { h.controller.isActive }
        let told = h.controller.activations.count + h.controller.published.count
        let primary = h.controller.primaryRequests
        var again = first
        again.upNext?.append(QueuedTrack(catalogID: "2", title: "Small Hours", artist: "Fen Lights", duration: 252))
        await h.transport.emit(.playback(again))
        await eventually("the edit") { h.model.macUpNext?.songs.count == 2 }
        #expect(h.controller.activations.count + h.controller.published.count == told, "the session isn't told again")
        #expect(h.controller.primaryRequests == primary)
        // A real change still is.
        await h.transport.emit(.playback(message(revision: 6, state: .paused)))
        await eventually("published") { h.controller.published.last?.isPlaying == false }
    }

    /// A slow first read (7 December 2026): the state went out without the
    /// queue, which came at the same revision with its controls. The queue
    /// gets its buttons; the session still isn't told again.
    @Test func aQueueResentWithItsControlsGetsTheButtons() async throws {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        let first = message(revision: 5)
        await h.transport.emit(.playback(first))
        await eventually("the session") { h.controller.isActive }
        let told = h.controller.activations.count + h.controller.published.count
        var again = first
        again.upNext = [QueuedTrack(catalogID: "1", title: "Low Sun", artist: "Drift Hotel", duration: 214)]
        again.queueControls = true
        again.canShuffle = false
        again.canRepeat = false
        await h.transport.emit(.playback(again))
        await eventually("the buttons") { h.model.macUpNext?.takesCommands == true }
        #expect(h.model.macUpNext?.canShuffle == false)
        #expect(h.controller.activations.count + h.controller.published.count == told, "the session isn't told again")
    }

    @Test func aSlowReadKeepsTheSongsLastUpNext() async throws {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        var first = message(revision: 5)
        first.musicConnection = .connected
        first.upNext = [QueuedTrack(catalogID: "1", title: "Low Sun", artist: "Drift Hotel", duration: 214)]
        await h.transport.emit(.playback(first))
        await eventually("Up Next") { h.model.macUpNext?.songs.count == 1 }
        // Paused, before the Mac's read of the paused queue came back.
        var paused = message(revision: 6, state: .paused)
        paused.musicConnection = .connected
        await h.transport.emit(.playback(paused))
        await eventually("paused") { h.model.macIsPlaying == false }
        #expect(h.model.macUpNext?.songs.count == 1)
        // Another song without a read yet: nothing to show for it.
        var other = message(revision: 7, track: TrackMetadata(id: "pid:other", title: "Tidewater", artist: "Brennan & Hale",
                                                                album: "Estuary", duration: 306))
        other.musicConnection = .connected
        await h.transport.emit(.playback(other))
        await eventually("the other song") { h.model.macTrack?.id == "pid:other" }
        #expect(h.model.macUpNext == nil)
    }

    @Test func goesWithTheUnpairing() async throws {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        var m = message(revision: 5)
        m.upNext = []
        await h.transport.emit(.playback(m))
        await eventually("Up Next") { h.model.macUpNext != nil }
        await h.model.unpair()
        #expect(h.model.macUpNext == nil)
    }
}

@Suite struct DemoUpNextTests {
    @Test func theDemoQueuesItsOtherInventedSongs() async throws {
        let transport = MockTransport()
        let stream = await transport.subscribe()
        await transport.connect()
        var iterator = stream.makeAsyncIterator()
        var playback: PlaybackMessage?
        for _ in 0..<4 {
            if case .playback(let m)? = await iterator.next() { playback = m; break }
        }
        let m = try #require(playback)
        let upNext = try #require(m.upNext)
        #expect(upNext.count == MockLibrary.standard.tracks.count - 1)
        #expect(!upNext.contains { $0.title == m.track?.title })
        #expect(upNext.allSatisfy { $0.catalogID == nil })
    }
}
