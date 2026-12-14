import Foundation
import Testing
@testable import StandByKit

/// What the widgets say, and when they stop trusting what they last heard
/// (13 December 2026): never "Playing on Mac" from information that may be
/// out of date.
@Suite struct WidgetPresentationTests {
    private let t0 = Date(timeIntervalSince1970: 2_000_000)

    private func playing(at elapsed: TimeInterval = 60, of duration: TimeInterval = 200) -> WidgetSnapshot {
        WidgetSnapshot(macName: "Studio Mac", title: "Low Sun", artist: "Drift Hotel", macPlaying: true, updatedAt: t0,
                       revision: 4, elapsed: elapsed, capturedAt: t0, duration: duration)
    }

    private func paused() -> WidgetSnapshot {
        WidgetSnapshot(macName: "Studio Mac", title: "Low Sun", artist: "Drift Hotel", macPlaying: false, updatedAt: t0,
                       revision: 5, elapsed: 61, capturedAt: t0, duration: 200)
    }

    @Test func aPlayingSongIsTrustedUntilItShouldHaveEnded() {
        let snapshot = playing(at: 60, of: 200)
        #expect(snapshot.phase(at: t0) == .playing)
        #expect(snapshot.phase(at: t0.addingTimeInterval(140 + WidgetSnapshot.songEndGrace - 1)) == .playing)
        #expect(snapshot.phase(at: t0.addingTimeInterval(140 + WidgetSnapshot.songEndGrace)) == .lastKnown)
        #expect(snapshot.changeDates(after: t0) == [t0.addingTimeInterval(140 + WidgetSnapshot.songEndGrace)])
    }

    @Test func aPlayingSongWithoutALengthIsTrustedForAWhile() {
        var snapshot = playing()
        snapshot.duration = 0
        #expect(snapshot.phase(at: t0.addingTimeInterval(WidgetSnapshot.playingTrustedFor - 1)) == .playing)
        #expect(snapshot.phase(at: t0.addingTimeInterval(WidgetSnapshot.playingTrustedFor)) == .lastKnown)
    }

    @Test func aPausedSongBecomesLastPlayed() {
        let snapshot = paused()
        #expect(snapshot.phase(at: t0.addingTimeInterval(60)) == .paused)
        #expect(snapshot.phase(at: t0.addingTimeInterval(WidgetSnapshot.pausedTrustedFor)) == .lastKnown)
        #expect(WidgetPhase.lastKnown.label == "Last played on Mac")
        #expect(!WidgetPhase.lastKnown.isLive)
    }

    @Test func theWordsAreHomes() {
        #expect(WidgetPhase.playing.label == "Playing on Mac")
        #expect(WidgetPhase.paused.label == "Paused on Mac")
        #expect(WidgetPhase.macAway(.asleep).label == "Mac asleep")
        #expect(WidgetPhase.macAway(.lost).label == "Mac unavailable")
        // Never the Mac's own name.
        for phase: WidgetPhase in [.playing, .paused, .lastKnown, .onIPhone, .nothingPlaying, .macAway(.quit)] {
            #expect(!phase.label.contains("Studio"))
        }
    }

    @Test func aMacKnownToBeAwaySaysSoAndDoesNotAge() {
        var snapshot = paused()
        snapshot.macConnected = false
        snapshot.macAway = .asleep
        #expect(snapshot.phase(at: t0) == .macAway(.asleep))
        #expect(snapshot.phase(at: t0.addingTimeInterval(86_400)) == .macAway(.asleep), "the words stay what was last heard")
        snapshot.macAway = nil
        #expect(snapshot.phase(at: t0) == .macAway(.lost))
    }

    /// Review §10: known away, or away long ago and maybe back.
    @Test func aMacAwayLongAgoMayBeBack() {
        var snapshot = paused()
        #expect(snapshot.macAvailability(at: t0) == .available)
        snapshot.macConnected = false
        snapshot.macAway = .asleep
        let known = snapshot.updatedAt.addingTimeInterval(WidgetSnapshot.awayKnownFor)
        #expect(snapshot.macAvailability(at: known.addingTimeInterval(-1)) == .away(.asleep))
        #expect(snapshot.macAvailability(at: known) == .mayBeBack(.asleep))
        #expect(snapshot.changeDates(after: snapshot.updatedAt) == [known], "the widget redraws when it may be back")
        #expect(snapshot.changeDates(after: known).isEmpty)
    }

    @Test func onIPhoneAndNothingPlayingDoNotAge() {
        var onPhone = paused()
        onPhone.onIPhone = true
        #expect(onPhone.phase(at: t0.addingTimeInterval(86_400)) == .onIPhone)
        let nothing = WidgetSnapshot(macName: "Mac", updatedAt: t0)
        #expect(nothing.phase(at: t0.addingTimeInterval(86_400)) == .nothingPlaying)
        let none: WidgetSnapshot? = nil
        #expect(none.phase(at: t0) == .notPaired)
    }

    @Test func aFailureShowsForAMomentThenClears() {
        var snapshot = paused()
        snapshot.note = WidgetNote(message: "Mac didn’t answer", at: t0.addingTimeInterval(10))
        #expect(snapshot.note(at: t0.addingTimeInterval(11)) != nil)
        #expect(snapshot.note(at: t0.addingTimeInterval(10 + WidgetNote.shownFor)) == nil)
        #expect(snapshot.changeDates(after: t0.addingTimeInterval(11)) == [t0.addingTimeInterval(10 + WidgetNote.shownFor), t0.addingTimeInterval(WidgetSnapshot.pausedTrustedFor)])
    }
}

/// The snapshot as more than one writer keeps it: the app, the Now Playing
/// extension and the widget's own buttons (13 December 2026).
@Suite struct WidgetSnapshotWritersTests {
    private func defaults() -> UserDefaults {
        let suite = "widget-writers-\(UUID().uuidString)"
        return UserDefaults(suiteName: suite)!
    }

    private func attributes(_ title: String, playing: Bool, revision: UInt64, at time: TimeInterval = 1_000_000) -> MacPlaybackAttributes {
        MacPlaybackAttributes(id: "s1", macName: "Studio Mac", revision: revision, isPlaying: playing, elapsedTime: 10,
                              timestamp: Date(timeIntervalSince1970: time),
                              track: SessionTrack(id: title, title: title, artist: "Artist", album: "Album", duration: 200, artworkID: nil),
                              canGoNext: true, canGoPrevious: false)
    }

    @Test func anOlderStateArrivingLateIsDropped() {
        let store = defaults()
        WidgetSnapshot.publish(attributes("B", playing: true, revision: 7), to: store)
        WidgetSnapshot.publish(attributes("A", playing: true, revision: 6), to: store)
        #expect(WidgetSnapshot.load(from: store)?.title == "B")
        // A restarted Mac counts again, but its state is clearly newer.
        WidgetSnapshot.publish(attributes("C", playing: true, revision: 1, at: 1_000_100), to: store)
        #expect(WidgetSnapshot.load(from: store)?.title == "C")
    }

    @Test func thePositionAloneIsNotADifferenceButASeekIs() {
        let a = WidgetSnapshot(macName: "Mac", title: "A", macPlaying: true, elapsed: 10, capturedAt: Date(timeIntervalSince1970: 0), duration: 200)
        var b = a
        b.elapsed = 15
        b.capturedAt = Date(timeIntervalSince1970: 5)
        #expect(!b.looksDifferent(from: a))
        b.elapsed = 100
        #expect(b.looksDifferent(from: a))
    }

    @Test func theConnectionIsKeptWhileNothingChangesAndForgottenWhenItDoes() {
        let store = defaults()
        WidgetSnapshot.publish(attributes("A", playing: false, revision: 1), connected: true, to: store)
        WidgetSnapshot.markConnection(.macOffline(macName: "Studio Mac", away: .asleep), in: store)
        #expect(WidgetSnapshot.load(from: store)?.macConnected == false)
        #expect(WidgetSnapshot.load(from: store)?.macAway == .asleep)
        // A push for the same paused song (the relay's keep-alive) changes nothing.
        WidgetSnapshot.publish(attributes("A", playing: false, revision: 1), to: store)
        #expect(WidgetSnapshot.load(from: store)?.macConnected == false)
        // The Mac playing again is news the Mac itself sent.
        WidgetSnapshot.publish(attributes("A", playing: true, revision: 2), to: store)
        #expect(WidgetSnapshot.load(from: store)?.macConnected == nil)
        #expect(WidgetSnapshot.load(from: store)?.phase(at: Date(timeIntervalSince1970: 1_000_001)) == .playing)
    }

    @Test func reconnectingSaysNothingAboutTheMac() {
        let store = defaults()
        WidgetSnapshot.publish(attributes("A", playing: true, revision: 1), connected: true, to: store)
        WidgetSnapshot.markConnection(.reconnecting, in: store)
        #expect(WidgetSnapshot.load(from: store)?.macConnected == true)
    }

    @Test func aFailureIsRecordedAndClearedByTheNextSong() {
        let store = defaults()
        WidgetSnapshot.publish(attributes("A", playing: true, revision: 1), to: store)
        WidgetSnapshot.markNote("Mac didn’t answer", in: store)
        #expect(WidgetSnapshot.load(from: store)?.note?.message == "Mac didn’t answer")
        WidgetSnapshot.publish(attributes("A", playing: false, revision: 2), to: store)
        #expect(WidgetSnapshot.load(from: store)?.note != nil)
        WidgetSnapshot.publish(attributes("B", playing: true, revision: 3), to: store)
        #expect(WidgetSnapshot.load(from: store)?.note == nil)
    }

    @Test func aSnapshotFromAnEarlierBuildStillReads() throws {
        // As 22 November's build wrote it, without the playback widget's fields.
        let old = #"{"macName":"Mac","title":"A","artist":"B","macPlaying":true,"onIPhone":false,"updatedAt":0}"#
        let snapshot = try JSONDecoder().decode(WidgetSnapshot.self, from: Data(old.utf8))
        #expect(snapshot.title == "A")
        #expect(snapshot.revision == nil && snapshot.macConnected == nil)
    }

    @Test func theRelaysStateCarriesTheConnection() {
        var playback = message(revision: 3, state: .playing)
        playback.elapsedTime = 20
        let state = SessionState(sessionID: "s1", mac: PairedMac(id: "a", name: "Studio Mac"), macConnected: false, macAway: .asleep,
                                 playback: playback, attributes: nil)
        let snapshot = WidgetSnapshot.from(state, previous: nil)
        #expect(snapshot.macConnected == false && snapshot.macAway == .asleep)
        #expect(!snapshot.macPlaying)
        #expect(snapshot.title == "Song" && snapshot.revision == 3)
        let none = WidgetSnapshot.from(SessionState(sessionID: nil, mac: PairedMac(id: "a", name: "Studio Mac"), macConnected: true,
                                                    playback: nil, attributes: nil), previous: nil)
        #expect(none.title == nil && none.macConnected == true)
    }
}

/// A widget button's command, as the widget extension sends it (13 December 2026).
@Suite struct WidgetMacControlTests {
    private func state(_ playbackState: PlaybackState = .playing, revision: UInt64 = 1, session: String? = "s1", connected: Bool = true,
                       track trackValue: TrackMetadata? = track()) -> SessionState {
        SessionState(sessionID: session, mac: PairedMac(id: "a", name: "Studio Mac"), macConnected: connected,
                     playback: message(revision: revision, state: playbackState, track: trackValue), attributes: nil)
    }

    private func control(_ relay: FakeRelay) -> WidgetMacControl {
        WidgetMacControl(client: relay, sleep: { _ in })
    }

    @Test func playPauseFollowsTheStateItReadNotThePicture() async throws {
        let playingRelay = FakeRelay(state(.playing))
        await playingRelay.setAfterCommand(state(.paused, revision: 2))
        let outcome = try await control(playingRelay).perform(.playPause)
        #expect(await playingRelay.sent.map(\.command.kind) == [.pause])
        #expect(outcome.confirmed)
        #expect(outcome.state.playback?.state == .paused)

        let pausedRelay = FakeRelay(state(.paused))
        await pausedRelay.setAfterCommand(state(.playing, revision: 2))
        _ = try await control(pausedRelay).perform(.playPause)
        #expect(await pausedRelay.sent.map(\.command.kind) == [.play])
    }

    @Test func nextAndPreviousSendUnderTheSessionRead() async throws {
        let relay = FakeRelay(state())
        await relay.setAfterCommand(state(revision: 2, track: track("t2")))
        let outcome = try await control(relay).perform(.next)
        let sent = await relay.sent
        #expect(sent.map(\.command.kind) == [.next])
        #expect(sent.first?.sessionID == "s1")
        #expect(outcome.confirmed)
        _ = try await control(relay).perform(.previous)
        #expect(await relay.sent.last?.command.kind == .previous)
    }

    /// The Mac took the command, but its new state never arrived: not
    /// confirmed, and the widget shows what it last read, not a guess.
    @Test func aResultThatNeverArrivesIsNotConfirmed() async throws {
        let relay = FakeRelay(state(.playing, revision: 1))
        let outcome = try await control(relay).perform(.playPause)
        #expect(!outcome.confirmed)
        #expect(outcome.state.playback?.state == .playing)
        #expect(await relay.reads == 1 + WidgetMacControl.resultWaits.count)
    }

    @Test func nothingIsSentToAMacThatIsAway() async throws {
        var away = state(connected: false)
        away.macAway = .asleep
        let relay = FakeRelay(away)
        let error = await #expect(throws: WidgetMacControl.MacAway.self) { try await control(relay).perform(.next) }
        #expect(await relay.sent.isEmpty)
        #expect(WidgetMacControl.message(for: try #require(error)) == "Mac isn’t connected")
        // What the widget then shows: the Mac asleep, not the song still playing.
        let shown = WidgetSnapshot.from(try #require(error).state, previous: nil)
        #expect(shown.phase(at: Date()) == .macAway(.asleep))
    }

    @Test func nothingIsSentWithoutASong() async {
        let relay = FakeRelay(state(track: nil))
        await #expect(throws: TransportError.commandRejected(.noSession)) { try await control(relay).perform(.playPause) }
        #expect(await relay.sent.isEmpty)
    }

    @Test func aRefusalIsAnError() async {
        let relay = FakeRelay(state())
        await relay.refuse(with: .commandFailed)
        await #expect(throws: TransportError.commandRejected(.commandFailed)) { try await control(relay).perform(.next) }
    }

    @Test func aChangedSessionGetsOneMoreTry() async throws {
        let relay = FakeRelay(state(session: "old"))
        await relay.setCurrentSession("new")
        _ = try await control(relay).perform(.next)
        #expect(await relay.sent.map(\.sessionID) == ["old", "new"])
    }

    @Test func refreshOnlyReads() async throws {
        let relay = FakeRelay(state(connected: false))
        let outcome = try await control(relay).perform(.refresh)
        #expect(outcome.state.macConnected == false)
        #expect(await relay.sent.isEmpty)
    }

    @Test func everyMessageFitsAWidgetLine() {
        let errors: [any Error] = [TransportError.notPaired, TransportError.notConnected, TransportError.commandRejected(.noSession),
                                   TransportError.macUnreachable, TransportError.timedOut, TransportError.network("x"),
                                   TransportError.rateLimited(retryAfter: nil), TransportError.malformedResponse]
        for error in errors { #expect(WidgetMacControl.message(for: error).count <= 24) }
    }
}
