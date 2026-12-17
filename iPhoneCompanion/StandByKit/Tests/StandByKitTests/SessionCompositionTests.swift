import Foundation
import Testing
@testable import StandByKit

/// Home's two sessions and the hand-over assumption (14 December 2026,
/// adaptive listening review §7–8).
@Suite struct SessionCompositionTests {
    private let t0 = Date(timeIntervalSince1970: 4_000_000)
    private let lowSun = ListeningTrack(title: "Low Sun", artist: "Drift Hotel", album: "Breakwater", catalogID: "1800000001")
    private let ferry = ListeningTrack(title: "Morning Ferry", artist: "Fen Lights", album: "Crossings", catalogID: "1799999999")

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func mac(playing: Bool, revision: UInt64 = 10, track: ListeningTrack? = nil,
                     freshness: DeviceFreshness = .live) -> SessionComposition.Mac {
        .init(track: track ?? lowSun, isPlaying: playing, revision: revision, freshness: freshness, activity: nil)
    }

    private func phone(_ track: ListeningTrack, playing: Bool) -> DeviceSession {
        DeviceSession(device: .iPhone, track: track, playback: playing ? .playing : .paused)
    }

    private func toPhone(at seconds: TimeInterval = 0) -> HandoverAssumption {
        HandoverAssumption(destination: .iPhone, track: lowSun, landedAt: at(seconds), macRevision: 10)
    }

    private func toMac(_ track: ListeningTrack) -> HandoverAssumption {
        HandoverAssumption(destination: .mac, track: track, landedAt: t0, macRevision: 11)
    }

    // MARK: Continue on iPhone just landed

    @Test func justAfterContinueOnIPhoneTheIPhoneLeadsWithTheSongThatMoved() {
        // Apple Music here hasn't caught up (another song, paused); the Mac's pause hasn't come through.
        let c = SessionComposition(mac: mac(playing: true), phone: phone(ferry, playing: false),
                                   assumption: toPhone(), now: at(1))
        #expect(c.macSession?.playback == .paused)
        #expect(c.phoneSession?.track == lowSun && c.phoneSession?.isPlaying == true)
        #expect(c.state(previous: .mac).primary == .iPhone)
    }

    @Test func theAssumptionEndsAtTheWindowWhateverHappens() {
        let c = SessionComposition(mac: mac(playing: true), phone: phone(ferry, playing: false),
                                   assumption: toPhone(), now: at(HandoverAssumption.window))
        #expect(c.assumed == nil)
        #expect(c.state(previous: nil).primary == .mac, "what's real: the Mac still plays")
    }

    @Test func aSteadyReadingOfAnotherSongOverrulesIt() {
        let steady = SessionComposition(mac: mac(playing: false, revision: 11), phone: phone(ferry, playing: true),
                                        phoneSteadyAt: at(2.5), assumption: toPhone(), now: at(3))
        #expect(steady.assumed == nil, "Apple Music here plays something else: say so")
        // The same reading from before it landed says nothing.
        let early = SessionComposition(mac: mac(playing: false, revision: 11), phone: phone(ferry, playing: true),
                                       phoneSteadyAt: at(-1), assumption: toPhone(), now: at(3))
        #expect(early.assumed == .iPhone)
    }

    @Test func pausingHereStraightAfterwardsOverrulesIt() {
        let c = SessionComposition(mac: mac(playing: false, revision: 11), phone: phone(lowSun, playing: false),
                                   phoneSteadyAt: at(2.2), assumption: toPhone(), now: at(2.5))
        #expect(c.assumed == nil)
        #expect(c.phoneSession?.playback == .paused)
    }

    @Test func theMacPlayingAgainOverrulesIt() {
        // A newer state from the Mac, playing: its pause failed, or someone pressed play there.
        let c = SessionComposition(mac: mac(playing: true, revision: 12), phone: phone(lowSun, playing: true),
                                   assumption: toPhone(), now: at(1))
        #expect(c.assumed == nil)
        #expect(c.macSession?.isPlaying == true)
        // The same revision as when it landed is the old state, not the Mac's word since.
        let same = SessionComposition(mac: mac(playing: true, revision: 10), phone: nil, assumption: toPhone(), now: at(1))
        #expect(same.assumed == .iPhone)
    }

    @Test func confirmingReadingsKeepIt() {
        let c = SessionComposition(mac: mac(playing: false, revision: 11), phone: phone(lowSun, playing: true),
                                   phoneSteadyAt: at(2), assumption: toPhone(), now: at(3))
        #expect(c.assumed == .iPhone)
    }

    // MARK: Continue on Mac just landed

    @Test func justAfterContinueOnMacTheMacLeads() {
        let c = SessionComposition(mac: mac(playing: true, revision: 11, track: ferry), phone: phone(ferry, playing: true),
                                   assumption: toMac(ferry), now: at(1))
        #expect(c.phoneSession?.playback == .paused, "Apple Music here hasn't reported its pause yet")
        #expect(c.state(previous: .iPhone).primary == .mac)
    }

    @Test func playingHereAgainOrTheMacPausingOverrulesIt() {
        let playingHere = SessionComposition(mac: mac(playing: true, revision: 11, track: ferry), phone: phone(ferry, playing: true),
                                             phoneSteadyAt: at(2.5), assumption: toMac(ferry), now: at(3))
        #expect(playingHere.assumed == nil)
        let macPaused = SessionComposition(mac: mac(playing: false, revision: 12, track: ferry), phone: phone(ferry, playing: false),
                                           assumption: toMac(ferry), now: at(1))
        #expect(macPaused.assumed == nil)
    }

    // MARK: Launch

    @Test func aPausedSongHereWaitsForTheMacsStateAtLaunch() {
        let paused = SessionComposition(mac: nil, phone: phone(ferry, playing: false), waitingForMac: true, now: t0)
        #expect(paused.phoneSession == nil)
        #expect(SessionComposition.decided(paused.state(previous: nil)) == nil, "no decision from one side")
        // Playing here shows at once.
        let playing = SessionComposition(mac: nil, phone: phone(ferry, playing: true), waitingForMac: true, now: t0)
        #expect(playing.phoneSession?.isPlaying == true)
        #expect(SessionComposition.decided(playing.state(previous: nil)) == nil)
        // Once the Mac's state is in, both show and a decision is kept.
        let both = SessionComposition(mac: mac(playing: false), phone: phone(ferry, playing: false), now: t0)
        #expect(SessionComposition.decided(both.state(previous: .iPhone)) == .iPhone)
    }

    // MARK: Stale and unavailable

    @Test func aMacThatIsntLiveNeverPlays() {
        for freshness in [DeviceFreshness.stale, .unconfirmed, .unavailable(.asleep)] {
            let c = SessionComposition(mac: mac(playing: true, freshness: freshness), phone: phone(ferry, playing: false), now: t0)
            #expect(c.macSession?.isPlaying == false, "\(freshness): its last state, not playing")
            #expect(c.macSession?.label.hasPrefix("Playing") == false)
        }
    }
}
