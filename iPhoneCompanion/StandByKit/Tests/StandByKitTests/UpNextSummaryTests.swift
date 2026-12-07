import Foundation
import Testing
@testable import StandByKit

/// Home's Up Next row (8 December 2026): what it names, from the same queue
/// the Queue sheet shows, and never a guess.
@Suite struct UpNextSummaryTests {
    private func queued(_ title: String, artist: String = "Fen Lights") -> QueuedTrack {
        QueuedTrack(catalogID: nil, title: title, artist: artist, album: "Lit Windows", duration: 200)
    }

    private func upNext(_ titles: [String], repeatMode: RepeatMode? = nil, autoplayFrom: Int? = nil) -> MacUpNext? {
        var m = message()
        m.upNext = titles.map { queued($0) }
        m.repeatMode = repeatMode
        m.queueControls = true
        m.autoplayFrom = autoplayFrom
        return MacUpNext(m)
    }

    private func summary(_ queue: MacUpNext?, starting: QueuedTrack? = nil, music: MusicConnection? = .connected,
                         waited: Bool = false) -> UpNextSummary {
        UpNextSummary(queue: queue, starting: starting, currentTitle: "Low Sun", musicConnection: music, waitedTooLong: waited)
    }

    @Test func namesTheNextSongAndItsArtist() {
        #expect(summary(upNext(["Small Hours", "Tidewater"])) == .song(title: "Small Hours", artist: "Fen Lights"))
    }

    @Test func repeatOneNamesTheSongPlayingWhateverIsQueued() {
        #expect(summary(upNext(["Small Hours"], repeatMode: .one)) == .repeatOne(title: "Low Sun"))
        #expect(summary(upNext([], repeatMode: .one)) == .repeatOne(title: "Low Sun"))
        #expect(summary(upNext(["Small Hours"], repeatMode: .all)) == .song(title: "Small Hours", artist: "Fen Lights"))
    }

    @Test func anEmptyQueueSaysSo() {
        let empty = summary(upNext([]))
        #expect(empty == .empty)
        #expect(empty.note == "No upcoming songs")
    }

    @Test func aSongTappedInTheQueueIsWhatPlaysNext() {
        #expect(summary(upNext(["Small Hours", "Tidewater"]), starting: queued("Tidewater", artist: "Brennan & Hale"))
            == .song(title: "Tidewater", artist: "Brennan & Hale"))
    }

    /// The Mac hasn't sent this song's queue yet: the row waits, then stops
    /// waiting. It never names a song it hasn't been told.
    @Test func waitsForTheMacsReadButNotForever() {
        #expect(summary(nil) == .loading)
        #expect(summary(nil).note == "Loading queue…")
        #expect(summary(nil, waited: true) == .unavailable)
        #expect(summary(nil, waited: true).note == "Queue unavailable")
    }

    /// Without Music connected the Mac sends no queue, so there's nothing to wait for.
    @Test func noQueueToWaitForIsUnavailableAtOnce() {
        #expect(summary(nil, music: .notConnected) == .unavailable)
        #expect(summary(nil, music: .forgotten) == .unavailable)
        #expect(summary(nil, music: nil) == .unavailable, "a Mac before 16 November 2026")
    }

    /// Music on the Mac stopped: no song, so nothing comes next and there's
    /// nothing to wait for (the technical review, 8 December 2026).
    @Test func noSongPlayingMeansNoUpcomingSongs() {
        #expect(UpNextSummary(queue: nil, starting: nil, currentTitle: nil, musicConnection: .connected,
                              waitedTooLong: false) == .empty)
        #expect(UpNextSummary(queue: nil, starting: nil, currentTitle: nil, musicConnection: .notConnected,
                              waitedTooLong: false) == .unavailable)
    }

    @Test func aTappedSongIsNamedEvenWithRepeatOne() {
        #expect(summary(upNext(["Small Hours"], repeatMode: .one), starting: queued("Small Hours"))
            == .song(title: "Small Hours", artist: "Fen Lights"))
    }

    @Test func voiceOverReadsTheRowAsOneSentence() {
        #expect(UpNextSummary.song(title: "Small Hours", artist: "Fen Lights").spokenText == "Up Next: Small Hours, Fen Lights")
        #expect(UpNextSummary.song(title: "Small Hours", artist: "").spokenText == "Up Next: Small Hours")
        #expect(UpNextSummary.repeatOne(title: "Low Sun").spokenText == "Up Next: Low Sun, Repeat One")
        #expect(UpNextSummary.empty.spokenText == "Up Next. No upcoming songs")
        #expect(UpNextSummary.loading.spokenText == "Up Next. Loading queue…")
        #expect(UpNextSummary.unavailable.spokenText == "Up Next. Queue unavailable")
    }
}

/// The row reads the queue the sheet shows, so it agrees with the sheet as
/// soon as a control is used, and settles on the Mac's state (D5).
@MainActor
@Suite struct UpNextSummaryModelTests {
    private func state(revision: UInt64, _ titles: [String]?, repeatMode: RepeatMode? = nil,
                       music: MusicConnection? = .connected, track trackValue: TrackMetadata = track()) -> PlaybackMessage {
        var m = message(revision: revision, track: trackValue)
        m.upNext = titles?.map { QueuedTrack(catalogID: nil, title: $0, artist: "Fen Lights", album: nil, duration: 200) }
        m.queueControls = true
        m.repeatMode = repeatMode
        m.musicConnection = music
        return m
    }

    private func ready(_ h: Harness) async -> Task<Void, Never> {
        let task = await h.run()
        await h.connected()
        await h.transport.emit(.playback(state(revision: 1, ["A", "B", "C"])))
        await eventually("queue") { h.model.macUpNext?.songs.count == 3 }
        return task
    }

    @Test func followsTheSheetAtOnceAfterRepeatOne() async throws {
        let h = Harness()
        let task = await ready(h)
        defer { task.cancel() }
        #expect(h.model.upNextSummary() == .song(title: "A", artist: "Fen Lights"))
        #expect(await h.model.perform(.repeatMode(.one)) == nil)
        #expect(h.model.upNextSummary() == .repeatOne(title: "Song"), "before the Mac confirms, as the sheet shows it")
        await h.transport.emit(.playback(state(revision: 2, ["A", "B", "C"], repeatMode: .one)))
        await eventually("the Mac's state") { h.model.macUpNext?.repeatMode == .one }
        #expect(h.model.upNextSummary() == .repeatOne(title: "Song"))
    }

    @Test func followsTheSheetAtOnceAfterClear() async throws {
        let h = Harness()
        let task = await ready(h)
        defer { task.cancel() }
        #expect(await h.model.perform(.clear) == nil)
        #expect(h.model.upNextSummary() == .empty)
    }

    @Test func namesATappedSongUntilTheMacPlaysIt() async throws {
        let h = Harness()
        let task = await ready(h)
        defer { task.cancel() }
        let row = try #require(h.model.macUpNext?.rows[1])
        #expect(await h.model.perform(.play(row)) == nil)
        #expect(h.model.upNextSummary() == .song(title: "B", artist: "Fen Lights"))
        // The Mac plays B: C is next.
        await h.transport.emit(.playback(state(revision: 2, ["C"], track: track("t2"))))
        await eventually("settled") { h.model.queueSongStarting == nil }
        #expect(h.model.upNextSummary() == .song(title: "C", artist: "Fen Lights"))
    }

    /// A new song's state can come before its queue read; the read follows
    /// at the same revision. Meanwhile the row waits rather than keep the
    /// last song's next one.
    @Test func aNewSongWaitsForItsOwnQueue() async throws {
        let h = Harness()
        let task = await ready(h)
        defer { task.cancel() }
        await h.transport.emit(.playback(state(revision: 2, nil, track: track("t2"))))
        await eventually("the new song") { h.model.macTrack?.id == "t2" }
        #expect(h.model.upNextSummary() == .loading)
        await h.transport.emit(.playback(state(revision: 2, ["D"], track: track("t2"))))
        await eventually("its queue") { h.model.macUpNext?.songs.first?.title == "D" }
        #expect(h.model.upNextSummary() == .song(title: "D", artist: "Fen Lights"))
    }

    @Test func aMacWithoutMusicConnectedIsUnavailable() async throws {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        await h.transport.emit(.playback(state(revision: 1, nil, music: .notConnected)))
        await eventually("the song") { h.model.macTrack != nil }
        #expect(h.model.upNextSummary() == .unavailable)
    }

    /// Macs from before Up Next send Music's connection but never a queue:
    /// the row learns which kind of Mac this is from what it has sent.
    @Test func knowsWhetherTheMacSendsUpNext() async throws {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        await h.transport.emit(.playback(state(revision: 1, nil)))
        await eventually("the song") { h.model.macTrack != nil }
        #expect(!h.model.macSendsUpNext)
        await h.transport.emit(.playback(state(revision: 1, ["A"])))
        await eventually("its queue") { h.model.macUpNext != nil }
        #expect(h.model.macSendsUpNext)
    }

    /// The last song stays on Home after Music stops; the row doesn't wait
    /// for a queue the Mac won't send without a song.
    @Test func musicStoppedHasNoUpcomingSongs() async throws {
        let h = Harness()
        let task = await ready(h)
        defer { task.cancel() }
        var stopped = message(revision: 2, state: .stopped, track: nil)
        stopped.musicConnection = .connected
        await h.transport.emit(.playback(stopped))
        await eventually("stopped") { h.model.macTrack == nil }
        #expect(h.model.upNextSummary() == .empty)
    }
}
