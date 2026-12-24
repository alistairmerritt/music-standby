import Foundation
import Testing
@testable import StandByKit

/// The queue's controls (7 December 2026): tap a song to play it, Shuffle,
/// Repeat and Clear, shown done at once until the Mac's state agrees.
@Suite struct QueueControlsModelTests {
    private func queued(_ title: String, id: String? = nil) -> QueuedTrack {
        QueuedTrack(catalogID: id, title: title, artist: "Fen Lights", album: "Lit Windows", duration: 200)
    }

    private func state(_ upNext: [QueuedTrack], controls: Bool? = true, shuffled: Bool? = nil,
                       playlist: PlaylistPlace? = nil, track trackValue: TrackMetadata = track()) -> PlaybackMessage {
        var m = message(track: trackValue)
        m.upNext = upNext
        m.queueControls = controls
        m.shuffled = shuffled
        m.playlist = playlist
        return m
    }

    @Test func onlyAMacThatSaysSoTakesTheControls() throws {
        #expect(try #require(MacUpNext(state([queued("A")]))).takesCommands)
        #expect(!(try #require(MacUpNext(state([queued("A")], controls: nil)))).takesCommands, "a Mac before 7 December 2026")
    }

    @Test func theButtonsShowShuffleAndRepeatSoTheContextNamesOnlyTheSource() throws {
        var upNext = try #require(MacUpNext(state([queued("A")], playlist: PlaylistPlace(name: "Sunday Kitchen", count: 9, index: 0))))
        upNext.isShuffled = true
        upNext.repeatMode = .all
        #expect(upNext.context == "From Sunday Kitchen")
        upNext.source = .appleMusic
        #expect(upNext.context == nil)
        upNext.takesCommands = false
        #expect(upNext.context == "Shuffle · Repeat", "without the buttons, the words stay")
    }

    @Test func musicsOwnShuffleWinsWhenTheMacSendsIt() throws {
        let place = PlaylistPlace(name: "Sunday Kitchen", count: 9, index: 0)
        #expect(try #require(MacUpNext(state([queued("A")], shuffled: true, playlist: place))).isShuffled)
        #expect(!(try #require(MacUpNext(state([queued("A")], playlist: place)))).isShuffled, "an older Mac: the place says")
    }

    /// In Autoplay Music won't change either (7 December 2026).
    @Test func theButtonsAreOffWhenMusicWontChangeThem() throws {
        var m = state([queued("A")])
        #expect(try #require(MacUpNext(m)).canShuffle && (try #require(MacUpNext(m))).canRepeat, "unsaid: they work")
        m.canShuffle = false
        m.canRepeat = false
        let upNext = try #require(MacUpNext(m))
        #expect(!upNext.canShuffle && !upNext.canRepeat)
    }

    /// Clearing a station's next song ends the station (7 December 2026).
    @Test func aStationsUpNextHasNoClear() throws {
        var m = state([queued("A")])
        m.canShuffle = false
        #expect(!(try #require(MacUpNext(m))).clearable, "a station: no Autoplay, no shuffle")
        m.upNext = [queued("Mine"), queued("Autoplay's")]
        m.autoplayFrom = 1
        #expect(try #require(MacUpNext(m)).clearable, "in Autoplay, songs added to Up Next can go")
        m.canShuffle = nil
        m.autoplayFrom = nil
        #expect(try #require(MacUpNext(m)).clearable, "a playlist")
    }

    @Test func repeatGoesRoundAsAppleMusicsDoes() {
        #expect(QueueAction.nextRepeat(after: .off) == .all)
        #expect(QueueAction.nextRepeat(after: .all) == .one)
        #expect(QueueAction.nextRepeat(after: .one) == .off)
    }

    @Test func eachActionIsTheRightCommand() throws {
        let upNext = try #require(MacUpNext(state([queued("A", id: "11"), queued("B")])))
        let date = Date(timeIntervalSince1970: 1_000_000)
        let play = QueueAction.play(upNext.rows[1]).command(issuedAt: date)
        #expect(play.kind == .playQueueItem)
        #expect(play.queueIndex == 1)
        #expect(play.title == "B")
        #expect(play.catalogID == nil)
        #expect(play.issuedAt == date)
        #expect(play.hasRequiredValue)
        #expect(QueueAction.shuffle(true).command(issuedAt: date).shuffle == true)
        #expect(QueueAction.repeatMode(.one).command(issuedAt: date).repeatMode == .one)
        #expect(QueueAction.clear.command(issuedAt: date).kind == .clearUpNext)
    }

    @Test func aPendingActionShowsItsResultUntilTheMacAgrees() throws {
        let before = try #require(MacUpNext(state([queued("A"), queued("B"), queued("C")])))
        func pending(_ action: QueueAction) -> PendingQueueAction {
            PendingQueueAction(action: action, commandID: UUID(), trackID: before.trackID, songsBefore: before.songs, until: .distantFuture)
        }
        let play = pending(.play(before.rows[1]))
        #expect(play.applied(to: before).songs.map(\.title) == ["C"], "the songs above go, as Music drops them")
        #expect(!play.isSettled(by: before))
        var moved = before
        moved.trackID = "t2"
        #expect(play.isSettled(by: moved), "the Mac plays another song")

        let clear = pending(.clear)
        #expect(clear.applied(to: before).songs.isEmpty)
        #expect(!clear.isSettled(by: before))
        var refilled = before
        refilled.songs = [queued("Autoplay")]
        #expect(clear.isSettled(by: refilled), "any change: Autoplay may fill Up Next again")

        let shuffle = pending(.shuffle(true))
        #expect(shuffle.applied(to: before).isShuffled)
        var shuffled = before
        shuffled.isShuffled = true
        #expect(shuffle.isSettled(by: shuffled))
        #expect(pending(.repeatMode(.one)).applied(to: before).repeatMode == .one)
        #expect(pending(.shuffle(false)).isReplaced(by: .shuffle(true)))
        #expect(!pending(.shuffle(false)).isReplaced(by: .repeatMode(.all)))
        #expect(pending(.clear).isSettled(by: nil), "no queue any more: nothing to show")
    }

    /// Music's Clear leaves Autoplay's songs, and so does the queue's (7 December 2026).
    @Test func clearLeavesAutoplaysSongs() throws {
        var m = state([queued("A"), queued("B"), queued("Auto 1"), queued("Auto 2")])
        m.autoplayFrom = 2
        let upNext = try #require(MacUpNext(m))
        #expect(upNext.autoplayFrom == 2)
        #expect(upNext.clearable)
        let clear = PendingQueueAction(action: .clear, commandID: UUID(), trackID: upNext.trackID, songsBefore: upNext.songs, until: .distantFuture)
        let cleared = clear.applied(to: upNext)
        #expect(cleared.songs.map(\.title) == ["Auto 1", "Auto 2"])
        #expect(cleared.autoplayFrom == 0)
        #expect(!cleared.clearable, "nothing of Up Next's own left: no Clear")
        let play = PendingQueueAction(action: .play(upNext.rows[0]), commandID: UUID(), trackID: upNext.trackID,
                                      songsBefore: upNext.songs, until: .distantFuture)
        #expect(play.applied(to: upNext).autoplayFrom == 1)
        let playAuto = PendingQueueAction(action: .play(upNext.rows[2]), commandID: UUID(), trackID: upNext.trackID,
                                          songsBefore: upNext.songs, until: .distantFuture)
        #expect(playAuto.applied(to: upNext).songs.map(\.title) == ["Auto 2"])
        #expect(playAuto.applied(to: upNext).autoplayFrom == 0)
        m.autoplayFrom = 9
        #expect(try #require(MacUpNext(m)).autoplayFrom == nil, "past the songs: ignored")
    }

    @Test func failuresSayWhatHappened() {
        let gone = QueueFailure(.clear, code: .queueChanged)
        #expect(gone.title == "Couldn’t clear Up Next")
        #expect(QueueFailure(.shuffle(true), code: nil).title == "Couldn’t turn on shuffle")
        #expect(QueueFailure(.repeatMode(.all), error: TransportError.macUnreachable).message == "Your Mac didn’t respond. Try again.")
        #expect(QueueFailure(.repeatMode(.all), error: TransportError.notConnected).message == "Your Mac isn’t connected.")
        #expect(QueueFailure(.shuffle(true), error: TransportError.commandRejected(.unavailable)).message
                == "Music on your Mac can’t change this for what’s playing now.")
    }
}

@MainActor
@Suite struct QueueControlsAppModelTests {
    private func queued(_ title: String) -> QueuedTrack {
        QueuedTrack(catalogID: nil, title: title, artist: "Fen Lights", duration: 200)
    }

    private func state(revision: UInt64, _ titles: [String], track trackValue: TrackMetadata = track(),
                       shuffled: Bool = false, repeatMode: RepeatMode = .off, controls: Bool = true) -> PlaybackMessage {
        var m = message(revision: revision, track: trackValue)
        m.upNext = titles.map(queued)
        m.queueControls = controls
        m.shuffled = shuffled
        m.repeatMode = repeatMode
        m.musicConnection = .connected
        return m
    }

    private func ready(_ h: Harness, _ titles: [String] = ["A", "B", "C"], controls: Bool = true) async -> Task<Void, Never> {
        let task = await h.run()
        await h.connected()
        await h.transport.emit(.playback(state(revision: 1, titles, controls: controls)))
        await eventually("queue") { h.model.macUpNext?.songs.count == titles.count }
        return task
    }

    @Test func shuffleShowsAtOnceThenTheMacsStateStands() async throws {
        let h = Harness()
        let task = await ready(h)
        defer { task.cancel() }
        #expect(await h.model.perform(.shuffle(true)) == nil)
        #expect(await h.transport.sent.last?.kind == .setShuffle)
        #expect(h.model.queueUpNext?.isShuffled == true, "at once")
        #expect(h.model.macUpNext?.isShuffled == false, "the Mac hasn't said yet")
        await h.transport.emit(.playback(state(revision: 2, ["C", "A", "B"], shuffled: true)))
        await eventually("the Mac's order") { h.model.queueUpNext?.songs.first?.title == "C" }
        #expect(h.model.queueUpNext?.isShuffled == true)
    }

    @Test func aTappedSongShowsPlayingAndTheSongsAboveItGo() async throws {
        let h = Harness()
        let task = await ready(h)
        defer { task.cancel() }
        let row = try #require(h.model.macUpNext?.rows[1])
        #expect(await h.model.perform(.play(row)) == nil)
        let sent = try #require(await h.transport.sent.last)
        #expect(sent.kind == .playQueueItem && sent.queueIndex == 1 && sent.title == "B")
        #expect(h.model.queueSongStarting?.title == "B")
        #expect(h.model.queueUpNext?.songs.map(\.title) == ["C"])
        // The Mac's state: B plays.
        await h.transport.emit(.playback(state(revision: 2, ["C"], track: track("t2"))))
        await eventually("settled") { h.model.queueSongStarting == nil }
        #expect(h.model.queueUpNext?.songs.map(\.title) == ["C"])
    }

    @Test func aRefusalPutsTheQueueBackAndSaysWhy() async throws {
        let h = Harness()
        let task = await ready(h)
        defer { task.cancel() }
        await h.transport.refuse([.playQueueItem], with: .queueChanged)
        let row = try #require(h.model.macUpNext?.rows[2])
        let failure = try #require(await h.model.perform(.play(row)))
        #expect(failure.title == "Couldn’t play that song")
        #expect(failure.message == "It’s no longer in Up Next on your Mac.")
        #expect(h.model.queueSongStarting == nil)
        #expect(h.model.queueUpNext?.songs.count == 3)
    }

    @Test func anUnansweredCommandPutsTheQueueBack() async throws {
        let h = Harness()
        let task = await ready(h)
        defer { task.cancel() }
        await h.transport.leaveUnanswered([.clearUpNext])
        let failure = try #require(await h.model.perform(.clear))
        #expect(failure.message == "Your Mac didn’t respond. Try again.")
        #expect(h.model.queueUpNext?.songs.count == 3)
    }

    @Test func aClearTheMacNeverShowsLastsOnlyAWhile() async throws {
        let h = Harness()
        let task = await ready(h)
        defer { task.cancel() }
        #expect(await h.model.perform(.clear) == nil)
        #expect(h.model.queueUpNext?.songs.isEmpty == true)
        // The same state again, as each poll brings it: still held.
        await h.transport.emit(.playback(state(revision: 1, ["A", "B", "C"])))
        #expect(h.model.queueUpNext?.songs.isEmpty == true)
        h.clock.advance(AppModel.queueHold + 1)
        await eventually("the hold's sleep") { h.sleeper.pending > 0 }
        h.sleeper.releaseAll()
        await eventually("the Mac's state stands") { h.model.queueUpNext?.songs.count == 3 }
    }

    @Test func aMacWithoutTheControlsIsSentNothing() async throws {
        let h = Harness()
        let task = await ready(h, controls: false)
        defer { task.cancel() }
        #expect(await h.model.perform(.clear) == nil)
        #expect(await h.transport.sent.isEmpty)
        #expect(h.model.queueUpNext?.songs.count == 3)
    }
}

/// Play, Pause, Next and Previous say when they did nothing (24 December 2026).
@MainActor
@Suite struct TransportFailureTests {
    @Test func aMacThatDoesntAnswerIsSaid() async throws {
        let (h, task) = await playing()
        defer { task.cancel() }
        await h.transport.leaveUnanswered([.pause])
        let sending = Task { await h.model.send(.pause) }
        await eventually("sent") { await h.transport.sent.map(\.kind) == [.pause] }
        let release = Task { while !Task.isCancelled { h.sleeper.releaseAll(); await Task.yield() } }
        defer { release.cancel() }
        #expect(await sending.value == TransportFailure(.pause, error: TransportError.macUnreachable, mac: nil))
    }

    @Test func aLateAnswerIsntAFailure() async throws {
        let (h, task) = await playing()
        defer { task.cancel() }
        await h.transport.leaveUnanswered([.pause])
        let sending = Task { await h.model.send(.pause) }
        await eventually("sent") { await h.transport.sent.map(\.kind) == [.pause] }
        await h.transport.emit(.playback(message(revision: 9, state: .paused)))
        await eventually("paused") { !h.model.macIsPlaying }
        let release = Task { while !Task.isCancelled { h.sleeper.releaseAll(); await Task.yield() } }
        defer { release.cancel() }
        #expect(await sending.value == nil)
    }

    @Test func theWordsSayWhatToDo() {
        #expect(TransportFailure(.pause, error: TransportError.timedOut, mac: nil)?.title == "Couldn’t pause")
        #expect(TransportFailure(.next, error: TransportError.macUnreachable, mac: "Studio Mac")?.message == "Studio Mac didn’t respond. Try again.")
        #expect(TransportFailure(.play, error: TransportError.commandRejected(.musicNotRunning), mac: nil)?.message == "Music isn’t open on your Mac.")
        // The song had changed by the time it arrived, or a slider: nothing to say.
        #expect(TransportFailure(.next, error: TransportError.commandRejected(.noCurrentTrack), mac: nil) == nil)
        #expect(TransportFailure(.setVolume, error: TransportError.timedOut, mac: nil) == nil)
    }

    private func playing() async -> (Harness, Task<Void, Never>) {
        let h = Harness()
        let task = await h.run()
        await h.connected()
        await h.transport.emit(.playback(message(revision: 2, state: .playing)))
        await eventually("playing") { h.model.macIsPlaying }
        return (h, task)
    }
}
