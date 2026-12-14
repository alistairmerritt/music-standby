import Foundation
import Testing
@testable import StandByKit

/// Home's Continue Listening buttons (14 December 2026, adaptive listening
/// review §4, §6, §8–9): which, in what order, which is prominent, and the words.
@Suite struct ContinueOptionsTests {
    private let lowSun = ListeningTrack(title: "Low Sun", artist: "Drift Hotel", album: "Breakwater", catalogID: "1800000001")
    private let rooftop = ListeningTrack(title: "Rooftop Season", artist: "Remy Saint", album: "Daylight Savings", catalogID: "1799999990")

    private func mac(_ playback: DevicePlayback, _ track: ListeningTrack? = nil, freshness: DeviceFreshness = .live) -> DeviceSession {
        DeviceSession(device: .mac, track: track ?? lowSun, playback: playback, freshness: freshness)
    }

    private func phone(_ playback: DevicePlayback, _ track: ListeningTrack? = nil) -> DeviceSession {
        DeviceSession(device: .iPhone, track: track ?? rooftop, playback: playback)
    }

    private func options(mac: DeviceSession?, phone: DeviceSession?, primary: ListeningDevice, macIsLive: Bool = true,
                         macAwayReason: String? = nil, blocked: Bool = false, needsAppleMusic: Bool = false,
                         queueHasIt: Bool = true, noCatalogID: Bool = false) -> ContinueOptions {
        .make(.init(listening: ListeningState(mac: mac, iPhone: phone, primary: primary), macIsLive: macIsLive,
                    macAwayReason: macAwayReason, blocked: blocked, needsAppleMusic: needsAppleMusic,
                    macSongHasNoCatalogID: noCatalogID, macQueueHasPhoneSong: queueHasIt))
    }

    // MARK: The iPhone leads

    @Test func iPhonePlayingContinueOnMacThenOpenAppleMusic() {
        let o = options(mac: mac(.paused), phone: phone(.playing), primary: .iPhone)
        #expect(o.actions == [.phoneToMac, .openMusic])
        #expect(o.prominent == .phoneToMac && !o.isPair)
        #expect(o.captions[.openMusic] == nil, "no “Pause, skip and more are in Apple Music.”")
        #expect(o.captions[.phoneToMac] == "Plays this song on your Mac from the same point. Your iPhone will pause.")
    }

    @Test func withTheMacAwayOpenAppleMusicIsTheOneToTap() {
        let o = options(mac: mac(.paused, freshness: .unavailable(.asleep)), phone: phone(.playing), primary: .iPhone,
                        macIsLive: false, macAwayReason: "Your Mac is asleep.")
        #expect(o.actions == [.phoneToMac, .openMusic], "the same places, so nothing jumps when the Mac comes back")
        #expect(!o.isEnabled(.phoneToMac))
        #expect(o.prominent == .openMusic)
        #expect(o.captions[.phoneToMac] == "Your Mac is asleep.")
        // Paused here: Continue on iPhone is the one.
        let paused = options(mac: nil, phone: phone(.paused), primary: .iPhone, macIsLive: false, macAwayReason: "Not connected to your Mac.")
        #expect(paused.actions == [.phoneToMac, .resumePhone] && paused.prominent == .resumePhone && !paused.isPair)
    }

    @Test func aSongOfTheIPhonesOwnOnlyOpensAppleMusic() {
        let own = ListeningTrack(title: "Voice Memo Mix", artist: "Me")
        let o = options(mac: mac(.paused), phone: phone(.playing, own), primary: .iPhone)
        #expect(o.actions == [.openMusic] && o.prominent == .openMusic)
    }

    @Test func aStationFallbackIsSaid() {
        let o = options(mac: mac(.paused), phone: phone(.playing), primary: .iPhone, queueHasIt: false)
        #expect(o.captions[.phoneToMac] == "Plays this song on your Mac. If your Mac can’t play this playlist or album, it plays the song’s station. Your iPhone will pause.")
    }

    // MARK: The Mac leads

    @Test func macPlayingOnlyContinueOnIPhone() {
        let o = options(mac: mac(.playing), phone: phone(.paused), primary: .mac)
        #expect(o.actions == [.macToPhone] && o.prominent == .macToPhone)
        #expect(o.captions[.macToPhone] == "Plays this song here from the same point. Your Mac will pause.")
    }

    @Test func nothingToMoveWhenTheIPhoneAlreadyPlaysTheMacsSong() {
        // The Mac leads (started later), and this iPhone plays the same song.
        let o = options(mac: mac(.playing), phone: phone(.playing, lowSun), primary: .mac)
        #expect(o.actions.isEmpty)
    }

    @Test func aMacThatIsntLiveOffersNothing() {
        let o = options(mac: mac(.paused, freshness: .unavailable(.lost)), phone: nil, primary: .mac, macIsLive: false)
        #expect(o.actions.isEmpty, "historical: no button may send a command")
    }

    /// Review §11: asleep, the Mac can't be playing, so its last song can
    /// continue here without it. Closed or lost, it may be, and couldn't be paused.
    @Test func anAsleepMacsLastSongCanContinueHere() {
        let asleep = ContinueOptions.make(.init(listening: ListeningState(mac: mac(.paused, freshness: .unavailable(.asleep)), iPhone: nil,
                                                                          primary: .mac),
                                                macIsLive: false, macAway: .asleep))
        #expect(asleep.actions == [.macToPhone] && asleep.prominent == .macToPhone)
        #expect(asleep.captions[.macToPhone] == "Your Mac is asleep. This song plays here from where it stopped.")
        for away in [MacAway.quit, .lost] {
            let o = ContinueOptions.make(.init(listening: ListeningState(mac: mac(.paused, freshness: .unavailable(away)), iPhone: nil,
                                                                         primary: .mac),
                                               macIsLive: false, macAway: away))
            #expect(o.actions.isEmpty)
        }
    }

    @Test func blockedOrWithoutAppleMusicTheMacsSongStaysThere() {
        #expect(options(mac: mac(.paused), phone: nil, primary: .mac, blocked: true).actions == [.resumeMac])
        #expect(options(mac: mac(.paused), phone: nil, primary: .mac, needsAppleMusic: true).actions == [.resumeMac])
        #expect(options(mac: mac(.playing), phone: phone(.paused), primary: .iPhone, blocked: true).actions == [.resumePhone])
    }

    // MARK: Both paused

    @Test func bothPausedIsOneChoiceWithTheCrossDeviceOneFirst() {
        let iPhoneLast = options(mac: mac(.paused), phone: phone(.paused), primary: .iPhone)
        #expect(iPhoneLast.actions == [.phoneToMac, .resumePhone] && iPhoneLast.isPair)
        #expect(iPhoneLast.prominent == .phoneToMac)
        #expect(iPhoneLast.actions.map(\.shortTitle) == ["Mac", "iPhone"])
        #expect(iPhoneLast.pairCaption == "Picks up from where it paused.")
        let macLast = options(mac: mac(.paused), phone: phone(.paused), primary: .mac)
        #expect(macLast.actions == [.macToPhone, .resumeMac] && macLast.isPair && macLast.prominent == .macToPhone)
        #expect(macLast.actions.map(\.shortTitle) == ["iPhone", "Mac"])
    }

    @Test func thePairSaysHowTheCrossDeviceOneWorks() {
        let lookedUp = options(mac: mac(.paused), phone: nil, primary: .mac, noCatalogID: true)
        #expect(lookedUp.pairCaption == "Picks up from where it paused. This iPhone finds the song in Apple Music first.")
        let station = options(mac: mac(.paused), phone: phone(.paused), primary: .iPhone, queueHasIt: false)
        #expect(station.pairCaption?.hasSuffix("it plays the song’s station.") == true)
    }

    // MARK: Asking first

    @Test func onlyReplacingADifferentPlayingSongAsks() {
        // Both playing different songs, the Mac leads: Continue on iPhone would stop Rooftop Season.
        let both = options(mac: mac(.playing), phone: phone(.playing), primary: .mac)
        #expect(both.confirmations[.macToPhone] == .init(title: "Replace “Rooftop Season” on this iPhone with “Low Sun”?",
                                                         button: "Continue on iPhone"))
        let other = options(mac: mac(.playing), phone: phone(.playing), primary: .iPhone)
        #expect(other.confirmations[.phoneToMac]?.title == "Replace “Low Sun” on your Mac with “Rooftop Season”?")
        // Ordinary hand-overs go at once.
        #expect(options(mac: mac(.playing), phone: phone(.paused), primary: .mac).confirmations.isEmpty)
        #expect(options(mac: mac(.paused), phone: phone(.playing), primary: .iPhone).confirmations.isEmpty)
        #expect(options(mac: mac(.paused), phone: phone(.paused), primary: .iPhone).confirmations.isEmpty)
    }
}
