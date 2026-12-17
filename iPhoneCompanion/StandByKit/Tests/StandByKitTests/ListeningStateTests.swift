import Foundation
import Testing
@testable import StandByKit

/// Which listening session leads (14 December 2026, adaptive listening): the
/// one playing, or the one that last moved, judged by meaningful playback
/// and never by when an update arrived.
@Suite struct ListeningStateTests {
    private let t0 = Date(timeIntervalSince1970: 3_000_000)

    private let rubyRose = ListeningTrack(title: "Low Sun", artist: "Drift Hotel", album: "Breakwater", catalogID: "1800000001")
    private let chiaroscuro = ListeningTrack(title: "Morning Ferry", artist: "Fen Lights", album: "Crossings", catalogID: "1799999999")

    private func mac(_ playback: DevicePlayback, active: TimeInterval? = nil, started: TimeInterval? = nil,
                     freshness: DeviceFreshness = .live) -> DeviceSession {
        DeviceSession(device: .mac, track: rubyRose, playback: playback, freshness: freshness,
                      activity: activity(playback == .playing, active: active, started: started))
    }

    private func phone(_ playback: DevicePlayback, active: TimeInterval? = nil, started: TimeInterval? = nil) -> DeviceSession {
        DeviceSession(device: .iPhone, track: chiaroscuro, playback: playback,
                      activity: activity(playback == .playing, active: active, started: started))
    }

    private func activity(_ playing: Bool, active: TimeInterval?, started: TimeInterval?) -> DeviceActivity? {
        guard active != nil || started != nil else { return nil }
        return DeviceActivity(lastActiveAt: active.map { t0.addingTimeInterval($0) }, startedAt: started.map { t0.addingTimeInterval($0) },
                              wasPlaying: playing, trackKey: nil, position: nil, seenAt: t0)
    }

    // MARK: The brief's table

    @Test func macPlayingIPhoneInactive() {
        #expect(ListeningState.resolve(mac: mac(.playing, active: 10, started: 0), iPhone: phone(.paused, active: 5)).primary == .mac)
        #expect(ListeningState.resolve(mac: mac(.playing), iPhone: nil).primary == .mac)
    }

    @Test func iPhonePlayingMacInactive() {
        #expect(ListeningState.resolve(mac: mac(.paused, active: 100), iPhone: phone(.playing, active: 50, started: 40)).primary == .iPhone)
        // However recently the Mac paused: the iPhone is what's playing.
        #expect(ListeningState.resolve(mac: mac(.paused, active: 1000), iPhone: phone(.playing)).primary == .iPhone)
    }

    @Test func bothPausedTheMostRecentLeads() {
        #expect(ListeningState.resolve(mac: mac(.paused, active: 100), iPhone: phone(.paused, active: 50)).primary == .mac)
        #expect(ListeningState.resolve(mac: mac(.paused, active: 50), iPhone: phone(.paused, active: 100)).primary == .iPhone)
    }

    @Test func bothPlayingTheOneStartedLastLeads() {
        #expect(ListeningState.resolve(mac: mac(.playing, active: 200, started: 0), iPhone: phone(.playing, active: 200, started: 60)).primary == .iPhone)
        #expect(ListeningState.resolve(mac: mac(.playing, active: 200, started: 90), iPhone: phone(.playing, active: 200, started: 60)).primary == .mac)
    }

    @Test func bothPlayingWithNoWayToTellKeepsTheChoice() {
        let both = (mac(.playing), phone(.playing))
        #expect(ListeningState.resolve(mac: both.0, iPhone: both.1, previous: .iPhone).primary == .iPhone)
        #expect(ListeningState.resolve(mac: both.0, iPhone: both.1, previous: .mac).primary == .mac)
        // A tie within two seconds is no way to tell either.
        #expect(ListeningState.resolve(mac: mac(.playing, started: 10), iPhone: phone(.playing, started: 11), previous: .mac).primary == .mac)
        #expect(ListeningState.resolve(mac: mac(.playing, started: 10), iPhone: phone(.playing, started: 11), previous: .iPhone).primary == .iPhone)
        // With nothing at all to go on, the Mac, as before.
        #expect(ListeningState.resolve(mac: both.0, iPhone: both.1).primary == .mac)
    }

    @Test func macUnavailableIPhonePlaying() {
        let away = mac(.playing, active: 500, started: 400, freshness: .unavailable(.asleep))
        #expect(!away.isPlaying)
        #expect(ListeningState.resolve(mac: away, iPhone: phone(.playing, active: 100, started: 90)).primary == .iPhone)
    }

    @Test func macPlayingIPhoneUnreadable() {
        #expect(ListeningState.resolve(mac: mac(.playing), iPhone: nil).primary == .mac)
    }

    @Test func noHistoryIsEmpty() {
        let state = ListeningState.resolve(mac: nil, iPhone: nil)
        #expect(state.isEmpty)
        #expect(state.primarySession == nil)
        #expect(state.secondarySession == nil)
    }

    @Test func aReconnectingMacIsNotPlaying() {
        let reconnecting = mac(.playing, active: 500, started: 400, freshness: .unconfirmed)
        #expect(!reconnecting.isPlaying)
        #expect(reconnecting.label == "On Mac")
        // Paused on the iPhone more recently than the Mac's last known play.
        #expect(ListeningState.resolve(mac: reconnecting, iPhone: phone(.paused, active: 600)).primary == .iPhone)
    }

    @Test func secondaryIsTheOtherDevice() {
        let state = ListeningState.resolve(mac: mac(.paused, active: 1), iPhone: phone(.playing))
        #expect(state.primarySession?.device == .iPhone)
        #expect(state.secondarySession?.device == .mac)
    }

    @Test func labels() {
        #expect(mac(.playing).label == "Playing on Mac")
        #expect(mac(.paused).label == "Paused on Mac")
        #expect(phone(.playing).label == "Playing on iPhone")
        #expect(phone(.paused).label == "Paused on iPhone")
        #expect(mac(.paused, freshness: .unavailable(.lost)).label == "Last played on Mac")
        #expect(DeviceSession(device: .iPhone, track: chiaroscuro, playback: .stopped).label == "Last played on iPhone")
        #expect(DeviceSession(device: .iPhone, track: chiaroscuro, playback: .playing, freshness: .stale).label == "Last played on iPhone")
    }

    @Test func sameSong() {
        var other = rubyRose
        other.title = "Low Sun (Live)"
        #expect(rubyRose.isSameSong(as: rubyRose))
        // The catalogue ID decides when both have one.
        #expect(rubyRose.isSameSong(as: other))
        other.catalogID = nil
        #expect(!rubyRose.isSameSong(as: other))
    }

    // MARK: The Mac's activity, from its own times

    @Test func macStartsAndPausesAtItsOwnTimes() {
        var activity = DeviceActivity.mac(after: nil, playing: false, trackKey: "a", position: 10, capturedAt: t0)
        activity = .mac(after: activity, playing: true, trackKey: "a", position: 10, capturedAt: t0.addingTimeInterval(60))
        #expect(activity.startedAt == t0.addingTimeInterval(60))
        #expect(activity.lastActiveAt == t0.addingTimeInterval(60))
        // The next song while playing isn't a new start.
        activity = .mac(after: activity, playing: true, trackKey: "b", position: 0, capturedAt: t0.addingTimeInterval(300))
        #expect(activity.startedAt == t0.addingTimeInterval(60))
        activity = .mac(after: activity, playing: false, trackKey: "b", position: 40, capturedAt: t0.addingTimeInterval(340))
        #expect(activity.startedAt == nil)
        #expect(activity.lastActiveAt == t0.addingTimeInterval(340))
    }

    @Test func theSamePausedStateAgainIsNotActivity() {
        let paused = DeviceActivity.mac(after: .mac(after: nil, playing: true, trackKey: "a", position: 30, capturedAt: t0),
                                        playing: false, trackKey: "a", position: 40, capturedAt: t0.addingTimeInterval(10))
        // Re-read and re-sent hours later, as on a reconnection.
        let resent = DeviceActivity.mac(after: paused, playing: false, trackKey: "a", position: 40.5, capturedAt: t0.addingTimeInterval(7200))
        #expect(resent.lastActiveAt == t0.addingTimeInterval(10))
    }

    @Test func aLateOlderStateChangesNothing() {
        let paused = DeviceActivity.mac(after: .mac(after: nil, playing: true, trackKey: "a", position: 30, capturedAt: t0),
                                        playing: false, trackKey: "a", position: 40, capturedAt: t0.addingTimeInterval(10))
        let late = DeviceActivity.mac(after: paused, playing: true, trackKey: "a", position: 35, capturedAt: t0.addingTimeInterval(5))
        #expect(late == paused)
    }

    @Test func aSkipWhilePausedIsActivity() {
        let paused = DeviceActivity.mac(after: nil, playing: false, trackKey: "a", position: 40, capturedAt: t0)
        let skipped = DeviceActivity.mac(after: paused, playing: false, trackKey: "b", position: 0, capturedAt: t0.addingTimeInterval(900))
        #expect(skipped.lastActiveAt == t0.addingTimeInterval(900))
    }

    @Test func musicQuittingWhilePausedIsNotActivity() {
        let paused = DeviceActivity.mac(after: .mac(after: nil, playing: true, trackKey: "a", position: 0, capturedAt: t0),
                                        playing: false, trackKey: "a", position: 40, capturedAt: t0.addingTimeInterval(40))
        let quit = DeviceActivity.mac(after: paused, playing: false, trackKey: nil, position: 0, capturedAt: t0.addingTimeInterval(4000))
        #expect(quit.lastActiveAt == t0.addingTimeInterval(40))
    }

    // MARK: The iPhone's activity, as read here

    @Test func aPhoneSeenPlayingIsActiveNow() {
        let first = DeviceActivity.phone(after: nil, playing: true, trackKey: "x", position: 20, now: t0)
        #expect(first.lastActiveAt == t0)
        #expect(first.startedAt == nil)
        let paused = DeviceActivity.phone(after: first, playing: false, trackKey: "x", position: 21, now: t0.addingTimeInterval(1))
        #expect(paused.lastActiveAt == t0.addingTimeInterval(1))
        let resumed = DeviceActivity.phone(after: paused, playing: true, trackKey: "x", position: 21, now: t0.addingTimeInterval(3))
        #expect(resumed.startedAt == t0.addingTimeInterval(3))
    }

    @Test func aPausedSongFoundFirstIsNotRecent() {
        // Apple Music keeps its last song for weeks.
        let first = DeviceActivity.phone(after: nil, playing: false, trackKey: "x", position: 20, now: t0)
        #expect(first.lastActiveAt == nil)
        let dated = DeviceActivity.phone(after: nil, playing: false, trackKey: "x", position: 20, now: t0,
                                         lastPlayedDate: t0.addingTimeInterval(-86_400))
        #expect(dated.lastActiveAt == t0.addingTimeInterval(-86_400))
    }

    @Test func anUnchangedPausedSongStaysWhereItWas() {
        let first = DeviceActivity.phone(after: nil, playing: false, trackKey: "x", position: 20, now: t0)
        let later = DeviceActivity.phone(after: first, playing: false, trackKey: "x", position: 20, now: t0.addingTimeInterval(3600))
        #expect(later.lastActiveAt == nil)
    }

    @Test func aChangeUnseenIsDatedNoLaterThanTheEvidence() {
        // Read at t0 paused at 20 s; an hour later, paused at 140 s of the
        // same song: it played at least 120 s after t0.
        let first = DeviceActivity.phone(after: nil, playing: false, trackKey: "x", position: 20, now: t0)
        let later = DeviceActivity.phone(after: first, playing: false, trackKey: "x", position: 140, now: t0.addingTimeInterval(3600))
        #expect(later.lastActiveAt == t0.addingTimeInterval(120))
        // Another song, 30 s in: at least 30 s after t0.
        let other = DeviceActivity.phone(after: first, playing: false, trackKey: "y", position: 30, now: t0.addingTimeInterval(3600))
        #expect(other.lastActiveAt == t0.addingTimeInterval(30))
        // The library's last played date, when it's between the reads, is better evidence.
        let dated = DeviceActivity.phone(after: first, playing: false, trackKey: "y", position: 30, now: t0.addingTimeInterval(3600),
                                         lastPlayedDate: t0.addingTimeInterval(3000))
        #expect(dated.lastActiveAt == t0.addingTimeInterval(3000))
    }

    @Test func aPlayLeftUnwatchedEndsNoEarlierThanTheEvidence() {
        let playing = DeviceActivity.phone(after: nil, playing: true, trackKey: "x", position: 20, now: t0)
        // Second Chair went to the background; back two hours later, paused 90 s on.
        let later = DeviceActivity.phone(after: playing, playing: false, trackKey: "x", position: 110, now: t0.addingTimeInterval(7200))
        #expect(later.lastActiveAt == t0.addingTimeInterval(90))
    }

    @Test func aHandOverIsAChoice() {
        let paused = DeviceActivity.phone(after: nil, playing: false, trackKey: "x", position: 20, now: t0)
        let chosen = paused.chosen(at: t0.addingTimeInterval(50))
        #expect(chosen.startedAt == t0.addingTimeInterval(50))
        #expect(chosen.lastActiveAt == t0.addingTimeInterval(50))
        #expect(chosen.wasPlaying)
    }

    // MARK: Scenarios

    /// The brief's example: Ruby Rose last played on the Mac, both paused.
    @Test func lastPlayedOnMacLeadsWhenTheMacWasLast() {
        var phoneActivity = DeviceActivity.phone(after: nil, playing: true, trackKey: chiaroscuro.key, position: 10, now: t0)
        phoneActivity = .phone(after: phoneActivity, playing: false, trackKey: chiaroscuro.key, position: 70, now: t0.addingTimeInterval(60))
        var macActivity = DeviceActivity.mac(after: nil, playing: false, trackKey: rubyRose.key, position: 0, capturedAt: t0)
        macActivity = .mac(after: macActivity, playing: true, trackKey: rubyRose.key, position: 0, capturedAt: t0.addingTimeInterval(120))
        macActivity = .mac(after: macActivity, playing: false, trackKey: rubyRose.key, position: 54, capturedAt: t0.addingTimeInterval(174))
        let state = ListeningState.resolve(
            mac: DeviceSession(device: .mac, track: rubyRose, playback: .paused, activity: macActivity),
            iPhone: DeviceSession(device: .iPhone, track: chiaroscuro, playback: .paused, activity: phoneActivity))
        #expect(state.primarySession?.track == rubyRose)
    }

    /// And Chiaroscuro, when the iPhone was last.
    @Test func lastPlayedOnIPhoneLeadsWhenTheIPhoneWasLast() {
        var macActivity = DeviceActivity.mac(after: nil, playing: true, trackKey: rubyRose.key, position: 0, capturedAt: t0)
        macActivity = .mac(after: macActivity, playing: false, trackKey: rubyRose.key, position: 54, capturedAt: t0.addingTimeInterval(54))
        var phoneActivity = DeviceActivity.phone(after: nil, playing: true, trackKey: chiaroscuro.key, position: 0, now: t0.addingTimeInterval(100))
        phoneActivity = .phone(after: phoneActivity, playing: false, trackKey: chiaroscuro.key, position: 30, now: t0.addingTimeInterval(130))
        let state = ListeningState.resolve(
            mac: DeviceSession(device: .mac, track: rubyRose, playback: .paused, activity: macActivity),
            iPhone: DeviceSession(device: .iPhone, track: chiaroscuro, playback: .paused, activity: phoneActivity))
        #expect(state.primarySession?.track == chiaroscuro)
        #expect(state.secondarySession?.track == rubyRose)
    }

    /// The Mac's state re-sent on a reconnection, an hour on, doesn't take
    /// the lead back from the iPhone's more recent pause.
    @Test func aReconnectionDoesNotMoveTheLead() {
        var macActivity = DeviceActivity.mac(after: nil, playing: true, trackKey: rubyRose.key, position: 0, capturedAt: t0)
        macActivity = .mac(after: macActivity, playing: false, trackKey: rubyRose.key, position: 54, capturedAt: t0.addingTimeInterval(54))
        var phoneActivity = DeviceActivity.phone(after: nil, playing: true, trackKey: chiaroscuro.key, position: 0, now: t0.addingTimeInterval(100))
        phoneActivity = .phone(after: phoneActivity, playing: false, trackKey: chiaroscuro.key, position: 30, now: t0.addingTimeInterval(130))
        macActivity = .mac(after: macActivity, playing: false, trackKey: rubyRose.key, position: 54, capturedAt: t0.addingTimeInterval(3700))
        let state = ListeningState.resolve(
            mac: DeviceSession(device: .mac, track: rubyRose, playback: .paused, activity: macActivity),
            iPhone: DeviceSession(device: .iPhone, track: chiaroscuro, playback: .paused, activity: phoneActivity),
            previous: .iPhone)
        #expect(state.primary == .iPhone)
    }

    /// Continue on iPhone: the iPhone starts the Mac's song and the Mac pauses.
    @Test func continueOnIPhoneMovesTheLead() {
        var macActivity = DeviceActivity.mac(after: nil, playing: true, trackKey: rubyRose.key, position: 0, capturedAt: t0)
        let phoneActivity = DeviceActivity.phone(after: nil, playing: false, trackKey: chiaroscuro.key, position: 0, now: t0)
            .chosen(at: t0.addingTimeInterval(60))
        macActivity = .mac(after: macActivity, playing: false, trackKey: rubyRose.key, position: 60, capturedAt: t0.addingTimeInterval(61))
        // The Mac's pause lands a second after the phone starts: the phone plays, so it leads.
        let state = ListeningState.resolve(
            mac: DeviceSession(device: .mac, track: rubyRose, playback: .paused, activity: macActivity),
            iPhone: DeviceSession(device: .iPhone, track: rubyRose, playback: .playing, activity: phoneActivity))
        #expect(state.primary == .iPhone)
    }
}
