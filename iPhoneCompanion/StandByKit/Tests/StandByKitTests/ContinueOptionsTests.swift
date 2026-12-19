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
                         queueHasIt: Bool = true, noCatalogID: Bool = false, firstTime: Bool = false, for device: ListeningDevice? = nil) -> ContinueOptions {
        .make(.init(listening: ListeningState(mac: mac, iPhone: phone, primary: primary), macIsLive: macIsLive,
                    macAwayReason: macAwayReason, blocked: blocked, needsAppleMusic: needsAppleMusic,
                    macSongHasNoCatalogID: noCatalogID, macQueueHasPhoneSong: queueHasIt, isFirstTime: firstTime), for: device)
    }

    // MARK: Play resumes, Continue transfers

    /// One Continue for the song shown, always to the other device, playing
    /// or paused, whichever moved last (14 December 2026, from review).
    @Test func continueAlwaysGoesToTheOtherDevice() {
        for macPlayback in [DevicePlayback.playing, .paused] {
            let o = options(mac: mac(macPlayback), phone: phone(.paused), primary: .mac)
            #expect(o.actions == [.openMusic, .macToPhone] && o.prominent == .macToPhone)
            #expect(o.actions.map(\.title) == ["Open in Apple Music", "Continue on iPhone"])
        }
        let playing = options(mac: mac(.paused), phone: phone(.playing), primary: .iPhone)
        #expect(playing.actions == [.openMusic, .phoneToMac], "Open in Apple Music is a link, not a destination")
        let paused = options(mac: mac(.paused), phone: phone(.paused), primary: .iPhone)
        #expect(paused.actions == [.openMusic, .phoneToMac] && paused.prominent == .phoneToMac,
                "Apple Music paused too, as playing (14 December 2026, from review)")
        #expect(paused.actions.map(\.title) == ["Open in Apple Music", "Continue on Mac"])
    }

    /// Open in Apple Music with either song, and Continue the prominent one
    /// while it can be used (19 December 2026).
    @Test func openInAppleMusicIsWithContinueWhichStaysProminent() {
        for phonePlayback in [DevicePlayback.playing, .paused] {
            for primary in [ListeningDevice.iPhone, .mac] {
                let o = options(mac: mac(.paused), phone: phone(phonePlayback), primary: primary, for: .iPhone)
                #expect(o.actions.first == .openMusic && o.prominent == .phoneToMac)
            }
        }
        for macPlayback in [DevicePlayback.playing, .paused] {
            for primary in [ListeningDevice.iPhone, .mac] {
                let o = options(mac: mac(macPlayback), phone: phone(.paused), primary: primary, for: .mac)
                #expect(o.actions == [.openMusic, .macToPhone] && o.prominent == .macToPhone)
                #expect(o.captions[.openMusic] == nil)
            }
        }
    }

    /// Under the song of a Mac that answers, Open in Apple Music is always
    /// there, and a link: with nothing to continue, the Mac's controls are
    /// what there is to use (19 December 2026).
    @Test func underALiveMacsSongOpenInAppleMusicStaysALink() {
        let samesong = options(mac: mac(.playing), phone: phone(.playing, lowSun), primary: .mac)
        let blocked = options(mac: mac(.paused), phone: nil, primary: .mac, blocked: true)
        for o in [samesong, blocked] {
            #expect(o.actions == [.openMusic] && o.prominent == nil && o.isEnabled(.openMusic))
        }
    }

    /// Under the last song of a Mac that's closed or out of reach, it's the
    /// one thing that can be done, so it's the prominent one (19 December
    /// 2026, from review). Asleep, Continue still works, and is.
    @Test func underALostMacsLastSongOpenInAppleMusicIsProminent() {
        for away in [MacAway.quit, .lost] {
            let o = ContinueOptions.make(.init(listening: ListeningState(mac: mac(.paused, freshness: .unavailable(away)), iPhone: nil,
                                                                         primary: .mac),
                                               macIsLive: false, macAway: away))
            #expect(o.actions == [.openMusic] && o.prominent == .openMusic)
        }
    }

    /// The prominent button always works, whatever the two devices are doing.
    @Test func theProminentOneCanAlwaysBeUsed() {
        for away in [nil, MacAway.asleep, .quit, .lost] {
            for macSession in [nil, mac(.playing), mac(.paused), mac(.paused, rooftop)] {
                for phoneSession in [nil, phone(.playing), phone(.paused), phone(.playing, lowSun)] {
                    for (blocked, needsAppleMusic) in [(false, false), (true, false), (false, true)] {
                        for device in [ListeningDevice.mac, .iPhone] {
                            let o = ContinueOptions.make(.init(listening: ListeningState(mac: macSession, iPhone: phoneSession, primary: device),
                                                               macIsLive: away == nil, macAway: away, blocked: blocked,
                                                               needsAppleMusic: needsAppleMusic), for: device)
                            if let prominent = o.prominent { #expect(o.isEnabled(prominent) && o.actions.contains(prominent)) }
                            // With the Mac away there's always one.
                            if away != nil, !o.actions.isEmpty { #expect(o.prominent != nil) }
                        }
                    }
                }
            }
        }
    }

    // MARK: The words shown

    /// Continue says what it does; the words are for what it can't (19
    /// December 2026, from review).
    @Test func anOrdinaryHandOverNeedsNoWords() {
        #expect(options(mac: mac(.playing), phone: phone(.paused), primary: .mac).explanations.isEmpty)
        #expect(options(mac: mac(.playing), phone: nil, primary: .mac, noCatalogID: true).explanations.isEmpty)
        #expect(options(mac: mac(.paused), phone: phone(.playing), primary: .iPhone).explanations.isEmpty)
        // The same song on the Mac already: it isn't replaced.
        #expect(options(mac: mac(.playing, rooftop), phone: phone(.paused), primary: .iPhone).explanations.isEmpty)
    }

    @Test func theFirstHandOverIsExplainedInFull() {
        let here = options(mac: mac(.playing), phone: phone(.paused), primary: .mac, firstTime: true)
        #expect(here.explanations[.macToPhone] == "Plays this song here from the same point.\nYour Mac will pause.")
        let there = options(mac: mac(.paused), phone: phone(.playing), primary: .iPhone, queueHasIt: false, firstTime: true)
        #expect(there.explanations[.phoneToMac] == there.captions[.phoneToMac])
        #expect(there.explanations[.openMusic] == nil)
    }

    @Test func whatTheButtonCantSayIsSaid() {
        let replacing = options(mac: mac(.playing), phone: phone(.playing), primary: .mac)
        #expect(replacing.explanations[.macToPhone] == "Replaces what’s playing on this iPhone.\nYour Mac will pause.")
        let replacingThere = options(mac: mac(.playing), phone: phone(.playing), primary: .iPhone)
        #expect(replacingThere.explanations[.phoneToMac] == "Replaces what’s playing on your Mac.\nYour iPhone will pause.")
        let station = options(mac: mac(.paused), phone: phone(.playing), primary: .iPhone, queueHasIt: false)
        #expect(station.explanations[.phoneToMac] == "If your Mac can’t play this playlist or album,\nit plays the song’s station.")
        let away = options(mac: mac(.paused, freshness: .unavailable(.lost)), phone: phone(.playing), primary: .iPhone,
                           macIsLive: false, macAwayReason: "Your Mac isn’t available right now.")
        #expect(away.explanations[.phoneToMac] == "Your Mac isn’t available right now.")
        // The card with the song has said the Mac is asleep; VoiceOver's hint says it again.
        for (session, words) in [(nil, "This song plays here from where it stopped."),
                                 (phone(.playing), "This song plays here from where it stopped.\nIt replaces what’s playing on this iPhone.")] {
            let asleep = ContinueOptions.make(.init(listening: ListeningState(mac: mac(.paused, freshness: .unavailable(.asleep)), iPhone: session,
                                                                              primary: .mac),
                                                    macIsLive: false, macAway: .asleep))
            #expect(asleep.explanations[.macToPhone] == words)
            #expect(asleep.captions[.macToPhone]?.hasPrefix("Your Mac is asleep. ") == true)
        }
    }

    @Test func bothPausedOnDifferentSongsSaysWhatMoves() {
        let iPhoneLast = options(mac: mac(.paused), phone: phone(.paused), primary: .iPhone)
        #expect(iPhoneLast.captions[.phoneToMac] == "Plays this song on your Mac from the same point.")
        let station = options(mac: mac(.paused), phone: phone(.paused), primary: .iPhone, queueHasIt: false)
        #expect(station.captions[.phoneToMac] == "Plays this song on your Mac. If your Mac can’t play this playlist or album, it plays the song’s station.")
        let macLast = options(mac: mac(.paused), phone: phone(.paused), primary: .mac)
        #expect(macLast.captions[.macToPhone] == "Plays this song here from the same point.")
        let lookedUp = options(mac: mac(.paused), phone: nil, primary: .mac, noCatalogID: true)
        #expect(lookedUp.captions[.macToPhone] == "Finds this song in Apple Music and plays it here from the same point.")
    }

    // MARK: The other device's song, in its own sheet

    @Test func theMacsSheetContinuesTheMacsSongHere() {
        // This iPhone leads, paused on its own song; the Mac's is opened.
        let o = options(mac: mac(.paused), phone: phone(.paused), primary: .iPhone, for: .mac)
        #expect(o.actions == [.openMusic, .macToPhone] && o.prominent == .macToPhone)
        #expect(o.captions[.macToPhone] == "Plays this song here from the same point.")
        // This iPhone plays a different song: it asks first, about the Mac's song.
        let replacing = options(mac: mac(.paused), phone: phone(.playing), primary: .iPhone, for: .mac)
        #expect(replacing.confirmations[.macToPhone]?.title == "Replace “Rooftop Season” on this iPhone with “Low Sun”?")
        // The Mac's last-known song, out of reach: nothing may send a
        // command, so only Apple Music opens, and it's the one to tap.
        let lost = options(mac: mac(.paused, freshness: .unavailable(.lost)), phone: phone(.paused), primary: .iPhone,
                           macIsLive: false, for: .mac)
        #expect(lost.actions == [.openMusic] && lost.prominent == .openMusic)
    }

    /// Both paused on different songs, either one in front: the song shown
    /// decides what moves, in its card as in front, never the one that leads
    /// (14 December 2026, from review: "Song B replaces Song A on the iPhone").
    @Test func bothPausedEachSessionContinuesItsOwnSong() {
        for primary in [ListeningDevice.mac, .iPhone] {
            let macCard = options(mac: mac(.paused), phone: phone(.paused), primary: primary, for: .mac)
            #expect(macCard.actions == [.openMusic, .macToPhone] && macCard.prominent == .macToPhone)
            #expect(macCard.confirmations.isEmpty, "a paused song here is replaced without asking")
            let phoneCard = options(mac: mac(.paused), phone: phone(.paused), primary: primary, for: .iPhone)
            #expect(phoneCard.actions == [.openMusic, .phoneToMac] && phoneCard.prominent == .phoneToMac)
            #expect(phoneCard.captions[.phoneToMac] == "Plays this song on your Mac from the same point.")
        }
    }

    @Test func theIPhonesPausedCardWhileTheMacPlays() {
        let o = options(mac: mac(.playing), phone: phone(.paused), primary: .mac, for: .iPhone)
        #expect(o.actions == [.openMusic, .phoneToMac])
        #expect(o.captions[.phoneToMac] == "Replaces what’s playing on your Mac.")
        #expect(o.confirmations[.phoneToMac]?.title == "Replace “Low Sun” on your Mac with “Rooftop Season”?")
        // Out of reach: greyed, with why.
        let away = options(mac: mac(.paused, freshness: .unavailable(.asleep)), phone: phone(.paused), primary: .mac,
                           macIsLive: false, macAwayReason: "Your Mac is asleep.", for: .iPhone)
        #expect(away.actions == [.openMusic, .phoneToMac] && !away.isEnabled(.phoneToMac) && away.prominent == .openMusic)
    }

    @Test func theIPhonesSongContinuesOnTheMacWhereverItsShown() {
        // The Mac leads; this iPhone's song, opened on its own.
        let o = options(mac: mac(.playing), phone: phone(.playing), primary: .mac, for: .iPhone)
        #expect(o.actions == [.openMusic, .phoneToMac] && o.prominent == .phoneToMac)
        #expect(o.confirmations[.phoneToMac]?.title == "Replace “Low Sun” on your Mac with “Rooftop Season”?")
        #expect(options(mac: nil, phone: nil, primary: .mac, for: .iPhone).actions.isEmpty)
    }

    // MARK: The iPhone leads

    @Test func iPhonePlayingOpenInAppleMusicThenContinueOnMac() {
        let o = options(mac: mac(.paused), phone: phone(.playing), primary: .iPhone)
        #expect(o.actions == [.openMusic, .phoneToMac])
        #expect(o.prominent == .phoneToMac)
        #expect(o.captions[.openMusic] == nil, "no “Pause, skip and more are in Apple Music.”")
        #expect(o.captions[.phoneToMac] == "Plays this song on your Mac from the same point.\nYour iPhone will pause.", "the pause on its own line, as the Mac's")
    }

    @Test func withTheMacAwayOpenInAppleMusicIsTheOneToTap() {
        let o = options(mac: mac(.paused, freshness: .unavailable(.asleep)), phone: phone(.playing), primary: .iPhone,
                        macIsLive: false, macAwayReason: "Your Mac is asleep.")
        #expect(o.actions == [.openMusic, .phoneToMac], "the same places, so nothing jumps when the Mac comes back")
        #expect(!o.isEnabled(.phoneToMac))
        #expect(o.prominent == .openMusic)
        #expect(o.captions[.phoneToMac] == "Your Mac is asleep.")
        // Paused here, the same: Continue on Mac greyed with its reason; Play resumes here.
        let paused = options(mac: nil, phone: phone(.paused), primary: .iPhone, macIsLive: false, macAwayReason: "Not connected to your Mac.")
        #expect(paused.actions == [.openMusic, .phoneToMac] && paused.prominent == .openMusic)
        #expect(paused.captions[.phoneToMac] == "Not connected to your Mac.")
    }

    @Test func aSongOfTheIPhonesOwnOnlyOpensAppleMusic() {
        let own = ListeningTrack(title: "Voice Memo Mix", artist: "Me")
        let o = options(mac: mac(.paused), phone: phone(.playing, own), primary: .iPhone)
        #expect(o.actions == [.openMusic] && o.prominent == .openMusic)
    }

    @Test func aStationFallbackIsSaid() {
        let o = options(mac: mac(.paused), phone: phone(.playing), primary: .iPhone, queueHasIt: false)
        #expect(o.captions[.phoneToMac] == "Plays this song on your Mac. If your Mac can’t play this playlist or album, it plays the song’s station.\nYour iPhone will pause.")
    }

    // MARK: The Mac leads

    @Test func macPlayingOpenInAppleMusicThenContinueOnIPhone() {
        let o = options(mac: mac(.playing), phone: phone(.paused), primary: .mac)
        #expect(o.actions == [.openMusic, .macToPhone] && o.prominent == .macToPhone)
        #expect(o.captions[.macToPhone] == "Plays this song here from the same point.\nYour Mac will pause.", "the Mac's pause on its own line")
    }

    @Test func nothingToMoveWhenTheIPhoneAlreadyPlaysTheMacsSong() {
        // The Mac leads (started later), and this iPhone plays the same song.
        let o = options(mac: mac(.playing), phone: phone(.playing, lowSun), primary: .mac)
        #expect(o.actions == [.openMusic] && o.prominent == nil, "Apple Music still opens")
    }

    @Test func aMacThatIsntLiveOffersOnlyAppleMusic() {
        let o = options(mac: mac(.paused, freshness: .unavailable(.lost)), phone: nil, primary: .mac, macIsLive: false)
        #expect(o.actions == [.openMusic], "historical: no button may send a command; opening a page sends none")
    }

    /// Review §11: asleep, the Mac can't be playing, so its last song can
    /// continue here without it. Closed or lost, it may be, and couldn't be paused.
    @Test func anAsleepMacsLastSongCanContinueHere() {
        let asleep = ContinueOptions.make(.init(listening: ListeningState(mac: mac(.paused, freshness: .unavailable(.asleep)), iPhone: nil,
                                                                          primary: .mac),
                                                macIsLive: false, macAway: .asleep))
        #expect(asleep.actions == [.openMusic, .macToPhone] && asleep.prominent == .macToPhone)
        #expect(asleep.captions[.macToPhone] == "Your Mac is asleep. This song plays here from where it stopped.")
        for away in [MacAway.quit, .lost] {
            let o = ContinueOptions.make(.init(listening: ListeningState(mac: mac(.paused, freshness: .unavailable(away)), iPhone: nil,
                                                                         primary: .mac),
                                               macIsLive: false, macAway: away))
            #expect(o.actions == [.openMusic])
        }
    }

    /// Blocked, or without Apple Music here, no Continue: Play still resumes the song where it is.
    @Test func blockedOrWithoutAppleMusicNoContinue() {
        #expect(options(mac: mac(.paused), phone: nil, primary: .mac, blocked: true).actions == [.openMusic])
        #expect(options(mac: mac(.paused), phone: nil, primary: .mac, needsAppleMusic: true).actions == [.openMusic])
        #expect(options(mac: mac(.playing), phone: phone(.paused), primary: .iPhone, blocked: true).actions == [.openMusic],
                "Apple Music still opens")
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
