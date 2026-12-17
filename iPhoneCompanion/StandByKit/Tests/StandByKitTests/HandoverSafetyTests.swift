import Foundation
import Testing
import StandByProtocol
@testable import StandByKit

/// Hand-overs one at a time, and only of the song that was shown
/// (14 December 2026, adaptive listening review §9).
@MainActor
@Suite struct HandoverSafetyTests {
    let memory = HandoverMemory.defaults(UserDefaults(suiteName: "safety-\(UUID().uuidString)")!)

    private func mac(_ state: PlaybackState = .playing, song catalogID: String = "1000000418", title: String = "Song",
                     revision: UInt64 = 1) -> SessionState {
        var song = track()
        song.catalogID = catalogID
        song.title = title
        let playback = message(revision: revision, state: state, track: song)
        return SessionState(sessionID: "s1", mac: PairedMac(id: "a", name: "Studio Mac"), macConnected: true, playback: playback, attributes: nil)
    }

    private func remote(_ relay: FakeRelay, gate: HandoverGate) async throws -> MacRemote {
        let remote = MacRemote(client: relay, gate: gate, now: { Date(timeIntervalSince1970: 1_000_000) }, sleep: { _ in }, memory: memory)
        try await remote.read()
        return remote
    }

    /// Lets a held `play` go.
    @MainActor final class Release {
        var continuation: CheckedContinuation<Void, Never>?
        func hold() async { await withCheckedContinuation { continuation = $0 } }
        func go() { continuation?.resume(); continuation = nil }
    }

    // MARK: One at a time

    @Test func aSecondHandOverWhileOneRunsIsTurnedAwayAndMovesNothing() async throws {
        let gate = HandoverGate()
        let relay = FakeRelay(mac())
        let phone = FakePhoneMusic()
        let release = Release()
        phone.holdPlay = { await release.hold() }
        // Home's Continue on iPhone, waiting on Apple Music.
        let home = try await remote(relay, gate: gate)
        let first = Task { await home.handover().continueOnPhone(with: phone, from: .app) }
        await eventually("the first hand-over waiting on Apple Music") { release.continuation != nil }
        #expect(gate.running == "Continue on iPhone from the app")

        // A widget's Continue on Mac and a second tap, each with their own Handover.
        let widgetPhone = FakePhoneMusic()
        widgetPhone.current = PhoneNowPlaying(catalogID: "1000000994", position: 10, isPlaying: true, title: "Ticket Hall", artist: "Polly Atlas")
        let widget = try await remote(relay, gate: gate)
        #expect(await widget.handover().sendBackToMac(with: widgetPhone, from: .widget) == .busy)
        #expect(await widget.handover().continueOnPhone(with: widgetPhone, from: .widget) == .busy)
        #expect(widgetPhone.asked.isEmpty && widgetPhone.pauses == 0, "Apple Music here untouched")
        #expect(await relay.sent.isEmpty, "nothing sent to the Mac while the first one waits")

        release.go()
        #expect(await first.value == .continued, "the first one finishes as if nothing happened")
        #expect(await relay.sent.map(\.command.kind) == [.pause])
        #expect(gate.running == nil, "free again")
    }

    @Test func theGateIsFreeAfterEveryOutcome() async throws {
        let gate = HandoverGate()
        let phone = FakePhoneMusic()
        phone.starts = false
        let relay = FakeRelay(mac())
        #expect(try await remote(relay, gate: gate).handover().continueOnPhone(with: phone) == .didNotStart)
        #expect(gate.running == nil)
        // Nothing here to send.
        #expect(try await remote(relay, gate: gate).handover().sendBackToMac(with: FakePhoneMusic()) == .nothingPlayingHere)
        #expect(gate.running == nil)
        // The song changed.
        #expect(try await remote(relay, gate: gate).handover().continueOnPhone(
            with: FakePhoneMusic(), expecting: ListeningTrack(title: "Other", artist: "Artist")) == .songChanged)
        #expect(gate.running == nil)
    }

    @Test func aTurnedAwayHandOverIsRecorded() async throws {
        let gate = HandoverGate()
        #expect(gate.enter("Continue on Mac from a widget or control"))
        defer { gate.leave() }
        let defaults = UserDefaults(suiteName: "record-\(UUID().uuidString)")!
        var handover = try await remote(FakeRelay(mac()), gate: gate).handover()
        handover.widgetDefaults = defaults
        #expect(await handover.continueOnPhone(with: FakePhoneMusic(), from: .shortcuts) == .busy)
        let lines = LockScreenRecord.text(in: defaults)
        #expect(lines.contains("busy, Continue on Mac from a widget or control is running; nothing moved"))
    }

    // MARK: The song shown is the song that moves

    @Test func continueOnIPhoneChecksTheShownSongAgainstTheMacsNewestState() async throws {
        // Shown "Song"; by the time the hand-over runs, the Mac plays another.
        let relay = FakeRelay(mac(song: "1000000746", title: "Allotment"))
        let phone = FakePhoneMusic()
        let outcome = try await remote(relay, gate: HandoverGate()).handover()
            .continueOnPhone(with: phone, expecting: ListeningTrack(title: "Song", artist: "Artist", catalogID: "1000000418"))
        #expect(outcome == .songChanged)
        #expect(phone.asked.isEmpty, "nothing started here")
        #expect(await relay.sent.isEmpty, "the Mac plays on")
    }

    @Test func aRemasterWithTheSameTitleIsAnotherSong() async throws {
        // Same title and artist, another catalogue ID.
        let relay = FakeRelay(mac(song: "2000000418"))
        let phone = FakePhoneMusic()
        let outcome = try await remote(relay, gate: HandoverGate()).handover()
            .continueOnPhone(with: phone, expecting: ListeningTrack(title: "Song", artist: "Artist", catalogID: "1000000418"))
        #expect(outcome == .songChanged)
        #expect(phone.asked.isEmpty)
    }

    @Test func theShownSongContinuesEvenWhenTheMacLooksUntouched() async throws {
        // The first drive, then the Mac left paused where it stopped for the phone.
        let phone = FakePhoneMusic()
        let first = try await remote(FakeRelay(mac()), gate: HandoverGate())
        #expect(await first.handover().continueOnPhone(with: phone) == .continued)
        phone.current = PhoneNowPlaying(catalogID: "1000000994", position: 95, isPlaying: false)
        let relay = FakeRelay(mac(.paused, revision: 2))
        // Without a song (Shortcuts): Apple Music here carries on, as before.
        #expect(try await remote(relay, gate: HandoverGate()).handover().continueOnPhone(with: phone) == .resumedHere)
        // With the Mac's song shown (Home, a widget): that song, always.
        let shown = ListeningTrack(title: "Song", artist: "Artist", album: "Album", catalogID: "1000000418")
        #expect(try await remote(relay, gate: HandoverGate()).handover().continueOnPhone(with: phone, expecting: shown) == .continued)
        #expect(phone.asked.last?.ids.first == "1000000418")
    }

    @Test func continueOnMacChecksAppleMusicHereOnceItHasTheGate() async throws {
        let relay = FakeRelay(mac(.paused))
        let phone = FakePhoneMusic()
        // Shown "Ticket Hall"; Apple Music here has moved on to "Allotment".
        phone.current = PhoneNowPlaying(catalogID: "1000000746", position: 20, isPlaying: true, title: "Allotment", artist: "The Small Holdings")
        let outcome = try await remote(relay, gate: HandoverGate()).handover()
            .sendBackToMac(with: phone, expecting: ListeningTrack(title: "Ticket Hall", artist: "Polly Atlas", catalogID: "1000000994"))
        #expect(outcome == .songChanged)
        #expect(phone.pauses == 0, "Apple Music here plays on")
        #expect(await relay.sent.isEmpty, "nothing sent to the Mac")
    }

    // MARK: Identity

    @Test func theStrongestIdentityBothSidesHaveDecides() {
        let original = ListeningTrack(title: "Low Sun", artist: "Drift Hotel", album: "Harbour Lights", catalogID: "1", duration: 241)
        // Catalogue IDs, when both have one, even when the names match.
        #expect(!original.isSameSong(as: ListeningTrack(title: "Low Sun", artist: "Drift Hotel", album: "Harbour Lights", catalogID: "2")))
        #expect(original.isSameSong(as: ListeningTrack(title: "Low Sun (Remastered)", artist: "Drift Hotel", catalogID: "1")))
        // Otherwise the names, and the album and length when both know them.
        let local = ListeningTrack(title: "Low Sun", artist: "Drift Hotel")
        #expect(original.isSameSong(as: local), "a song from the Mac's own files, no album known")
        #expect(!original.isSameSong(as: ListeningTrack(title: "Low Sun", artist: "Drift Hotel", album: "Live at the Pier")))
        #expect(!original.isSameSong(as: ListeningTrack(title: "Low Sun", artist: "Drift Hotel", duration: 312)), "a longer take")
        #expect(original.isSameSong(as: ListeningTrack(title: "Low Sun", artist: "Drift Hotel", duration: 242)), "rounded differently")
        #expect(!original.isSameSong(as: ListeningTrack(title: "Low Sun", artist: "Someone Covering It")))
    }
}
