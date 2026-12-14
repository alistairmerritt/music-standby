import Foundation
import Testing
@testable import StandByKit

/// The primary under the things that happen by themselves (15 December
/// 2026, adaptive listening review §7): reconnecting, restarts, songs
/// playing on, interruptions, late and repeated states, clocks a little
/// apart. None of them may move the lead; only a start, pause or skip can.
@Suite struct ListeningReliabilityTests {
    private let t0 = Date(timeIntervalSince1970: 3_000_000)
    private let macTrack = ListeningTrack(title: "Low Sun", artist: "Drift Hotel", album: "Breakwater", catalogID: "1800000001")
    private let phoneTrack = ListeningTrack(title: "Morning Ferry", artist: "Fen Lights", album: "Crossings", catalogID: "1799999999")

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func mac(_ activity: DeviceActivity, playing: Bool) -> DeviceSession {
        DeviceSession(device: .mac, track: macTrack, playback: playing ? .playing : .paused, activity: activity)
    }

    private func phone(_ activity: DeviceActivity, playing: Bool) -> DeviceSession {
        DeviceSession(device: .iPhone, track: phoneTrack, playback: playing ? .playing : .paused, activity: activity)
    }

    // MARK: First sight

    @Test func aMacFirstSeenPausedHasNoTimeOfItsOwn() {
        let first = DeviceActivity.mac(after: nil, playing: false, trackKey: "a", position: 72, capturedAt: at(86_400))
        #expect(first.lastActiveAt == nil, "a paused state's capture time isn't when it was last played")
        // The iPhone paused an hour before Second Chair first saw the Mac.
        let iPhone = DeviceActivity.phone(after: nil, playing: false, trackKey: "b", position: 40, now: at(86_400),
                                          lastPlayedDate: at(82_800))
        #expect(ListeningState.resolve(mac: mac(first, playing: false), iPhone: phone(iPhone, playing: false)).primary == .iPhone)
    }

    @Test func aMacReconnectingWithTheSamePausedStateChangesNothing() {
        // Seen pausing at t0; the iPhone played until an hour later; the
        // Mac reconnects the next day with the same state, freshly captured.
        var macActivity = DeviceActivity.mac(after: nil, playing: true, trackKey: "a", position: 30, capturedAt: t0)
        macActivity = .mac(after: macActivity, playing: false, trackKey: "a", position: 40, capturedAt: at(10))
        let paused = macActivity.lastActiveAt
        macActivity = .mac(after: macActivity, playing: false, trackKey: "a", position: 40.4, capturedAt: at(86_400))
        #expect(macActivity.lastActiveAt == paused)
        var phoneActivity = DeviceActivity.phone(after: nil, playing: true, trackKey: "b", position: 0, now: at(20))
        phoneActivity = .phone(after: phoneActivity, playing: false, trackKey: "b", position: 3600, now: at(3620))
        #expect(ListeningState.resolve(mac: mac(macActivity, playing: false), iPhone: phone(phoneActivity, playing: false),
                                       previous: .iPhone).primary == .iPhone)
    }

    @Test func musicOpeningWithItsLastSongIsntActivity() {
        // Music quit (nothing loaded), then opened at login with the last song paused.
        var activity = DeviceActivity.mac(after: nil, playing: false, trackKey: nil, position: 0, capturedAt: t0)
        activity = .mac(after: activity, playing: false, trackKey: "a", position: 72, capturedAt: at(60))
        #expect(activity.lastActiveAt == nil)
        // A skip while paused, from then on, is.
        activity = .mac(after: activity, playing: false, trackKey: "c", position: 0, capturedAt: at(120))
        #expect(activity.lastActiveAt == at(120))
    }

    // MARK: Both playing

    @Test func anUnknownStartNeverTakesTheLead() {
        // The Mac seen starting at 100 s; the iPhone first seen playing at
        // 200 s, having started at some point before.
        var macActivity = DeviceActivity.mac(after: nil, playing: false, trackKey: "a", position: 0, capturedAt: t0)
        macActivity = .mac(after: macActivity, playing: true, trackKey: "a", position: 0, capturedAt: at(100))
        let phoneActivity = DeviceActivity.phone(after: nil, playing: true, trackKey: "b", position: 50, now: at(200))
        #expect(phoneActivity.startedAt == nil && phoneActivity.playingBy == at(200))
        for previous in [ListeningDevice.mac, .iPhone] {
            #expect(ListeningState.resolve(mac: mac(macActivity, playing: true), iPhone: phone(phoneActivity, playing: true),
                                           previous: previous).primary == previous, "can't be told: kept")
        }
        // A start seen after the iPhone was already playing is known to be later.
        var later = macActivity
        later = .mac(after: later, playing: false, trackKey: "a", position: 10, capturedAt: at(250))
        later = .mac(after: later, playing: true, trackKey: "a", position: 10, capturedAt: at(300))
        #expect(ListeningState.resolve(mac: mac(later, playing: true), iPhone: phone(phoneActivity, playing: true),
                                       previous: .iPhone).primary == .mac)
    }

    @Test func appleMusicPlayingOnToItsNextSongIsntAStart() {
        // The iPhone seen starting at 0; the Mac started at 100 s and leads.
        var phoneActivity = DeviceActivity.phone(after: nil, playing: false, trackKey: "b", position: 0, now: t0)
        phoneActivity = .phone(after: phoneActivity, playing: true, trackKey: "b", position: 0, now: at(1))
        var macActivity = DeviceActivity.mac(after: nil, playing: false, trackKey: "a", position: 0, capturedAt: at(50))
        macActivity = .mac(after: macActivity, playing: true, trackKey: "a", position: 0, capturedAt: at(100))
        #expect(ListeningState.resolve(mac: mac(macActivity, playing: true), iPhone: phone(phoneActivity, playing: true)).primary == .mac)
        // Home off screen for ten minutes; the album has played on.
        phoneActivity = .phone(after: phoneActivity, playing: true, trackKey: "b2", position: 30, now: at(601))
        #expect(phoneActivity.startedAt == at(1), "the same run")
        #expect(ListeningState.resolve(mac: mac(macActivity, playing: true), iPhone: phone(phoneActivity, playing: true),
                                       previous: .mac).primary == .mac)
    }

    @Test func aCallInterruptingTheIPhoneIsntANewStartWhenItResumes() {
        var phoneActivity = DeviceActivity.phone(after: nil, playing: false, trackKey: "b", position: 0, now: t0)
        phoneActivity = .phone(after: phoneActivity, playing: true, trackKey: "b", position: 0, now: at(1))
        // Interrupted by a call, then resumed by the system.
        phoneActivity = .phone(after: phoneActivity, playing: false, trackKey: "b", position: 60, now: at(61), interrupted: true)
        phoneActivity = .phone(after: phoneActivity, playing: true, trackKey: "b", position: 61, now: at(400))
        #expect(phoneActivity.startedAt == at(1))
        // Paused by the person and played again: that is a start.
        phoneActivity = .phone(after: phoneActivity, playing: false, trackKey: "b", position: 62, now: at(401))
        phoneActivity = .phone(after: phoneActivity, playing: true, trackKey: "b", position: 62, now: at(402))
        #expect(phoneActivity.startedAt == at(402))
    }

    // MARK: Order and clocks

    @Test func lateAndRepeatedMacStatesChangeNothing() {
        var activity = DeviceActivity.mac(after: nil, playing: true, trackKey: "a", position: 0, capturedAt: t0)
        activity = .mac(after: activity, playing: false, trackKey: "a", position: 30, capturedAt: at(30))
        let settled = activity
        // The playing state again, captured before the pause, arriving late.
        #expect(DeviceActivity.mac(after: activity, playing: true, trackKey: "a", position: 20, capturedAt: at(20)) == settled)
        // The same paused state sent again (a reconnect).
        let repeated = DeviceActivity.mac(after: activity, playing: false, trackKey: "a", position: 30, capturedAt: at(30))
        #expect(repeated.lastActiveAt == settled.lastActiveAt && repeated.startedAt == settled.startedAt)
    }

    @Test func clocksUnderTwoSecondsApartKeepThePrevious() {
        // Each paused within a second of the other, by its own clock.
        let macActivity = DeviceActivity(lastActiveAt: at(101.5), startedAt: nil, wasPlaying: false, trackKey: "a", position: 0, seenAt: at(101.5))
        let phoneActivity = DeviceActivity(lastActiveAt: at(100), startedAt: nil, wasPlaying: false, trackKey: "b", position: 0, seenAt: at(100))
        for previous in [ListeningDevice.mac, .iPhone] {
            #expect(ListeningState.resolve(mac: mac(macActivity, playing: false), iPhone: phone(phoneActivity, playing: false),
                                           previous: previous).primary == previous)
        }
    }

    @Test func anActivityWrittenBeforePlayingByStillReads() throws {
        let old = #"{"wasPlaying":true,"seenAt":0,"startedAt":10}"#
        let activity = try JSONDecoder().decode(DeviceActivity.self, from: Data(old.utf8))
        #expect(activity.playingBy == nil && activity.latestStart == Date(timeIntervalSinceReferenceDate: 10))
    }
}
