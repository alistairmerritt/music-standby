import Foundation
import Testing
@testable import StandByKit

/// The iPhone's session as the widgets see it, and the Mac's activity in the
/// widget snapshot (14 December 2026, adaptive listening).
@Suite struct PhoneSnapshotTests {
    private let t0 = Date(timeIntervalSince1970: 3_000_000)
    private let song = ListeningTrack(title: "Morning Ferry", artist: "Fen Lights", album: "Crossings", catalogID: "1799999999", duration: 200)

    private func defaults() -> UserDefaults {
        let name = "PhoneSnapshotTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func aPlayingSongIsTrustedUntilItShouldHaveEnded() {
        let snapshot = PhoneSnapshot(track: song, playback: .playing, position: 60, seenAt: t0)
        let end = t0.addingTimeInterval(140 + WidgetSnapshot.songEndGrace)
        let confirmed = t0.addingTimeInterval(PhoneSnapshot.confirmedFor)
        // Just seen: as it was.
        #expect(snapshot.session(at: t0.addingTimeInterval(60)).isPlaying)
        #expect(snapshot.session(at: t0.addingTimeInterval(60)).label == "Playing on iPhone")
        // A while later, probably still: in restrained words, and not "playing".
        #expect(snapshot.session(at: confirmed).freshness == .unconfirmed)
        #expect(snapshot.session(at: end.addingTimeInterval(-1)).label == "On iPhone")
        #expect(!snapshot.session(at: end.addingTimeInterval(-1)).isPlaying)
        #expect(snapshot.session(at: end).freshness == .stale)
        #expect(snapshot.session(at: end).label == "Last played on iPhone")
        #expect(snapshot.changeDates(after: t0) == [confirmed, end])
        #expect(snapshot.changeDates(after: confirmed) == [end])
    }

    /// Review §10: never only the song's end.
    @Test func noSnapshotIsTrustedForMoreThanTenMinutes() {
        let long = ListeningTrack(title: "Tidewater (Extended)", artist: "Brennan & Hale", catalogID: "1", duration: 40 * 60)
        let playing = PhoneSnapshot(track: long, playback: .playing, position: 0, seenAt: t0)
        #expect(playing.trustedUntil == t0.addingTimeInterval(PhoneSnapshot.trustedFor))
        let unknownLength = PhoneSnapshot(track: ListeningTrack(title: "Allotment", artist: "The Small Holdings"), playback: .playing,
                                          position: 0, seenAt: t0)
        #expect(unknownLength.trustedUntil == t0.addingTimeInterval(PhoneSnapshot.trustedFor))
        let paused = PhoneSnapshot(track: song, playback: .paused, position: 60, seenAt: t0)
        #expect(paused.trustedUntil == t0.addingTimeInterval(PhoneSnapshot.trustedFor))
        #expect(paused.session(at: t0.addingTimeInterval(PhoneSnapshot.trustedFor)).label == "Last played on iPhone")
        let stopped = PhoneSnapshot(track: song, playback: .stopped, position: 0, seenAt: t0)
        #expect(stopped.session(at: t0).freshness == .stale)
    }

    @Test func aPausedSongAges() {
        let snapshot = PhoneSnapshot(track: song, playback: .paused, position: 60, seenAt: t0)
        #expect(snapshot.session(at: t0.addingTimeInterval(60)).label == "Paused on iPhone")
        #expect(snapshot.session(at: t0.addingTimeInterval(WidgetSnapshot.pausedTrustedFor)).label == "Last played on iPhone")
    }

    @Test func savesAndLoads() {
        let defaults = defaults()
        let snapshot = PhoneSnapshot(track: song, playback: .paused, position: 60, seenAt: t0, artworkID: "1799999999")
        PhoneSnapshot.publish(snapshot, to: defaults, reload: false)
        #expect(PhoneSnapshot.load(from: defaults) == snapshot)
        PhoneSnapshot.clear(in: defaults, reload: false)
        #expect(PhoneSnapshot.load(from: defaults) == nil)
    }

    @Test func onlyAChangeAWidgetWouldShowIsWorthAReload() {
        let snapshot = PhoneSnapshot(track: song, playback: .playing, position: 60, seenAt: t0)
        var later = snapshot
        later.seenAt = t0.addingTimeInterval(10)
        later.position = 70
        #expect(!later.looksDifferent(from: snapshot))
        later.playback = .paused
        #expect(later.looksDifferent(from: snapshot))
        var seeked = snapshot
        seeked.position = 150
        #expect(seeked.looksDifferent(from: snapshot))
    }

    @Test func aPausedSongSeenAgainMuchLaterIsWorthAReload() {
        let snapshot = PhoneSnapshot(track: song, playback: .paused, position: 60, seenAt: t0)
        var again = snapshot
        again.seenAt = t0.addingTimeInterval(60)
        #expect(!again.looksDifferent(from: snapshot))
        again.seenAt = t0.addingTimeInterval(PhoneSnapshot.revouchedAfter + 1)
        #expect(again.looksDifferent(from: snapshot), "its Last played would come at the old time")
    }

    @Test func thePhonesReadingAsASession() {
        let here = PhoneNowPlaying(catalogID: "1799999999", position: 30, isPlaying: false, title: "Morning Ferry",
                                   artist: "Fen Lights", album: "Crossings", duration: 200)
        #expect(here.track == song)
        #expect(here.playback == .paused)
        #expect(here.isSong(song))
        #expect(!here.isSong(ListeningTrack(title: "Morning Ferry", artist: "Fen Lights", catalogID: "1700000000")),
                "another catalogue ID is another song, whatever its name")
        var stopped = here
        stopped.isStopped = true
        #expect(stopped.playback == .stopped)
        stopped.isPlaying = true
        #expect(stopped.playback == .playing)
        let untitled = PhoneNowPlaying(catalogID: "1799999999", position: 0, isPlaying: true)
        #expect(untitled.track == nil, "nothing to show without a title")
        #expect(!untitled.isSong(song))
    }

    @Test func thePrimaryIsSaved() {
        let defaults = defaults()
        #expect(ListeningPrimary.load(from: defaults) == nil)
        ListeningPrimary.save(.iPhone, to: defaults)
        #expect(ListeningPrimary.load(from: defaults) == .iPhone)
        ListeningPrimary.save(nil, to: defaults)
        #expect(ListeningPrimary.load(from: defaults) == nil)
    }

    // MARK: The widgets' state

    private func macSnapshot(playing: Bool, at elapsed: TimeInterval = 54, captured: Date) -> WidgetSnapshot {
        let attributes = MacPlaybackAttributes(id: "s", macName: "Studio Mac", revision: 1, isPlaying: playing, elapsedTime: elapsed,
                                               timestamp: captured,
                                               track: SessionTrack(id: "t", title: "Low Sun", artist: "Drift Hotel", album: "Breakwater",
                                                                   duration: 214, artworkID: nil),
                                               canGoNext: true, canGoPrevious: true)
        return WidgetSnapshot.from(attributes, previous: nil, now: captured)
    }

    @Test func theMacsActivityTravelsInItsSnapshot() {
        let playing = macSnapshot(playing: true, at: 0, captured: t0)
        #expect(playing.activity?.wasPlaying == true)
        var attributes = MacPlaybackAttributes(id: "s", macName: "Studio Mac", revision: 2, isPlaying: false, elapsedTime: 54,
                                               timestamp: t0.addingTimeInterval(54),
                                               track: SessionTrack(id: "t", title: "Low Sun", artist: "Drift Hotel", album: "Breakwater",
                                                                   duration: 214, artworkID: nil),
                                               canGoNext: true, canGoPrevious: true)
        let paused = WidgetSnapshot.from(attributes, previous: playing, now: t0.addingTimeInterval(55))
        #expect(paused.activity?.lastActiveAt == t0.addingTimeInterval(54))
        // The same paused state, re-read an hour later: no new activity, and
        // nothing for a widget to redraw.
        attributes.revision = 3
        attributes.timestamp = t0.addingTimeInterval(3654)
        let resent = WidgetSnapshot.from(attributes, previous: paused, now: t0.addingTimeInterval(3655))
        #expect(resent.activity?.lastActiveAt == t0.addingTimeInterval(54))
        #expect(!resent.looksDifferent(from: paused))
    }

    @Test func theWidgetsFollowTheIPhoneWhileItPlays() {
        let mac = macSnapshot(playing: false, captured: t0)
        let phone = PhoneSnapshot(track: song, playback: .playing, position: 10, seenAt: t0.addingTimeInterval(30),
                                  activity: DeviceActivity.phone(after: nil, playing: true, trackKey: song.key, position: 10,
                                                                 now: t0.addingTimeInterval(30)))
        let now = ListeningPrimary.widgetState(mac: mac, phone: phone, at: t0.addingTimeInterval(40), previous: nil)
        #expect(now.primary == .iPhone)
        // Long after the iPhone's song should have ended, unseen since: it's
        // history, and the more recent of the two still leads.
        let later = ListeningPrimary.widgetState(mac: mac, phone: phone, at: t0.addingTimeInterval(4000), previous: nil)
        #expect(later.primarySession?.label == "Last played on iPhone")
    }

    @Test func theWidgetsFollowTheMacWhenItPlays() {
        let mac = macSnapshot(playing: true, at: 0, captured: t0.addingTimeInterval(100))
        let phone = PhoneSnapshot(track: song, playback: .paused, position: 10, seenAt: t0,
                                  activity: DeviceActivity.phone(after: nil, playing: true, trackKey: song.key, position: 10, now: t0))
        let state = ListeningPrimary.widgetState(mac: mac, phone: phone, at: t0.addingTimeInterval(110), previous: .iPhone)
        #expect(state.primary == .mac)
        #expect(state.primarySession?.label == "Playing on Mac")
    }

    @Test func anAwayMacIsHistory() {
        var mac = macSnapshot(playing: true, at: 0, captured: t0)
        mac.macConnected = false
        mac.macAway = .asleep
        let session = mac.macSession(at: t0.addingTimeInterval(10))
        #expect(session?.isPlaying == false)
        #expect(session?.label == "Last played on Mac")
    }
}
