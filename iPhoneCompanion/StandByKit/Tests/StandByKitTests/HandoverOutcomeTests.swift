import Foundation
import Testing
import StandByProtocol
@testable import StandByKit

/// The final refinements before device testing (14 December 2026): only
/// the music that moved is paused, the destination must play what was
/// asked, and a widget never replaces a different song unasked.
@MainActor
@Suite struct HandoverOutcomeTests {
    let memory = HandoverMemory.defaults(UserDefaults(suiteName: "outcome-\(UUID().uuidString)")!)

    // Invented songs.
    static let song = "1000000418"         // "Song", by Artist: the Mac's
    static let ticketHall = "1000000994"   // the iPhone's
    static let allotment = "1000000746"    // someone's own choice, meanwhile

    /// A Mac that does what it's told: a command can change its state, and
    /// so can something the person does while the hand-over runs.
    @MainActor final class Mac {
        var state: PlaybackMessage?
        var away: MacAway?
        private(set) var sent: [RemoteCommand] = []
        /// The Mac's state after a command of this kind.
        var after: [CommandKind: PlaybackMessage] = [:]
        /// Something the person does on either device, when a command lands.
        var onSend: ((RemoteCommand) -> Void)?
        /// A Mac from 25 December 2026 on.
        var canCallOff: Bool?
        var noAnswer = false
        var calledOff: [UUID] { sent.compactMap(\.callsOff) }
        let widgets = UserDefaults(suiteName: "outcome-widget-\(UUID().uuidString)")!
        /// Something the person does on the Mac before it's read again.
        var onRefresh: (() -> Void)?
        let clock = MutableClock()

        init(_ state: PlaybackMessage?) { self.state = state }

        func handover(memory: HandoverMemory) -> Handover {
            let clock = clock
            var handover = Handover(
                latest: { [unowned self] in state },
                refresh: { [unowned self] in onRefresh?() },
                send: { [unowned self] command in
                    sent.append(command)
                    if let next = after[command.kind], command.callsOff == nil { state = next }
                    onSend?(command)
                    if noAnswer { throw TransportError.macUnreachable }
                    var ack = CommandAck.accepted(command.id, revision: 1)
                    if command.kind == .playStation { (ack.canCallOff, ack.stationFollows) = (canCallOff, command.station == nil ? nil : canCallOff) }
                    return ack
                },
                record: { _ in },
                now: { clock.now },
                // Time passes as the hand-over waits, so its waits end.
                sleep: { clock.advance($0) },
                memory: memory)
            handover.gate = HandoverGate()
            handover.macAway = { [unowned self] in away }
            handover.widgetDefaults = widgets
            return handover
        }
    }

    static func macState(_ state: PlaybackState = .playing, id: String = "t1", catalogID: String? = song, title: String = "Song",
                         artist: String = "Artist", duration: TimeInterval = 200, elapsed: TimeInterval = 30, revision: UInt64 = 1,
                         upNext: [QueuedTrack]? = nil, playlist: PlaylistPlace? = nil) -> PlaybackMessage {
        var song = TrackMetadata(id: id, title: title, artist: artist, album: "Album", duration: duration, artworkID: nil)
        song.catalogID = catalogID
        var m = message(revision: revision, state: state, track: song)
        m.elapsedTime = elapsed
        m.upNext = upNext
        m.playlist = playlist
        return m
    }

    static let allotmentOnMac = macState(id: "t9", catalogID: allotment, title: "Allotment", artist: "The Small Holdings",
                                         duration: 277, elapsed: 2, revision: 2)

    static func here(_ catalogID: String = ticketHall, playing: Bool = true, at position: TimeInterval = 20,
                     title: String = "Ticket Hall", artist: String = "Polly Atlas", duration: TimeInterval = 312) -> PhoneNowPlaying {
        PhoneNowPlaying(catalogID: catalogID, position: position, isPlaying: playing, title: title, artist: artist, duration: duration)
    }

    static let allotmentHere = here(allotment, at: 3, title: "Allotment", artist: "The Small Holdings", duration: 277)

    // MARK: 1. Continue on iPhone pauses only the music that moved

    @Test func aMacThatMovedOnToAnotherSongMeanwhileIsNotPaused() async {
        let mac = Mac(Self.macState())
        // The person picks another song on the Mac while the iPhone starts.
        mac.onRefresh = { mac.state = Self.allotmentOnMac }
        let phone = FakePhoneMusic()
        let outcome = await mac.handover(memory: memory).continueOnPhone(with: phone)
        #expect(outcome == .continuedMacMovedOn)
        #expect(phone.asked.first?.ids.first == Self.song, "the song still plays here")
        #expect(mac.sent.isEmpty, "the Mac's new song plays on: no pause")
    }

    @Test func aPausedMacStartedOnAnotherSongMeanwhileIsNotPaused() async {
        // Before, the pause went to a paused Mac unread, and would have
        // stopped the song started on it meanwhile.
        let mac = Mac(Self.macState(.paused))
        mac.onRefresh = { mac.state = Self.allotmentOnMac }
        let outcome = await mac.handover(memory: memory).continueOnPhone(with: FakePhoneMusic())
        #expect(outcome == .continuedMacMovedOn)
        #expect(mac.sent.isEmpty)
    }

    @Test func theMacsOwnQueuePlayingOnIsStillPaused() async {
        // Two seconds from the end, Ticket Hall next.
        let mac = Mac(Self.macState(elapsed: 198, upNext: [QueuedTrack(catalogID: Self.ticketHall, title: "Ticket Hall",
                                                                        artist: "Polly Atlas", duration: 312)]))
        mac.onRefresh = {
            mac.clock.advance(4)
            mac.state = Self.macState(id: "t2", catalogID: Self.ticketHall, title: "Ticket Hall", artist: "Polly Atlas", duration: 312,
                                      elapsed: 2, revision: 2)
        }
        let outcome = await mac.handover(memory: memory).continueOnPhone(with: FakePhoneMusic())
        #expect(outcome == .continued)
        #expect(mac.sent.map(\.kind) == [.pause], "the same listening, played on")
    }

    @Test func theSameSongIsPausedAsBefore() async {
        let mac = Mac(Self.macState())
        mac.onRefresh = { mac.state = Self.macState(elapsed: 33, revision: 2) }
        #expect(await mac.handover(memory: memory).continueOnPhone(with: FakePhoneMusic()) == .continued)
        #expect(mac.sent.map(\.kind) == [.pause])
    }

    // MARK: 1. Continue on Mac pauses only the music that moved

    /// A Mac paused on its own song, which plays the iPhone's as its
    /// station when told, starting with the song itself.
    private func macTakingTheStation(startsWith catalogID: String? = ticketHall, title: String = "Ticket Hall",
                                     playlist: PlaylistPlace? = nil) -> Mac {
        let mac = Mac(Self.macState(.paused))
        mac.after[.playStation] = Self.macState(id: "t5", catalogID: catalogID, title: title, artist: "Polly Atlas", duration: 312,
                                               elapsed: 20, revision: 2, playlist: playlist)
        return mac
    }

    @Test func appleMusicHereMovedOnToAnotherSongMeanwhilePlaysOn() async {
        let mac = macTakingTheStation()
        let phone = FakePhoneMusic()
        phone.current = Self.here()
        // The person picks Allotment here while the Mac starts.
        mac.onSend = { if $0.kind == .playStation { phone.current = Self.allotmentHere } }
        let outcome = await mac.handover(memory: memory).sendBackToMac(with: phone)
        #expect(outcome == .sentKeptHere, "on the Mac, and said so")
        #expect(phone.pauses == 0, "Allotment plays on")
    }

    @Test func aPausedIPhoneStartedOnAnotherSongMeanwhileIsNotPaused() async {
        let mac = macTakingTheStation()
        let phone = FakePhoneMusic()
        phone.current = Self.here(playing: false)
        mac.onSend = { if $0.kind == .playStation { phone.current = Self.allotmentHere } }
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone) == .sentKeptHere)
        #expect(phone.pauses == 0)
        // Nor does the Mac take Allotment's point: it starts where the song was.
        #expect(mac.sent.first?.positionIsPaused == true)
        #expect(mac.sent.first?.position == 20)
    }

    @Test func appleMusicHerePlayingOnIntoTheNextSongIsStillPaused() async {
        let mac = macTakingTheStation()
        let phone = FakePhoneMusic()
        // Two seconds from the end here.
        phone.current = Self.here(at: 310)
        mac.onSend = {
            if $0.kind == .playStation {
                mac.clock.advance(4)
                phone.current = Self.allotmentHere
            }
        }
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone) == .sentBack)
        #expect(phone.pauses == 1, "the same listening, played on: paused")
    }

    @Test func theSameSongHereIsPausedAsBefore() async {
        let mac = macTakingTheStation()
        let phone = FakePhoneMusic()
        phone.current = Self.here()
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone) == .sentBack)
        #expect(phone.pauses == 1)
    }

    @Test func theRoundTripLeavesAnotherSongHerePlayingToo() async {
        // Ticket Hall is next in the Mac's queue: the Mac skips to it.
        let mac = Mac(Self.macState(.paused, upNext: [QueuedTrack(catalogID: Self.ticketHall, title: "Ticket Hall",
                                                                   artist: "Polly Atlas", duration: 312)]))
        mac.after[.play] = Self.macState(id: "t2", catalogID: Self.ticketHall, title: "Ticket Hall", artist: "Polly Atlas",
                                         duration: 312, elapsed: 20, revision: 2)
        let phone = FakePhoneMusic()
        phone.current = Self.here()
        mac.onSend = { if $0.kind == .play { phone.current = Self.allotmentHere } }
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone) == .sentKeptHere)
        #expect(mac.sent.map(\.kind) == [.next, .seek, .play])
        #expect(phone.pauses == 0)
    }

    // MARK: 3. The destination plays what was asked

    /// An older Mac app plays the song's station, which can begin with
    /// another song: never a hand-over, and not left playing over this one.
    @Test func aStationStartingOnAnotherSongIsNotTheSong() async {
        let mac = macTakingTheStation(startsWith: "1000000555", title: "First Light")
        let phone = FakePhoneMusic()
        phone.current = Self.here()
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone) == .macRefused)
        #expect(phone.pauses == 0, "Ticket Hall plays on here")
        #expect(mac.sent.map(\.kind) == [.playStation, .pause])
    }

    @Test func theMacsOwnQueueMovingOnIsNotTakenForTheStation() async {
        // The Mac plays its own song, Allotment next, and moves on to it by
        // itself; the station never starts.
        let mac = Mac(Self.macState(elapsed: 199, upNext: [QueuedTrack(catalogID: Self.allotment, title: "Allotment",
                                                                        artist: "The Small Holdings", duration: 277)]))
        mac.after[.playStation] = Self.allotmentOnMac
        let phone = FakePhoneMusic()
        phone.current = Self.here()
        let outcome = await mac.handover(memory: memory).sendBackToMac(with: phone)
        #expect(outcome == .macPlaysOther, "not reported as a hand-over")
        #expect(phone.pauses == 0, "Ticket Hall plays on here")
    }

    @Test func anotherLibraryPlaylistIsNotTakenForTheStation() async {
        let mac = macTakingTheStation(startsWith: Self.allotment, title: "Allotment",
                                      playlist: PlaylistPlace(name: "Road Trip", count: 12, index: 0))
        let phone = FakePhoneMusic()
        phone.current = Self.here()
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone) == .macPlaysOther)
        #expect(phone.pauses == 0)
    }

    @Test func aMacThatStartsNothingDidNotStart() async {
        let mac = Mac(Self.macState(.paused))
        let phone = FakePhoneMusic()
        phone.current = Self.here()
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone) == .macDidNotStart)
        #expect(phone.pauses == 0)
    }

    @Test func startsElsewhereOnlyWhereItWasAskedTo() {
        let before = Self.macState(upNext: [QueuedTrack(catalogID: Self.allotment, title: "Allotment", artist: "The Small Holdings",
                                                        duration: 277)])
        // The Mac's own next song, while it played: no.
        #expect(!Handover.startsElsewhere(Self.allotmentOnMac, before: before, playlist: nil, album: nil))
        // The same song after a paused Mac: a station that starts on it.
        var paused = before
        paused.state = .paused
        #expect(Handover.startsElsewhere(Self.allotmentOnMac, before: paused, playlist: nil, album: nil))
        // A library playlist: only the one it had. Not another one.
        var listed = Self.allotmentOnMac
        listed.playlist = PlaylistPlace(name: "Road Trip", count: 12, index: 3)
        #expect(!Handover.startsElsewhere(listed, before: paused, playlist: nil, album: nil))
        var had = paused
        had.playlist = listed.playlist
        #expect(Handover.startsElsewhere(listed, before: had, playlist: nil, album: nil))
        // Nor the one asked for, from another of its songs: Music was told to
        // start at the phone's song (16 December 2026).
        #expect(!Handover.startsElsewhere(listed, before: paused, playlist: PlaylistPlace(name: "Road Trip", count: 12, index: 3), album: nil))
        var album = Self.allotmentOnMac
        album.album = AlbumPlace(title: "Made-Up Album", count: 10, index: 4)
        #expect(!Handover.startsElsewhere(album, before: paused, playlist: nil, album: AlbumPlace(title: "Made-Up Album", count: 10, index: 2)))
    }

    @Test func aResumeThatDoesNotTakeIsNotReportedAsContinued() async throws {
        // The first drive, then the Mac left paused where it stopped for the phone.
        let phone = FakePhoneMusic()
        let first = MacRemote(client: FakeRelay(sessionState(Self.macState())), gate: HandoverGate(),
                              now: { Date(timeIntervalSince1970: 1_000_000) }, sleep: { _ in }, memory: memory)
        try await first.read()
        #expect(await first.handover().continueOnPhone(with: phone) == .continued)
        phone.current = PhoneNowPlaying(catalogID: Self.ticketHall, position: 95, isPlaying: false)
        phone.resumeStarts = false
        let again = MacRemote(client: FakeRelay(sessionState(Self.macState(.paused, revision: 2))), gate: HandoverGate(),
                              now: { Date(timeIntervalSince1970: 1_000_000) }, sleep: { _ in }, memory: memory)
        try await again.read()
        #expect(await again.handover().continueOnPhone(with: phone) == .didNotStart, "not “resumed”")
        #expect(phone.resumes == 1)
    }

    private func sessionState(_ playback: PlaybackMessage) -> SessionState {
        SessionState(sessionID: "s1", mac: PairedMac(id: "a", name: "Studio Mac"), macConnected: true, playback: playback, attributes: nil)
    }

    // MARK: 2. A widget never replaces a different song unasked

    @Test func aWidgetDoesNotReplaceAnotherSongPlayingHere() async {
        let mac = Mac(Self.macState())
        let phone = FakePhoneMusic()
        phone.current = Self.allotmentHere
        let outcome = await mac.handover(memory: memory).continueOnPhone(with: phone, from: .widget, mayReplace: false)
        #expect(outcome == .wouldReplace)
        #expect(phone.asked.isEmpty && phone.pauses == 0, "Allotment plays on")
        #expect(mac.sent.isEmpty, "the Mac plays on")
    }

    @Test func aWidgetStillContinuesAtOnceOverAPausedIPhone() async {
        let mac = Mac(Self.macState())
        let phone = FakePhoneMusic()
        phone.current = Self.here(Self.allotment, playing: false, title: "Allotment", artist: "The Small Holdings")
        #expect(await mac.handover(memory: memory).continueOnPhone(with: phone, from: .widget, mayReplace: false) == .continued)
        #expect(mac.sent.map(\.kind) == [.pause])
    }

    @Test func shortcutsStillReplaceAsTheirDescriptionSays() async {
        let mac = Mac(Self.macState())
        let phone = FakePhoneMusic()
        phone.current = Self.allotmentHere
        #expect(await mac.handover(memory: memory).continueOnPhone(with: phone, from: .shortcuts) == .continued)
    }

    @Test func aWidgetDoesNotReplaceAnotherSongPlayingOnTheMac() async {
        let mac = Mac(Self.macState())
        let phone = FakePhoneMusic()
        phone.current = Self.here()
        let outcome = await mac.handover(memory: memory).sendBackToMac(with: phone, from: .widget, mayReplace: false)
        #expect(outcome == .wouldReplace)
        #expect(mac.sent.isEmpty && phone.pauses == 0, "nothing moved either way")
    }

    @Test func aWidgetStillContinuesAtOnceToAPausedMac() async {
        let mac = macTakingTheStation()
        let phone = FakePhoneMusic()
        phone.current = Self.here()
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone, from: .widget, mayReplace: false) == .sentBack)
    }

    @Test func aWidgetStillContinuesTheSameSongPlayingOnBoth() async {
        // The iPhone already plays the Mac's song: nothing different is replaced.
        let mac = Mac(Self.macState())
        let phone = FakePhoneMusic()
        phone.current = Self.here(Self.song, title: "Song", artist: "Artist", duration: 200)
        #expect(await mac.handover(memory: memory).continueOnPhone(with: phone, from: .widget, mayReplace: false) == .continued)
    }

    // MARK: 2. Home asks for the widget

    private let lowSun = ListeningTrack(title: "Low Sun", artist: "Drift Hotel", album: "Breakwater", catalogID: "1800000001")
    private let rooftop = ListeningTrack(title: "Rooftop Season", artist: "Remy Saint", album: "Daylight Savings", catalogID: "1799999990")

    private func listening(mac: DevicePlayback, phone: DevicePlayback, primary: ListeningDevice) -> ListeningState {
        ListeningState(mac: DeviceSession(device: .mac, track: lowSun, playback: mac),
                       iPhone: DeviceSession(device: .iPhone, track: rooftop, playback: phone), primary: primary)
    }

    @Test func aWidgetOpensHomeOnlyBeforeReplacingAnotherSong() {
        #expect(ContinueOptions.replacesPlaying(at: .iPhone, in: listening(mac: .playing, phone: .playing, primary: .mac)))
        #expect(!ContinueOptions.replacesPlaying(at: .iPhone, in: listening(mac: .playing, phone: .paused, primary: .mac)))
        #expect(ContinueOptions.replacesPlaying(at: .mac, in: listening(mac: .playing, phone: .playing, primary: .iPhone)))
        #expect(!ContinueOptions.replacesPlaying(at: .mac, in: listening(mac: .paused, phone: .playing, primary: .iPhone)))
    }

    private func homeOptions(_ state: ListeningState) -> ContinueOptions {
        .make(.init(listening: state, macIsLive: true, macAwayReason: nil, blocked: false, needsAppleMusic: false,
                    macSongHasNoCatalogID: false, macQueueHasPhoneSong: true))
    }

    @Test func homeAsksForTheWidgetOnceItShowsThatHandOver() {
        let review = HandoverReview()
        let start = Date(timeIntervalSince1970: 1_000_000)
        // The widget showed Low Sun on the Mac, with Rooftop Season playing here.
        review.ask(.iPhone, song: ListeningTrack(title: "Low Sun", artist: "Drift Hotel", album: "Breakwater"), at: start)
        // Home still reading: nothing to ask about yet, and it waits.
        #expect(review.take(shown: nil, options: homeOptions(ListeningState(mac: nil, iPhone: nil, primary: nil)), now: start) == nil)
        #expect(review.pending != nil)
        // Home shows it: asked once.
        let both = listening(mac: .playing, phone: .playing, primary: .mac)
        #expect(review.take(shown: lowSun, options: homeOptions(both), now: start.addingTimeInterval(1)) == .macToPhone)
        #expect(review.pending == nil)
        #expect(review.take(shown: lowSun, options: homeOptions(both), now: start.addingTimeInterval(1)) == nil)
    }

    @Test func homeDoesNotAskAboutAnotherSongOrALapsedRequest() {
        let review = HandoverReview()
        let start = Date(timeIntervalSince1970: 1_000_000)
        let both = listening(mac: .playing, phone: .playing, primary: .mac)
        // The Mac has moved on from the widget's song: no question.
        review.ask(.iPhone, song: ListeningTrack(title: "Another", artist: "Someone"), at: start)
        #expect(review.take(shown: lowSun, options: homeOptions(both), now: start) == nil)
        // Nor once it has lapsed; it's dropped.
        review.ask(.iPhone, song: lowSun, at: start)
        #expect(review.take(shown: lowSun, options: homeOptions(both), now: start.addingTimeInterval(HandoverReview.lapse)) == nil)
        #expect(review.pending == nil)
        // Nor when it no longer replaces anything: Home's own Continue is there.
        review.ask(.iPhone, song: lowSun, at: start)
        #expect(review.take(shown: lowSun, options: homeOptions(listening(mac: .playing, phone: .paused, primary: .mac)), now: start) == nil)
    }

    // MARK: Reports

    @Test func theMacsRequestCountsAnIPhoneThatPlaysOnAsDone() {
        #expect(HandBackResponder.status(for: .sentKeptHere) == .done)
        #expect(HandBackResponder.status(for: .macPlaysOther) == .failed)
    }

    // MARK: How long it waits (25 December 2026)

    /// Rarely played music can take the Mac over 15 s, and the phone plays on
    /// meanwhile. Shortcuts and widgets are ended by iOS at 30 s, so they don't.
    @Test func onlyTheAppWaitsLongerAndTellsTheMac() async {
        for (source, waits) in [(HandoverSource.app, 25.0), (.shortcuts, nil), (.widget, nil), (.macRequest, nil)] as [(HandoverSource, Double?)] {
            let mac = Mac(Self.macState(.paused)), phone = FakePhoneMusic()
            phone.current = Self.here()
            let began = mac.clock.now
            #expect(await mac.handover(memory: memory).sendBackToMac(with: phone, from: source) == .macDidNotStart)
            #expect(mac.sent.last?.waitsFor == waits, "\(source)")
            #expect(abs(mac.clock.now.timeIntervalSince(began) - (waits ?? 15)) < 1.5, "\(source)")
        }
    }

    // MARK: During the wait (25 December 2026)

    /// A Mac that takes the hand-over and hasn't started the song yet.
    private func macStillLooking(callsOff: Bool? = true) -> Mac {
        let mac = Mac(Self.macState(.paused))
        mac.canCallOff = callsOff
        return mac
    }
    private static let ticketHallOnMac = macState(id: "t5", catalogID: ticketHall, title: "Ticket Hall", artist: "Polly Atlas",
                                                 duration: 312, elapsed: 30, revision: 2)

    /// iOS held the app up past the end of its wait: on a real iPhone the Mac
    /// had started, both played, and the app said it hadn't.
    @Test func anAppHeldUpPastItsWaitStillLooksOnce() async {
        let mac = macStillLooking(), phone = FakePhoneMusic()
        phone.current = Self.here()
        var looks = 0
        mac.onRefresh = {
            looks += 1
            if looks == 2 { mac.clock.advance(60); mac.state = nil }
            if looks == 3 { mac.state = Self.ticketHallOnMac }
        }
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone, from: .app) == .sentBack)
        #expect(phone.pauses == 1 && mac.calledOff.isEmpty)
    }

    /// On a real, locked iPhone with a slow Mac: the Mac was seen to play, 4 s
    /// off, and the phone played on for 6 s more while it looked again.
    @Test(arguments: [true, nil]) func theSongOnTheMacPausesThePhoneBeforeItsPointIsChecked(_ callsOff: Bool?) async {
        let mac = macStillLooking(callsOff: callsOff), phone = FakePhoneMusic()
        phone.current = Self.here(at: 60)   // the Mac says 30
        var landed: Date?
        mac.onRefresh = { if landed == nil, mac.sent.count == 1 { mac.state = Self.ticketHallOnMac; landed = mac.clock.now } else if landed != nil { #expect(phone.pauses == 1) } }
        var corrected: TimeInterval?
        mac.onSend = { if $0.kind == .seek { #expect(phone.pauses == 1); corrected = mac.clock.now.timeIntervalSince(landed!) } }
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone, from: .app) == .sentBack)
        #expect(corrected == (callsOff == true ? 0 : 2.5), "at once where the Mac has made its own seek already")
        #expect(abs((mac.sent.last?.position ?? 0) - 60.3 - (corrected ?? 0)) < 0.01)
    }

    @Test func anotherSongChosenHereCallsTheMacOff() async {
        let mac = macStillLooking(), phone = FakePhoneMusic()
        phone.current = Self.here()
        var looks = 0
        mac.onRefresh = { looks += 1; if looks == 3 { phone.current = Self.allotmentHere } }
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone, from: .app) == .songChanged)
        #expect(mac.calledOff == [mac.sent[0].id], "that hand-over, by its ID")
        #expect(phone.pauses == 0 && looks < 6, "at once, and Allotment plays on")
    }

    @Test func anOlderMacIsNeverSentACallOff() async {
        let mac = macStillLooking(callsOff: nil), phone = FakePhoneMusic()
        phone.current = Self.here()
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone, from: .app) == .macDidNotStart)
        #expect(mac.sent.map(\.kind) == [.playStation], "to it, a call-off is Pause")
    }

    @Test func givingUpCallsTheMacOffEvenWhenItsAnswerNeverCame() async {
        let mac = macStillLooking(), phone = FakePhoneMusic()
        phone.current = Self.here()
        _ = await mac.handover(memory: memory).sendBackToMac(with: phone, from: .app)
        #expect(mac.calledOff.count == 1)
        // The next time its answer is lost, but it's known to understand.
        mac.noAnswer = true
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone, from: .app) == .macDidNotStart)
        #expect(mac.calledOff.count == 2)
    }

    @Test func pausedHereDuringTheWaitTheMacStillTakesIt() async {
        let mac = macStillLooking(), phone = FakePhoneMusic()
        phone.current = Self.here()
        var looks = 0
        mac.onRefresh = {
            looks += 1
            if looks == 2 { phone.current = Self.here(playing: false, at: 24) }
            if looks == 5 { mac.state = Self.ticketHallOnMac }
        }
        #expect(await mac.handover(memory: memory).sendBackToMac(with: phone, from: .app) == .sentBack)
        #expect(mac.sent.last?.kind == .seek && abs((mac.sent.last?.position ?? 0) - 24.3) < 0.1, "where it was paused")
        #expect(mac.calledOff.isEmpty)
    }

    /// iOS is about to stop the app: the hand-over is cancelled, and the Mac told.
    @Test func cancelledItTellsTheMacAndEnds() async {
        let mac = macStillLooking(), phone = FakePhoneMusic()
        phone.current = Self.here()
        let handover = mac.handover(memory: memory)
        var running: Task<SendBackOutcome, Never>?
        var looks = 0
        mac.onRefresh = { looks += 1; if looks == 2 { running?.cancel() } }
        running = Task { await handover.sendBackToMac(with: phone, from: .app) }
        #expect(await running?.value == .macDidNotStart)
        #expect(mac.calledOff.count == 1 && looks == 2 && phone.pauses == 0)
    }

    @Test func aShortcutWaitsLongerOnlyWhileItHasTheTime() async {
        #expect(Handover.shortcutPatience(after: 1) == 20)
        #expect(Handover.shortcutPatience(after: 8) == 18)
        #expect(Handover.shortcutPatience(after: 12) == nil, "15 s, as before")
        let mac = macStillLooking(), phone = FakePhoneMusic()
        phone.current = Self.here()
        let began = mac.clock.now
        _ = await mac.handover(memory: memory).sendBackToMac(with: phone, from: .shortcuts, patience: 18)
        #expect(mac.sent.first?.waitsFor == 18)
        #expect(abs(mac.clock.now.timeIntervalSince(began) - 18) < 1.5)
    }
}
