import Foundation
import os
import Observation
import Testing
import StandByProtocol
@testable import CompanionCore

/// End to end: fake Music ↔ Companion ↔ mock relay, through wire JSON.
@MainActor
@Suite(.serialized) struct CompanionTests {
    struct Rig {
        let companion: Companion
        let music: FakeMusic
        let relay: MockRelayTransport
        let defaults: UserDefaults
    }

    private static let device = DeviceIdentity(id: "test-mac", name: "Test Mac", kind: .mac, appVersion: "test")

    private func rig(state: String = "playing", defaults: UserDefaults? = nil, now: @escaping @Sendable () -> Date = { Date() },
                     tracks: [FakeMusic.Track] = FakeMusic.standardTracks, artworkLookup: (any CatalogArtworkLookup)? = nil,
                     remote: (any MusicRemoteReading)? = nil, quieted: Int? = nil) async -> Rig {
        let music = FakeMusic(tracks: tracks, state: state)
        let relay = MockRelayTransport()
        let defaults = defaults ?? UserDefaults(suiteName: "CompanionTests-\(UUID().uuidString)")!
        if let quieted {
            CompanionStore(defaults: defaults).quietedVolume = quieted
            music.volume = 0
        }
        let companion = Companion(controller: MusicController(runner: music, isRunning: music.processCheck),
                                  transport: relay, store: CompanionStore(defaults: defaults), device: Self.device,
                                  artworkLookup: artworkLookup, now: now, isMusicLaunching: { false })
        companion.settleDelay = .zero
        companion.skipSpacing = .zero
        companion.artworkSettle = 0
        companion.lateStartWait = .milliseconds(300)
        for state in PlaybackState.allCases { companion.monitor.pollIntervals[state] = .seconds(3600) }
        companion.remote = remote
        music.addPage("900", Self.page)
        companion.catalogAlbums = Albums()
        companion.start()
        let ok = await eventually { await relay.sent.contains { if case .state = $0 { true } else { false } } }
        if !ok {
            print("EVENTS:", companion.events.map(\.text))
            print("SENT:", await relay.sentJSON)
            print("SCRIPTS:", music.scripts)
        }
        return Rig(companion: companion, music: music, relay: relay, defaults: defaults)
    }

    @discardableResult
    private func eventually(within seconds: Double = 3, _ condition: () async -> Bool) async -> Bool {
        for _ in 0..<Int(seconds * 100) {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("condition not met within \(seconds) s")
        return false
    }

    /// Until Music hasn't been asked anything for `window`.
    private func quiet(_ music: FakeMusic, for window: Duration = .milliseconds(300)) async {
        var asked = music.scripts.count
        for _ in 0..<20 {
            try? await Task.sleep(for: window)
            if music.scripts.count == asked { return }
            asked = music.scripts.count
        }
    }

    private func states(_ relay: MockRelayTransport) async -> [PlaybackMessage] {
        await relay.sent.compactMap { if case .state(let m) = $0 { m } else { nil } }
    }

    /// Going to sleep: the last state, then goodbye "sleep", then no
    /// connection until the Mac wakes; waking says hello again (25 November 2026).
    @Test func sleepSaysGoodbyeAndWakeReconnects() async throws {
        let r = await rig()
        await r.companion.willSleep()
        let sent = await r.relay.sent
        guard case .goodbye(let reason) = sent.last else { Issue.record("last frame was not goodbye: \(sent.last.map(String.init(describing:)) ?? "none")"); return }
        #expect(reason == "sleep")
        #expect(await r.relay.isConnected == false)
        #expect(r.companion.isAsleep)
        await r.companion.willSleep()
        #expect(await r.relay.sent.count == sent.count, "a second sleep notice sends nothing more")
        let before = await r.relay.sent.count
        await r.companion.didWake()
        #expect(!r.companion.isAsleep)
        #expect(await r.relay.isConnected)
        await eventually { await r.relay.sent.dropFirst(before).contains { if case .hello = $0 { true } else { false } } }
    }

    /// The lid closed on a slow connection: the Mac slept before its goodbye
    /// was done, woke, and the rest of the goodbye must not disconnect it
    /// (24 December 2026: it stayed offline until the next sleep).
    @Test func aGoodbyeThatFinishesAfterWakingDoesntDisconnect() async throws {
        let r = await rig()
        await r.relay.holdGoodbye(.milliseconds(400))
        let sleeping = Task { await r.companion.willSleep() }
        #expect(await eventually { r.companion.isAsleep })
        try await Task.sleep(for: .milliseconds(150))
        await r.companion.didWake()
        await sleeping.value
        #expect(!r.companion.isAsleep)
        #expect(await r.relay.isConnected)
    }

    /// macOS draws the menu bar icon again whenever what it reads is set.
    @Test func readsThatChangeNothingDontRedrawTheMenuBarIcon() async throws {
        let r = await rig(state: "paused")
        await quiet(r.music)
        #expect(await eventually { r.companion.snapshot != nil })
        let redraws = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking { _ = r.companion.isAutomationDenied } onChange: { redraws.withLock { $0 += 1 } }
        let first = r.companion.snapshot?.capturedAt
        r.companion.refresh()
        #expect(await eventually { r.companion.snapshot?.capturedAt != first })
        #expect(redraws.withLock { $0 } == 0)
        r.music.failNext(code: -1743, message: "Not authorised to send Apple events to Music.")
        r.companion.refresh()
        #expect(await eventually { r.companion.isAutomationDenied })
        #expect(redraws.withLock { $0 } == 1)
        r.companion.refresh()
        #expect(await eventually { !r.companion.isAutomationDenied })
        await r.companion.stop()
    }

    @Test func connectingSaysHelloThenSendsState() async throws {
        let r = await rig()
        let sent = await r.relay.sent
        guard case .hello(let hello) = sent.first else { Issue.record("first frame was not hello"); return }
        #expect(hello.protocolVersion == StandByWire.version)
        #expect(hello.device == Self.device)
        let state = try #require(await states(r.relay).last)
        #expect(state.state == .playing)
        #expect(state.track?.title == "Glasshouse Avenue")
        #expect(state.listeningSessionID != nil)
        #expect(r.companion.connection.phase == .connected)
    }

    @Test func pauseFromThePhone() async throws {
        let r = await rig()
        let id = await r.relay.simulateCommand(.pause)
        await eventually { await r.relay.ack(for: id) != nil }
        let ack = try #require(await r.relay.ack(for: id))
        #expect(ack.accepted)
        #expect(r.music.state == "paused")
        // The ack leaves as soon as Music takes the command; the state showing
        // the result follows it, with a later revision (PROTOCOL.md §5).
        await eventually { await states(r.relay).last?.isPlaying == false }
        let last = try #require(await states(r.relay).last)
        #expect(last.revision > ack.revision)
        let sent = await r.relay.sent
        let stateIndex = sent.lastIndex { if case .state(let m) = $0 { m.revision == last.revision } else { false } }
        let ackIndex = sent.lastIndex { if case .ack = $0 { true } else { false } }
        #expect(ackIndex! < stateIndex!)
    }

    // MARK: Continue from iPhone (docs/relay/API-v1.md §14)

    @Test func continueOnIPhonesPauseOffersContinueFromIPhoneUntilMusicPlaysHere() async throws {
        let r = await rig()
        let plain = await r.relay.simulateCommand(.pause)
        await eventually { await r.relay.ack(for: plain) != nil }
        #expect(!r.companion.phoneHasMusic, "an ordinary pause doesn't")
        r.music.state = "playing"
        let marked = await r.relay.simulate(RemoteCommand(kind: .pause, reason: .continueOnPhone))
        await eventually { await r.relay.ack(for: marked)?.accepted == true }
        #expect(r.companion.phoneHasMusic)
        #expect(r.companion.events.contains { $0.text.contains("pause (continue_on_phone)") })
        let play = await r.relay.simulateCommand(.play)
        await eventually { await r.relay.ack(for: play) != nil }
        await eventually { !r.companion.phoneHasMusic }
    }

    @Test func continueFromIPhoneIsOfferedWheneverMusicHereIsntPlaying() async throws {
        let r = await rig(state: "playing")
        let phone = DeviceIdentity(id: "p1", name: "iPhone", kind: .iPhone, appVersion: nil, osVersion: nil)
        await r.relay.simulate(.paired(phone: phone))
        await eventually { r.companion.pairedPhone == phone }
        #expect(!r.companion.offersContinueFromPhone, "not while Music plays here")
        r.music.state = "paused"
        r.companion.refresh()
        #expect(await eventually { r.companion.offersContinueFromPhone }, "paused here, though the phone got its music some other way")
        r.music.state = "stopped"
        r.companion.refresh()
        #expect(await eventually { r.companion.snapshot?.state == .stopped })
        #expect(r.companion.offersContinueFromPhone)
    }

    @Test func continueFromIPhoneIsStillOfferedAfterARestart() async throws {
        let defaults = UserDefaults(suiteName: "CompanionTests-\(UUID().uuidString)")!
        let first = await rig(state: "playing", defaults: defaults)
        let marked = await first.relay.simulate(RemoteCommand(kind: .pause, reason: .continueOnPhone))
        await eventually { await first.relay.ack(for: marked)?.accepted == true }
        #expect(first.companion.phoneHasMusic)
        // The app restarts with Music still paused.
        let again = await rig(state: "paused", defaults: defaults)
        #expect(again.companion.phoneHasMusic)
        // Music playing here ends it, and that's kept too.
        let play = await again.relay.simulateCommand(.play)
        await eventually { await again.relay.ack(for: play) != nil }
        await eventually { !again.companion.phoneHasMusic }
        #expect(await rig(state: "paused", defaults: defaults).companion.phoneHasMusic == false)
    }

    @Test func aReadFromBeforeThePauseDoesntTakeContinueFromIPhoneAway() async throws {
        let r = await rig()
        r.companion.settleDelay = .milliseconds(300)
        let marked = await r.relay.simulate(RemoteCommand(kind: .pause, reason: .continueOnPhone))
        await eventually { await r.relay.ack(for: marked)?.accepted == true }
        // A read taken while Music still said playing lands after the pause.
        r.music.state = "playing"
        r.companion.refresh()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(r.companion.phoneHasMusic)
    }

    @Test func continueFromIPhoneAsksTheRelayAndFollowsItsAnswers() async throws {
        let r = await rig(state: "paused")
        r.companion.continueFromPhone()
        let progress = try #require(r.companion.handBack)
        #expect(progress.status == nil && !progress.isFinished)
        await eventually { await r.relay.sent.contains(.handBackRequest(id: progress.id)) }
        await r.relay.simulate(.handBackStatus(id: UUID(), status: .done))   // someone else's
        await r.relay.simulate(.handBackStatus(id: progress.id, status: .asked))
        await eventually { r.companion.handBack?.status == .asked }
        await r.relay.simulate(.handBackStatus(id: progress.id, status: .working))
        await eventually { r.companion.handBack?.status == .working }
        await r.relay.simulate(.handBackStatus(id: progress.id, status: .done))
        await eventually { r.companion.handBack?.isFinished == true }
        // The phone's play arrives; once Music plays here the row goes.
        let play = await r.relay.simulateCommand(.play)
        await eventually { await r.relay.ack(for: play) != nil }
        await eventually { r.companion.handBack == nil }
    }

    /// 28 November 2026: the phone's playlist or album isn't in the library
    /// and its setting is Ask Every Time, so the question is asked here and
    /// the answer goes in a new request.
    @MainActor final class Asked {
        var answers: [LibraryDialogAnswer?]
        var asked: [Bool] = []
        var items: [HandBackLibraryItem?] = []
        var open: CheckedContinuation<Void, Never>?
        var holds = false
        init(_ answers: LibraryDialogAnswer?...) { self.answers = answers }
        func ask(_ addFailed: Bool, _ item: HandBackLibraryItem? = nil) async -> LibraryDialogAnswer? {
            asked.append(addFailed)
            items.append(item)
            if holds { await withCheckedContinuation { open = $0 } }
            return answers.isEmpty ? nil : answers.removeFirst()
        }
    }

    private func requests(_ r: Rig) async -> [(id: UUID, library: HandBackLibraryChoice?, remember: Bool?)] {
        await r.relay.sent.compactMap {
            if case .handBackRequest(let id, let library, let remember) = $0 { return (id, library, remember) }
            return nil
        }
    }

    @Test func continueFromIPhoneAsksAboutTheLibraryAndSendsTheAnswer() async throws {
        let r = await rig(state: "paused")
        let person = Asked(LibraryDialogAnswer(choice: .add, remember: true))
        r.companion.askLibrary = { await person.ask($0, $1) }
        r.companion.continueFromPhone()
        let first = try #require(r.companion.handBack)
        await eventually { await requests(r).count == 1 }
        #expect(await requests(r).first?.library == .ask, "the menu can ask")
        let today = HandBackLibraryItem(kind: HandBackLibraryItem.playlist, name: "Today")
        await r.relay.simulate(.handBackStatus(id: first.id, status: .needsLibraryChoice, item: today))
        await eventually { await requests(r).count == 2 }
        #expect(person.items == [today], "the dialog names what the phone plays")
        let second = try #require(await requests(r).last)
        #expect(second.library == .add && second.remember == true)
        #expect(second.id != first.id && r.companion.handBack?.id == second.id)
        #expect(r.companion.handBack?.isWaiting == true && r.companion.handBack?.askingYou == false)
        await r.relay.simulate(.handBackStatus(id: second.id, status: .working))
        await eventually { r.companion.handBack?.message == "Adding it to your library…" }
        #expect(person.asked == [false])
        // Adding fails on the phone: asked again, with Try Again.
        person.answers = [LibraryDialogAnswer(choice: .station, remember: false)]
        await r.relay.simulate(.handBackStatus(id: second.id, status: .libraryAddFailed))
        await eventually { await requests(r).count == 3 }
        #expect(person.asked == [false, true])
        #expect(await requests(r).last?.library == .station)
    }

    /// Try Again after a failed add isn't counted against the limit on
    /// questions: each needs the person, who can always cancel (28 November 2026).
    @Test func tryAgainAtTheMacIsNeverCutShort() async throws {
        let r = await rig(state: "paused")
        let again = LibraryDialogAnswer(choice: .add, remember: false)
        let person = Asked(again, again, again, again, again)
        r.companion.askLibrary = { await person.ask($0, $1) }
        r.companion.continueFromPhone()
        await eventually { await requests(r).count == 1 }
        await r.relay.simulate(.handBackStatus(id: try #require(r.companion.handBack?.id), status: .needsLibraryChoice))
        for sent in 2...5 {
            await eventually { await requests(r).count == sent }
            await r.relay.simulate(.handBackStatus(id: try #require(await requests(r).last?.id), status: .libraryAddFailed))
        }
        await eventually { await requests(r).count == 6 }
        #expect(person.asked == [false, true, true, true, true], "four Try Agains, all asked")
        #expect(await requests(r).dropFirst().allSatisfy { $0.library == .add })
    }

    @Test func cancelAtTheMacMovesNothing() async throws {
        let r = await rig(state: "paused")
        let person = Asked(nil)
        r.companion.askLibrary = { await person.ask($0, $1) }
        r.companion.continueFromPhone()
        let id = try #require(r.companion.handBack?.id)
        await eventually { await requests(r).count == 1 }
        await r.relay.simulate(.handBackStatus(id: id, status: .needsLibraryChoice))
        await eventually { r.companion.handBack?.status == .cancelled }
        #expect(r.companion.handBack?.isFinished == true)
        #expect(r.companion.handBack?.message == "Cancelled. Nothing was moved.")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await requests(r).count == 1, "no second request")
    }

    @Test func oneLibraryDialogAtATime() async throws {
        let r = await rig(state: "paused")
        let person = Asked(LibraryDialogAnswer(choice: .station, remember: false))
        person.holds = true
        r.companion.askLibrary = { await person.ask($0, $1) }
        r.companion.continueFromPhone()
        let id = try #require(r.companion.handBack?.id)
        await eventually { await requests(r).count == 1 }
        await r.relay.simulate(.handBackStatus(id: id, status: .needsLibraryChoice))
        await eventually { person.open != nil }
        // The menu keeps its spinner while the dialog is open.
        #expect(r.companion.handBack?.isWaiting == true && r.companion.handBack?.message == "Waiting for your choice…")
        // Clicked again while the dialog is open: the new request's question shares it.
        r.companion.continueFromPhone()
        let again = try #require(r.companion.handBack?.id)
        await eventually { await requests(r).count == 2 }
        await r.relay.simulate(.handBackStatus(id: again, status: .needsLibraryChoice))
        await eventually { r.companion.handBack?.status == .needsLibraryChoice }
        #expect(person.asked.count == 1)
        person.open?.resume()
        await eventually { await requests(r).count == 3 }
        #expect(await requests(r).last?.library == .station)
    }

    @Test func theShortcutsActionNeverAsks() async throws {
        let r = await rig(state: "paused")
        let person = Asked()
        r.companion.askLibrary = { await person.ask($0, $1) }
        r.companion.continueFromPhone(canAsk: false)
        await eventually { await requests(r).count == 1 }
        #expect(await requests(r).first?.library == nil, "the phone follows its setting; Ask Every Time is the station")
        #expect(person.asked.isEmpty)
    }

    @Test func continueFromIPhoneGivesUpWhenNothingAnswers() async throws {
        let r = await rig(state: "paused")
        r.companion.handBackTimeout = .milliseconds(50)
        r.companion.continueFromPhone()
        await eventually { r.companion.handBack?.timedOut == true }
        #expect(r.companion.handBack?.isFinished == true)
        // A late answer still counts.
        await r.relay.simulate(.handBackStatus(id: r.companion.handBack!.id, status: .working))
        await eventually { r.companion.handBack?.timedOut == false && r.companion.handBack?.status == .working }
    }

    @Test func continueFromIPhoneSaysAtOnceWhenTheRelayIsntThere() async throws {
        let r = await rig(state: "paused")
        await r.relay.simulateDrop(retryAt: Date().addingTimeInterval(30))
        await eventually { r.companion.connection.phase != .connected }
        r.companion.continueFromPhone()
        #expect(r.companion.handBack?.status == .unreachable)
        #expect(await !r.relay.sent.contains { if case .handBackRequest = $0 { true } else { false } })
        // This Mac is the one offline, not the iPhone (14 December 2026).
        #expect(r.companion.handBack?.macOffline == true)
        #expect(r.companion.handBack?.message == "This Mac isn’t connected, so your iPhone couldn’t be asked. Check that this Mac is online.")
    }

    @Test func pairRequestsWaitForTheMac() async throws {
        let r = await rig()
        let phone = DeviceIdentity(id: "p", name: "Test iPhone", kind: .iPhone)
        let request = PairRequest(claimID: "c1", phone: phone, expiresAt: Date().addingTimeInterval(300))
        await r.relay.simulate(.pairRequest(request))
        await eventually { r.companion.pairRequests == [request] }
        #expect(await !r.relay.sent.contains { if case .pairDecision = $0 { true } else { false } })
        r.companion.decidePairing("c1", approved: true)
        await eventually { await r.relay.sent.contains(.pairDecision(claimID: "c1", approved: true)) }
        #expect(r.companion.pairRequests.isEmpty)
        await r.relay.simulate(.paired(phone: phone))
        await eventually { r.companion.pairedPhone == phone }
    }

    @Test func nextChangesTrackButNotSession() async throws {
        let r = await rig()
        let before = try #require(await states(r.relay).last)
        let id = await r.relay.simulateCommand(.next)
        await eventually { await r.relay.ack(for: id) != nil }
        let after = try #require(await states(r.relay).last)
        #expect(after.track?.id.hasPrefix("pid:542CEB17C137B3A5-") == true)
        #expect(after.listeningSessionID == before.listeningSessionID)
        #expect(after.elapsedTime == 0)
        #expect(after.revision > before.revision)
    }

    @Test func repeatedCommandIDActsOnce() async throws {
        let r = await rig(state: "paused")
        let id = UUID()
        await r.relay.simulateCommand(.play, id: id)
        await r.relay.simulateCommand(.play, id: id)
        await eventually { await r.relay.sent.filter { if case .ack = $0 { true } else { false } }.count == 2 }
        #expect(r.music.commands == [.play])
        let acks = await r.relay.sent.compactMap { if case .ack(let a) = $0 { a } else { nil } }
        #expect(acks[0] == acks[1])
    }

    @Test func staleCommandIsRefusedUnsent() async throws {
        let r = await rig()
        let id = await r.relay.simulateCommand(.pause, issuedAt: Date().addingTimeInterval(-60))
        await eventually { await r.relay.ack(for: id) != nil }
        let ack = try #require(await r.relay.ack(for: id))
        #expect(!ack.accepted)
        #expect(ack.error?.code == .commandExpired)
        #expect(r.music.commands.isEmpty)
    }

    @Test func closedMusicRefusesCommandsWithoutLaunching() async throws {
        let r = await rig()
        r.music.running = false
        r.companion.refresh()
        await eventually { await states(r.relay).last?.state == .notRunning }
        let scriptsBefore = r.music.scripts.count
        let id = await r.relay.simulateCommand(.play)
        await eventually { await r.relay.ack(for: id) != nil }
        let ack = try #require(await r.relay.ack(for: id))
        #expect(ack.error?.code == .musicNotRunning)
        #expect(r.music.scripts.count == scriptsBefore)   // not a single Apple Event
        #expect(await states(r.relay).last?.listeningSessionID == nil)
    }

    @Test func unknownCommandKindIsRejectedByID() async throws {
        let r = await rig()
        let id = UUID()
        await r.relay.simulateJSON(Data(#"{"type":"command","command":{"id":"\#(id.uuidString)","kind":"shuffle"}}"#.utf8))
        await eventually { await r.relay.ack(for: id) != nil }
        #expect(await r.relay.ack(for: id)?.error?.code == .unsupportedCommand)
    }

    @Test func seekFromThePhoneMovesMusicAndIsClampedToTheTrack() async throws {
        let r = await rig()
        let id = await r.relay.simulate(.seek(to: 120.5))
        await eventually { await r.relay.ack(for: id) != nil }
        #expect(await r.relay.ack(for: id)?.accepted == true)
        #expect(r.music.position == 120.5)
        await eventually { await states(r.relay).last?.elapsedTime == 120.5 }
        let far = await r.relay.simulate(.seek(to: 9_999))
        await eventually { await r.relay.ack(for: far) != nil }
        #expect(r.music.position == 473.114, "clamped to the track's duration")
    }

    @Test func volumeFromThePhoneSetsMusicsOwnVolumeAndIsReported() async throws {
        let r = await rig()
        #expect(await states(r.relay).last?.volume == 1.0, "the first state carries Music's volume")
        let id = await r.relay.simulate(.setVolume(0.4))
        await eventually { await r.relay.ack(for: id) != nil }
        #expect(await r.relay.ack(for: id)?.accepted == true)
        #expect(r.music.volume == 40)
        await eventually { await states(r.relay).last?.volume == 0.4 }
        let loud = await r.relay.simulate(.setVolume(7))
        await eventually { await r.relay.ack(for: loud) != nil }
        #expect(r.music.volume == 100, "clamped to 0…1")
    }

    /// States carry no AirPlay devices (choosing one from the phone was
    /// dropped, 23 November 2026); the command still works for an id.
    @Test func statesCarryNoOutputsAndSelectOutputStillWorks() async throws {
        let r = await rig()
        let first = try #require(await states(r.relay).last)
        #expect(first.outputs == nil)
        let id = await r.relay.simulate(.selectOutput("f2:b6:61:a7:54:f9"))
        await eventually { await r.relay.ack(for: id) != nil }
        #expect(await r.relay.ack(for: id)?.accepted == true)
        #expect(r.music.selectedOutputs == ["Study HomePod"])
        let unknown = await r.relay.simulate(.selectOutput("00:11:22:33:44:55"))
        await eventually { await r.relay.ack(for: unknown) != nil }
        #expect(await r.relay.ack(for: unknown)?.error?.code == .invalidRequest)
        #expect(r.music.selectedOutputs == ["Study HomePod"])
    }

    /// Listening (6 December 2026) hears each read while something is on,
    /// and is told before Continue on Mac starts Music.
    final class RecordingListener: ListeningObserver {
        var reads: [MusicSnapshot] = []
        var handovers: [Date] = []
        func observe(_ snapshot: MusicSnapshot, catalogID: String?, artwork: ProcessedArtwork?) { reads.append(snapshot) }
        func handoverBegins(at date: Date) { handovers.append(date) }
    }

    @Test func listeningHearsEachReadAndEachHandover() async {
        let r = await rig()
        let listener = RecordingListener()
        r.companion.listening = listener
        r.companion.refresh()
        await eventually { !listener.reads.isEmpty }
        #expect(listener.reads.last?.track != nil)
        let id = await r.relay.simulate(.playStation(seededBy: "1000000001"))
        await eventually { await r.relay.ack(for: id) != nil }
        #expect(listener.handovers.count == 1)
    }

    @Test func listeningIsCalledOnlyWhileSomethingIsOn() async {
        let r = await rig()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("listening-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let c = ListeningController(folder: folder, tokens: MemoryListeningTokenStore(), http: FakeHTTP(),
                                    defaults: UserDefaults(suiteName: "CompanionTests-\(UUID().uuidString)")!, appVersion: "test")
        c.attach(to: r.companion)
        #expect(r.companion.listening == nil, "off: never called")
        c.setHistory(true)
        #expect(r.companion.listening === c)
        c.setHistory(false)
        #expect(r.companion.listening == nil)
    }

    /// Apple Music's album 900, which this Mac's library doesn't have.
    static let page = [
        FakeMusic.Track(title: "Opening Night", artist: "Ivo Marsh", album: "Night Works", duration: 200, pid: "9000000000000001", artwork: nil),
        FakeMusic.Track(title: "Notquiteyet", artist: "Ivo Marsh", album: "Night Works", duration: 240.5, pid: "9000000000000002", artwork: nil),
        FakeMusic.Track(title: "Low Tide", artist: "Ivo Marsh", album: "Night Works", duration: 180, pid: "9000000000000003", artwork: nil),
    ]
    struct Albums: CatalogAlbumLookup {
        var songs = [CatalogAlbum.Song(catalogID: "1000017068", title: "Opening Night", duration: 200),
                     .init(catalogID: "1000017069", title: "Notquiteyet", duration: 240.5),
                     .init(catalogID: "1000017070", title: "Low Tide", duration: 180)]
        var delay: Duration = .zero
        func album(withSong catalogID: String) async -> CatalogAlbum? {
            try? await Task.sleep(for: delay)
            return songs.contains { $0.catalogID == catalogID } ? CatalogAlbum(id: "900", songs: songs) : nil
        }
    }

    // MARK: The exact song, from outside the library (24 December 2026)

    @Test func aSongOutsideTheLibraryPlaysItself() async throws {
        let r = await rig(state: "paused")
        _ = r.music.run(.setShuffle(true))
        let before = await states(r.relay).count
        let id = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "NOTQUITEYET", issuedAt: Date()))
        #expect(await eventually { await r.relay.ack(for: id)?.accepted == true })
        #expect(await r.relay.ack(for: id)?.startedAtTheSong == true, "the phone waits for this song and no other")
        #expect(await eventually { r.music.playerState == "playing" && r.music.position > 60 }, "from where the phone is")
        #expect(r.music.current.title == "Notquiteyet" && r.music.position < 75)
        #expect(await eventually { !r.music.heard.isEmpty })
        #expect(r.music.heard == ["Notquiteyet"], "the album's first song isn't heard")
        #expect(!r.music.shuffle, "shuffle would start on another song")
        #expect(!r.music.openedLocations.contains { $0.contains("/station/") })
        #expect(await eventually { await self.states(r.relay).last?.track?.title == "Notquiteyet" })
        let said = await states(r.relay).dropFirst(before).compactMap(\.track?.title)
        #expect(!said.contains("Opening Night"), "the phone never hears of the song on the way")
    }

    @Test func theAlbumsFirstAndLastSongsWork() async throws {
        for (id, title) in [("1000017068", "Opening Night"), ("1000017070", "Low Tide")] {
            let r = await rig(state: "playing")
            _ = await r.relay.simulate(.playStation(seededBy: id, position: 30, title: title, issuedAt: Date()))
            #expect(await eventually { r.music.playerState == "playing" && r.music.current.title == title && r.music.position > 29 })
        }
    }

    @Test func aSongTheCatalogueDoesntHaveChangesNothingHere() async throws {
        let r = await rig(state: "playing")
        let playing = r.music.current.title
        let id = await r.relay.simulate(.playStation(seededBy: "1000099999", position: 61, title: "Unknown", issuedAt: Date()))
        #expect(await eventually { await r.relay.ack(for: id) != nil })
        #expect(await r.relay.ack(for: id)?.accepted == false, "the phone is told at once and plays on")
        #expect(r.music.playerState == "playing" && r.music.current.title == playing && r.music.openedLocations.isEmpty)
        #expect(!r.music.commands.contains(.stop))
    }

    /// Music's page has another song where the catalogue says this one is.
    @Test func aSongThatCantBeFoundIsNeverReplacedByAnother() async throws {
        let r = await rig(state: "playing")
        r.music.addPage("900", [Self.page[0], Self.page[2]])
        _ = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", issuedAt: Date()))
        #expect(await eventually { r.companion.events.contains { $0.text.contains("couldn't start the song") } })
        #expect(r.music.playerState == "stopped" && r.music.heard.isEmpty, "silence, not another song")
    }

    /// Music says the jump is done, then takes seconds to load the song. A skip
    /// meanwhile went past it: 5 of 20 on real Music with the network busy.
    private struct SlowRemote: MusicRemoteReading, MusicRemoteQueueing {
        let music: FakeMusic
        func queue(current track: MusicTrack?) async -> RemoteQueue? { nil }
        func modesAvailable() async -> (shuffle: Bool?, repeating: Bool?) { (nil, nil) }
        func playUpNext(at index: Int, title: String, catalogID: String?) async -> QueueEditOutcome {
            Task { try? await Task.sleep(for: .milliseconds(4_500)); for _ in 0...index { music.startNextSong() } }
            return .done
        }
        func clearUpNext() async -> QueueEditOutcome { .done }
    }

    @Test func aSongThatLoadsSlowlyIsWaitedFor() async throws {
        let r = await rig(state: "paused")
        r.companion.remote = SlowRemote(music: r.music)
        _ = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", issuedAt: Date()))
        #expect(await eventually(within: 10) { r.music.playerState == "playing" && r.music.position > 60 })
        #expect(r.music.current.title == "Notquiteyet" && !r.music.commands.contains(.next))
    }

    /// `play` came while Music still showed the page before.
    @Test func aPageThatWasShowingBeforeIsntPlayed() async throws {
        let r = await rig(state: "paused")
        r.music.showFirst(FakeMusic.standardTracks)
        _ = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", issuedAt: Date()))
        #expect(await eventually { r.music.playerState == "playing" && r.music.position > 60 })
        #expect(await eventually { !r.music.heard.isEmpty })
        #expect(r.music.heard == ["Notquiteyet"])
    }

    /// Seen with a real iPhone: at the right point, but paused.
    @Test func aSongThatStopsAfterItsSeekIsPlayedAgain() async throws {
        let r = await rig(state: "paused")
        r.music.stopAfterSeek()
        _ = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", issuedAt: Date()))
        #expect(await eventually(within: 5) { r.companion.events.contains { $0.text.contains("the song itself") } })
        #expect(r.music.playerState == "playing" && r.music.position > 60)
        #expect(await eventually { await self.states(r.relay).last?.state == .playing }, "and the phone hears it play")
    }

    // From the review of 24 December 2026.

    /// Music waiting for `play`, as while a page loads: a start that lasts.
    private func starting(volume: Int = 64) async -> Rig {
        let r = await rig(state: "playing")
        r.music.volume = volume
        r.companion.remote = SlowRemote(music: r.music)
        _ = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", issuedAt: Date()))
        #expect(await eventually { r.music.volume == 0 && r.music.current.pid.hasPrefix("9") && r.music.playerState == "playing" })
        return r
    }

    @Test func aStartEndedOnTheWayIsNeverHeard() async throws {
        let r = await starting()
        let id = await r.relay.simulate(RemoteCommand(kind: .pause, issuedAt: Date()))
        await eventually { await r.relay.ack(for: id) != nil }
        #expect(await eventually { r.music.volume == 64 })
        #expect(r.music.playerState != "playing" && r.music.heard.isEmpty, "\(r.music.heard)")
    }

    @Test func repeatAndPlayDontEndAStart() async throws {
        let r = await starting()
        let id = await r.relay.simulate(.setRepeat(.all, issuedAt: Date()))
        let play = await r.relay.simulate(RemoteCommand(kind: .play, issuedAt: Date()))
        await eventually { await r.relay.ack(for: play) != nil }
        #expect(await r.relay.ack(for: id)?.accepted == false)
        #expect(await r.relay.ack(for: play)?.accepted == true)
        #expect(await eventually(within: 10) { r.music.heard == ["Notquiteyet"] })
        #expect(r.music.volume == 64)
    }

    @Test func theMacsOwnButtonsEndAStart() async throws {
        let r = await starting()
        r.companion.perform(.pause)
        #expect(await eventually { r.music.volume == 64 })
        try? await Task.sleep(for: .milliseconds(700))
        #expect(r.music.playerState != "playing" && r.music.heard.isEmpty)
    }

    @Test func quittingSecondChairOnTheWayGivesTheVolumeBack() async throws {
        let r = await starting()
        await r.companion.stop()
        #expect(r.music.volume == 64 && r.music.heard.isEmpty)
    }

    /// Music quit on the way, and is opened again: silent until 24 December.
    @Test func theVolumeComesBackWithMusic() async throws {
        let r = await starting()
        r.music.running = false
        #expect(await eventually { r.companion.events.contains { $0.text.contains("couldn't start the song") } })
        #expect(CompanionStore(defaults: r.defaults).quietedVolume == 64)
        r.music.state = "paused"
        r.music.running = true
        r.companion.refresh()
        #expect(await eventually { r.music.volume == 64 })
        #expect(CompanionStore(defaults: r.defaults).quietedVolume == nil)
    }

    @Test func aVolumeLeftToGoBackDoesntHoldThePhonesSlider() async throws {
        let r = await rig(state: "playing")
        CompanionStore(defaults: r.defaults).quietedVolume = 64
        let id = await r.relay.simulate(.setVolume(0.3, issuedAt: Date()))
        await eventually { await r.relay.ack(for: id)?.accepted == true }
        #expect(await eventually { r.music.volume == 30 && CompanionStore(defaults: r.defaults).quietedVolume == nil })
    }

    /// Silent on the way, and at the level it had once it's the song, or not.
    @Test func musicsVolumeComesBackHoweverItEnds() async throws {
        let r = await rig(state: "playing")
        r.music.volume = 64
        _ = await r.relay.simulate(.playStation(seededBy: "1000017070", position: 30, title: "Low Tide", issuedAt: Date()))
        #expect(await eventually { r.music.volume == 0 })
        #expect(await eventually { r.music.heard == ["Low Tide"] }, "only the song asked for is ever heard: \(r.music.heard)")
        #expect(r.music.volume == 64)

        let failing = await rig(state: "playing")
        failing.music.volume = 64
        failing.music.addPage("900", [Self.page[0], Self.page[2]])
        _ = await failing.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", issuedAt: Date()))
        #expect(await eventually(within: 8) { failing.companion.events.contains { $0.text.contains("couldn't start the song") } })
        #expect(await eventually { failing.music.volume == 64 })
        #expect(failing.music.playerState == "stopped" && failing.music.heard.isEmpty)

        let paused = await rig(state: "playing")
        paused.music.volume = 64
        _ = await paused.relay.simulate(.playStation(seededBy: "1000017070", title: "Low Tide", issuedAt: Date()))
        #expect(await eventually { paused.music.volume == 0 })
        _ = await paused.relay.simulateCommand(.pause)
        #expect(await eventually { paused.music.volume == 64 })
        #expect(paused.music.playerState != "playing" && paused.music.heard.isEmpty)
    }

    @Test func aLevelChosenWhileMusicIsSilentIsTheSongs() async throws {
        let r = await rig(state: "playing")
        r.music.volume = 64
        _ = await r.relay.simulate(.playStation(seededBy: "1000017070", position: 30, title: "Low Tide", issuedAt: Date()))
        #expect(await eventually { r.music.volume == 0 })
        _ = await r.relay.simulate(.setVolume(0.3))
        #expect(await eventually { r.music.volume == 30 })
        #expect(r.music.heard == ["Low Tide"])
    }

    @Test func aVolumeLeftAtZeroByACrashComesBackAtTheNextStart() async throws {
        let r = await rig(state: "paused", quieted: 64)
        #expect(await eventually { r.music.volume == 64 })
    }

    /// The same title twice: a live take, then the song. Length tells them apart.
    @Test func aSongOfTheSameNameIsNotTakenForIt() async throws {
        let r = await rig(state: "paused")
        var live = Self.page[1]
        live.duration = 401
        live.pid = "9000000000000009"
        r.music.addPage("900", [live, Self.page[0], Self.page[1]])
        r.companion.catalogAlbums = Albums(songs: [.init(catalogID: "1", title: "Notquiteyet", duration: 401)] + Albums().songs)
        _ = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", issuedAt: Date()))
        #expect(await eventually { r.music.playerState == "playing" && r.music.position > 60 })
        #expect(r.music.current.duration == 240.5)
    }

    @Test func pauseFromThePhoneEndsTheStartOfASong() async throws {
        let r = await rig(state: "paused")
        r.companion.catalogWait = .milliseconds(20)
        r.companion.catalogAlbums = Albums(delay: .milliseconds(300))
        let id = await r.relay.simulate(.playStation(seededBy: "1000017069", title: "Notquiteyet", issuedAt: Date()))
        #expect(await eventually { await r.relay.ack(for: id)?.startedAtTheSong == true }, "a slow look-up is answered in time")
        let pause = await r.relay.simulateCommand(.pause)
        #expect(await eventually { await r.relay.ack(for: pause) != nil })
        try await Task.sleep(for: .milliseconds(500))
        #expect(r.music.openedLocations.isEmpty && !r.music.commands.contains(.stop), "nothing started after the pause")
    }

    @Test func aBurstOfCommandsIsConfirmedBeforeOneSettleRead() async throws {
        let r = await rig()
        r.companion.settleDelay = .milliseconds(400)
        // Start-up has settled: its reads, and the monitor's first poll, 2 s
        // after start while Music's state is unknown. Other suites share the
        // main actor and can stretch start-up past a fixed wait, which let
        // that poll land in the count below (6 December 2026).
        try? await Task.sleep(for: .milliseconds(2_100))
        await quiet(r.music)
        let before = r.music.scripts.filter { $0 == .snapshot }.count
        let started = Date()
        let ids = [await r.relay.simulateCommand(.next), await r.relay.simulateCommand(.next), await r.relay.simulateCommand(.pause)]
        for id in ids { await eventually { await r.relay.ack(for: id) != nil } }
        #expect(Date().timeIntervalSince(started) < 0.3, "no command waited behind a sleeping settle-read")
        #expect(r.music.scripts.filter { $0 == .snapshot }.count == before, "no read has run yet")
        try? await Task.sleep(for: .milliseconds(900))
        let reads = r.music.scripts.filter { $0 == .snapshot }.count - before
        #expect(reads == 1, "one read after the burst, not one per command (\(reads))")
    }

    @Test func skipsAreSpacedSoMusicDoesntDropOne() async throws {
        let r = await rig()
        r.companion.skipSpacing = .milliseconds(400)
        let first = await r.relay.simulateCommand(.next)
        await eventually { await r.relay.ack(for: first) != nil }
        let started = Date()
        let second = await r.relay.simulateCommand(.next)
        await eventually { await r.relay.ack(for: second) != nil }
        #expect(Date().timeIntervalSince(started) >= 0.3, "the second skip waited for the first to settle")
        let pause = await r.relay.simulateCommand(.pause)
        let before = Date()
        await eventually { await r.relay.ack(for: pause) != nil }
        #expect(Date().timeIntervalSince(before) < 0.3, "only skips are spaced")
    }

    @Test func aPausedPhonesPositionIsNotMovedOn() async throws {
        let r = await rig(state: "paused")
        let issued = Date().addingTimeInterval(-3)   // three seconds old: a playing phone would be 3 s further on
        let id = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 30, title: "Notquiteyet", positionIsPaused: true, issuedAt: issued))
        await eventually { await r.relay.ack(for: id)?.accepted == true }
        #expect(await eventually { r.music.position > 29 })
        #expect(r.music.position < 31, "seeked to where the phone stopped, not three seconds past it (\(r.music.position))")
    }

    @Test func theMacSaysWhereItIsRightAfterItsOwnSeek() async throws {
        let r = await rig(state: "paused")
        await eventually { r.music.position < 20 }
        let id = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", issuedAt: Date()))
        await eventually { await r.relay.ack(for: id)?.accepted == true }
        // Polls are an hour apart in this rig, so only the Mac's own refresh can say it.
        let said = await eventually {
            let list = await self.states(r.relay)
            return list.contains { (m: PlaybackMessage) in m.track?.title == "Notquiteyet" && m.elapsedTime > 60 }
        }
        #expect(said)
    }

    // MARK: The Mac app's updates (16 December 2026)

    @Test func theUpdaterFindingsGoToTheRelayAndAgainAfterAReconnect() async throws {
        let r = await rig()
        r.companion.reportAvailableUpdate("0.6.1")
        #expect(await eventually { await r.relay.sent.contains { $0 == .updateStatus(available: "0.6.1") } })
        let before = await r.relay.sent.count
        r.companion.reportAvailableUpdate("0.6.1")
        try await Task.sleep(for: .milliseconds(50))
        #expect(await r.relay.sent.count == before, "the same news isn't sent again")
        await r.companion.receive(.welcome(protocolVersion: StandByWire.version))
        #expect(await eventually { await r.relay.sent.filter { $0 == .updateStatus(available: "0.6.1") }.count == 2 }, "re-sent after a reconnect")
        r.companion.reportAvailableUpdate(nil)
        #expect(await eventually { await r.relay.sent.contains { $0 == .updateStatus(available: nil) } })
    }

    @Test func theUpdatersFirstFindingsWaitForTheRelay() async throws {
        let r = await rig()
        await r.relay.simulateStatus(.disconnected)
        #expect(await eventually { r.companion.connection.phase != .connected })
        r.companion.reportAvailableUpdate(nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await !r.relay.sent.contains { if case .updateStatus = $0 { true } else { false } }, "nothing sent while disconnected")
        await r.companion.receive(.welcome(protocolVersion: StandByWire.version))
        #expect(await eventually { await r.relay.sent.contains { $0 == .updateStatus(available: nil) } },
                "the welcome says it, \"none\" included, so an older version's news is cleared")
    }

    // MARK: Continue on Mac with a playlist (17 November 2026)

    private static let place = PlaylistPlace(name: "Road Trip", cloudID: "pl.u-Zx9yW8vU7tS6r", count: 123, index: 59)

    /// Music's remote protocol as Continue on Mac uses it: records what it
    /// was asked to play, and starts Music's next song when it "plays".
    private final class PlaylistRemote: MusicRemoteReading, MusicRemotePlaying, @unchecked Sendable {
        let outcome: PlaylistPlayOutcome
        let music: FakeMusic
        private let lock = NSLock()
        private var _asked: [(String, PlaylistPlace)] = []
        var asked: [(String, PlaylistPlace)] { lock.withLock { _asked } }
        /// Answers `.notHere` this many times first, as for a playlist still on its way.
        private var notHereFirst: Int
        /// The library's persistent IDs for the asked-for song; empty when unknown.
        let ids: Set<String>
        init(_ outcome: PlaylistPlayOutcome, music: FakeMusic, notHereFirst: Int = 0, ids: Set<String> = []) {
            self.outcome = outcome
            self.music = music
            self.notHereFirst = notHereFirst
            self.ids = ids
        }
        func persistentIDs(forCatalogID catalogID: String) async -> Set<String> { ids }
        private func answer() -> PlaylistPlayOutcome {
            lock.withLock {
                guard notHereFirst > 0 else { return outcome }
                notHereFirst -= 1
                return .notHere
            }
        }
        func queue(current track: MusicTrack?) async -> RemoteQueue? { nil }
        func play(_ catalogID: String, in place: PlaylistPlace) async -> PlaylistPlayOutcome {
            lock.withLock { _asked.append((catalogID, place)) }
            let outcome = answer()
            if case .played = outcome { music.startNextSong() }
            return outcome
        }
        private var _library: [String] = []
        var library: [String] { lock.withLock { _library } }
        func playInLibrary(_ catalogID: String, beforeStart: @escaping @Sendable () async -> Void) async -> PlaylistPlayOutcome {
            lock.withLock { _library.append(catalogID) }
            let outcome = answer()
            guard case .played = outcome else { return outcome }
            await beforeStart()
            music.startNextSong()
            return outcome
        }
        private var _albums: [(String, AlbumPlace)] = []
        var albums: [(String, AlbumPlace)] { lock.withLock { _albums } }
        func playAlbum(_ catalogID: String, in place: AlbumPlace, beforeStart: @escaping @Sendable () async -> Void) async -> PlaylistPlayOutcome {
            lock.withLock { _albums.append((catalogID, place)) }
            let outcome = answer()
            guard case .played = outcome else { return outcome }
            await beforeStart()
            music.startNextSong()
            return outcome
        }
    }

    private static let album = AlbumPlace(title: "Made-Up Album", artist: "Made-Up Band", count: 25, index: 9, shuffled: true)

    @Test func anAlbumFromThePhonePlaysInOrderWithShuffleOff() async throws {
        let r = await rig(state: "paused")
        _ = r.music.run(.setShuffle(true))
        let remote = PlaylistRemote(.played(index: 9), music: r.music)
        r.companion.remote = remote
        let id = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", album: Self.album, issuedAt: Date()))
        await eventually { await r.relay.ack(for: id) != nil }
        #expect(await r.relay.ack(for: id)?.accepted == true)
        #expect(await r.relay.ack(for: id)?.startedAtTheSong == true, "only the phone's song counts as arrived")
        #expect(remote.albums.map(\.0) == ["1000017069"])
        #expect(remote.asked.isEmpty, "not a playlist")
        #expect(r.music.openedLocations.isEmpty, "nothing opened")
        #expect(!r.music.shuffle, "Music can't shuffle within an album, so it plays in order")
        #expect(await eventually { r.music.position > 60 })
        #expect(!r.companion.events.contains { $0.text.contains("Made-Up") })
    }

    /// 16 December 2026: an album's index counted songs outside the library,
    /// and Music started a neighbour. The song that starts is checked by its
    /// persistent ID, so a song that only shares the title isn't taken for
    /// it, and the right song is found whatever its title says.
    @Test func anAlbumThatStartsOnAnotherSongIsNotTakenForTheSong() async throws {
        let r = await rig(state: "paused")   // the next song is "Notquiteyet", 542CEB17C137B3A5
        r.companion.remote = PlaylistRemote(.played(index: 9), music: r.music, ids: ["00000000000000AB"])
        let id = await r.relay.simulate(RemoteCommand.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", album: Self.album, issuedAt: Date()))
        await eventually { await r.relay.ack(for: id)?.accepted == true }
        #expect(await eventually { r.companion.events.contains { $0.text.contains("started another song, not the one asked for") } })
        #expect(await eventually { r.music.position > 60 }, "then the song itself")
        #expect(r.music.current.pid == "9000000000000002")
    }

    @Test func anAlbumThatStartsOnTheSongIsKnownByItsPersistentID() async throws {
        let r = await rig(state: "paused")
        r.companion.remote = PlaylistRemote(.played(index: 9), music: r.music, ids: ["542CEB17C137B3A5", "00000000000000AB"])
        let id = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Not Quite Yet (Live)", album: Self.album,
                                                     issuedAt: Date()))
        await eventually { await r.relay.ack(for: id)?.accepted == true }
        #expect(await eventually { r.music.position > 60 }, "seeked: the persistent ID says it's the song, whatever its title")
        #expect(!r.companion.events.contains { $0.text.contains("another song") })
    }

    @Test func aPlaylistWinsOverAnAlbumAndWithoutTheAlbumItsTheSong() async throws {
        let r = await rig(state: "paused")
        let remote = PlaylistRemote(.played(index: 59), music: r.music)
        r.companion.remote = remote
        let both = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", playlist: Self.place,
                                                       album: Self.album, issuedAt: Date()))
        await eventually { await r.relay.ack(for: both)?.accepted == true }
        #expect(remote.asked.count == 1 && remote.albums.isEmpty)

        let r2 = await rig(state: "paused")
        let missing = PlaylistRemote(.notHere, music: r2.music)
        r2.companion.remote = missing
        let id = await r2.relay.simulate(.playStation(seededBy: "1000017069", album: Self.album, issuedAt: Date()))
        await eventually { await r2.relay.ack(for: id)?.accepted == true }
        #expect(await r2.relay.ack(for: id)?.startedAtTheSong == true)
        #expect(missing.albums.count == 1)
        #expect(await eventually { r2.music.heard == ["Notquiteyet"] })
    }

    @Test func aPlaylistFromThePhonePlaysFromTheSong() async throws {
        let r = await rig(state: "paused")   // on "Glasshouse Avenue"; the playlist starts with "Notquiteyet"
        let remote = PlaylistRemote(.played(index: 59), music: r.music)
        r.companion.remote = remote
        let id = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", playlist: Self.place,
                                                     issuedAt: Date()))
        await eventually { await r.relay.ack(for: id) != nil }
        #expect(await r.relay.ack(for: id)?.accepted == true)
        #expect(await r.relay.ack(for: id)?.startedAtTheSong == true, "a playlist from the song: only that song counts")
        #expect(remote.asked.map(\.0) == ["1000017069"])
        #expect(remote.asked.first?.1 == Self.place)
        #expect(r.music.openedLocations.isEmpty, "nothing opened")
        #expect(await eventually { r.music.position > 60 }, "seeked to where the phone is")
        #expect(!r.music.shuffle)
        #expect(!r.companion.events.contains { $0.text.contains("Road Trip") }, "the playlist's name stays out of the log")
    }

    @Test func aShuffledPlaylistShufflesOnceTheSongPlays() async throws {
        let r = await rig(state: "paused")
        r.companion.remote = PlaylistRemote(.played(index: 59), music: r.music)
        var shuffled = Self.place
        shuffled.shuffled = true
        let id = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", playlist: shuffled,
                                                     issuedAt: Date()))
        await eventually { await r.relay.ack(for: id)?.accepted == true }
        #expect(await eventually { r.music.shuffle })
        #expect(await eventually { r.music.position > 60 })
    }

    // MARK: Library shuffle, the phone's station, new playlists, repeat (17 November 2026)

    @Test func theLibraryShuffledPlaysTheSongThenShuffles() async throws {
        let r = await rig(state: "paused")
        _ = r.music.run(.setShuffle(true))
        let remote = PlaylistRemote(.played(index: 3), music: r.music)
        r.companion.remote = remote
        let id = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", shuffledLibrary: true,
                                                     repeatMode: .all, issuedAt: Date()))
        await eventually { await r.relay.ack(for: id)?.accepted == true }
        #expect(await r.relay.ack(for: id)?.startedAtTheSong == true, "the library from the song: only that song counts")
        #expect(remote.library == ["1000017069"])
        #expect(r.music.openedLocations.isEmpty, "nothing opened")
        #expect(await eventually { r.music.position > 60 })
        #expect(await eventually { r.music.shuffle }, "shuffle on once the song plays")
        #expect(r.music.repeatMode == .all)
    }

    @Test func theLibraryShuffledWithoutTheSongIsTheSongItself() async throws {
        let r = await rig(state: "paused")
        let remote = PlaylistRemote(.notHere, music: r.music)
        r.companion.remote = remote
        let id = await r.relay.simulate(.playStation(seededBy: "1000017069", shuffledLibrary: true, issuedAt: Date()))
        await eventually { await r.relay.ack(for: id)?.accepted == true }
        #expect(await r.relay.ack(for: id)?.startedAtTheSong == true)
        #expect(await eventually { r.music.heard == ["Notquiteyet"] })
    }

    /// A station starts on a song of its own, so the song comes over instead.
    @Test func aSongFromAStationPlaysItself() async throws {
        let r = await rig(state: "paused")
        _ = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet",
                                                station: StationPlace(id: "ra.100004166", name: "Made-Up Radio"), issuedAt: Date()))
        #expect(await eventually { r.music.heard == ["Notquiteyet"] })
        #expect(!r.companion.events.contains { $0.text.contains("Made-Up") }, "the station's name stays out of the log")
        #expect(!r.music.openedLocations.contains { $0.contains("/station/") }, "not before the song has played")
    }

    /// The phone plays on until the Mac says it has the song: both were heard
    /// for up to 2 s while the Mac read Music's queue first.
    @Test func thePhoneHearsOfTheSongBeforeTheQueueIsRead() async throws {
        let r = await rig(state: "paused")
        r.music.volume = 64
        r.companion.remote = SlowQueue()
        let before = await states(r.relay).count
        _ = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", issuedAt: Date()))
        #expect(await eventually(within: 8) { r.companion.events.contains { $0.text.contains("the song itself") } })
        let heard = ContinuousClock.now
        #expect(await eventually { await self.states(r.relay).dropFirst(before).contains { $0.state == .playing && $0.track?.title == "Notquiteyet" } })
        #expect(ContinuousClock.now - heard < .milliseconds(400))
        let first = await states(r.relay).dropFirst(before).first { $0.state == .playing && $0.track?.title == "Notquiteyet" }
        #expect(first?.track?.catalogID == "1000017069", "known by its ID at once")
        #expect(first?.volume != 0, "the silence on the way is never told")
    }
    private struct SlowQueue: MusicRemoteReading {
        func queue(current track: MusicTrack?) async -> RemoteQueue? { try? await Task.sleep(for: .seconds(1)); return RemoteQueue(catalogID: nil, upNext: []) }
        func modesAvailable() async -> (shuffle: Bool?, repeating: Bool?) { (nil, nil) }
    }

    /// The song is there and its volume is coming back: a command just then
    /// waited for the start, and the start for the command, for good.
    @Test(arguments: [CommandKind.pause, .next, .playStation]) func aCommandAsTheSongLandsIsAnswered(_ kind: CommandKind) async throws {
        let r = await rig(state: "paused")
        r.music.takeOverVolumeUp(0.6)
        _ = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", issuedAt: Date()))
        #expect(await eventually(within: 6) { r.music.scripts.contains { if case .seek = $0 { true } else { false } } })
        try await Task.sleep(for: .milliseconds(1000))
        let command = kind == .playStation ? RemoteCommand.playStation(seededBy: "1000017069", position: 70, title: "Notquiteyet", issuedAt: Date())
            : RemoteCommand(kind: kind, issuedAt: Date())
        let id = await r.relay.simulate(command)
        #expect(await eventually(within: 5) { await r.relay.ack(for: id) != nil }, "answered")
        let after = await r.relay.simulate(RemoteCommand(kind: .pause, issuedAt: Date()))
        #expect(await eventually(within: 5) { await r.relay.ack(for: after) != nil }, "and so is the next")
    }

    // MARK: Called off by the phone (25 December 2026)

    private func handOver(_ station: StationPlace? = nil) -> RemoteCommand {
        .playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", station: station, issuedAt: Date())
    }
    private func started(_ r: Rig) -> Bool { r.companion.events.contains { $0.text.contains("the song itself") } }

    @Test func aHandOverCalledOffOnItsWayNeverPlays() async throws {
        let r = await rig(state: "paused")
        let asked = handOver()
        _ = await r.relay.simulate(asked)
        #expect(await eventually { await r.relay.ack(for: asked.id)?.canCallOff == true })
        #expect(await eventually { r.music.volume == 0 }, "on its way")
        let off = RemoteCommand.callOff(asked.id, issuedAt: Date())
        _ = await r.relay.simulate(off)
        #expect(await eventually { await r.relay.ack(for: off.id)?.accepted == true })
        #expect(r.music.playerState != "playing")
        #expect(await eventually { r.music.volume == 100 })
        try await Task.sleep(for: .milliseconds(800))
        #expect(r.music.playerState != "playing" && r.music.heard.isEmpty && !started(r))
    }

    /// Takes a jump, and makes it a moment later whatever it's told meanwhile.
    private struct LateRemote: MusicRemoteReading, MusicRemoteQueueing {
        let music: FakeMusic
        func queue(current track: MusicTrack?) async -> RemoteQueue? { nil }
        func modesAvailable() async -> (shuffle: Bool?, repeating: Bool?) { (nil, nil) }
        func playUpNext(at index: Int, title: String, catalogID: String?) async -> QueueEditOutcome {
            Task { try? await Task.sleep(for: .milliseconds(1_200)); for _ in 0...index { music.startNextSong() } }
            return .done
        }
        func clearUpNext() async -> QueueEditOutcome { .done }
    }

    /// The jump lands after the stop: real Music, called off at 3.5 s.
    @Test(arguments: [true, false]) func aSongMusicStartsLateIsStoppedUnheard(_ calledOff: Bool) async throws {
        let r = await rig(state: "paused")
        r.music.volume = 64
        r.companion.lateStartWait = .seconds(3)
        r.companion.remote = LateRemote(music: r.music)
        let asked = handOver()
        _ = await r.relay.simulate(asked)
        #expect(await eventually { r.music.volume == 0 && r.music.current.pid.hasPrefix("9") && r.music.playerState == "playing" })
        try await Task.sleep(for: .milliseconds(200))
        let off = calledOff ? RemoteCommand.callOff(asked.id, issuedAt: Date()) : RemoteCommand(kind: .pause, issuedAt: Date())
        _ = await r.relay.simulate(off)
        #expect(await eventually { await r.relay.ack(for: off.id)?.accepted == true })
        try await Task.sleep(for: .milliseconds(1_800))
        #expect(r.music.playerState != "playing" && r.music.heard.isEmpty, "\(r.music.heard)")
        #expect(await eventually { r.music.volume == 64 }, "and its volume comes back")
        #expect(await states(r.relay).last?.volume != 0, "the silence is never told")
    }

    /// Someone presses play just after: theirs plays, at the volume it had.
    @Test func aSongChosenRightAfterwardsPlaysAloud() async throws {
        let r = await starting()
        r.companion.lateStartWait = .seconds(5)
        let off = await r.relay.simulate(RemoteCommand(kind: .pause, issuedAt: Date()))
        #expect(await eventually { await r.relay.ack(for: off) != nil })
        #expect(r.music.volume == 0)
        let play = await r.relay.simulate(RemoteCommand(kind: .play, issuedAt: Date()))
        #expect(await eventually { await r.relay.ack(for: play)?.accepted == true })
        #expect(r.music.volume == 64)
        try await Task.sleep(for: .milliseconds(300))
        #expect(r.music.playerState == "playing")
    }

    /// Seeks sent meanwhile reached Music and slowed it to 12 s.
    @Test func aSeekWhileTheSongIsOnItsWayLeavesMusicAlone() async throws {
        let r = await rig(state: "paused")
        _ = await r.relay.simulate(handOver())
        #expect(await eventually { r.music.volume == 0 }, "on its way")
        let seek = RemoteCommand.seek(to: 7, issuedAt: Date())
        _ = await r.relay.simulate(seek)
        #expect(await eventually { await r.relay.ack(for: seek.id)?.error?.code == .commandFailed })
        #expect(await eventually(within: 6) { started(r) && r.music.position > 60 })
        let after = RemoteCommand.seek(to: 7, issuedAt: Date())
        _ = await r.relay.simulate(after)
        #expect(await eventually { await r.relay.ack(for: after.id)?.accepted == true })
    }

    @Test func aHandOverCalledOffTooLateIsPausedAndItsStationForgotten() async throws {
        let r = await rig(state: "paused")
        let asked = handOver(Self.station)
        _ = await r.relay.simulate(asked)
        #expect(await eventually(within: 6) { started(r) && r.music.playerState == "playing" })
        #expect(await r.relay.ack(for: asked.id)?.stationFollows == true)
        _ = await r.relay.simulate(.callOff(asked.id, issuedAt: Date()))
        #expect(await eventually { r.music.playerState == "paused" })
        r.music.position = 240.3
        r.music.state = "playing"
        try await Task.sleep(for: .seconds(1))
        #expect(stations(r).isEmpty)
    }

    @Test func callingOffAnotherHandOverTouchesNothing() async throws {
        let r = await rig(state: "paused")
        let asked = handOver()
        _ = await r.relay.simulate(asked)
        #expect(await eventually(within: 6) { started(r) })
        // A second phone's, or one from before.
        let other = RemoteCommand.callOff(UUID(), issuedAt: Date())
        _ = await r.relay.simulate(other)
        #expect(await eventually { await r.relay.ack(for: other.id)?.accepted == true })
        #expect(r.music.playerState == "playing")
        // Something else chosen since, by anyone.
        _ = await r.relay.simulate(RemoteCommand(kind: .next, issuedAt: Date()))
        #expect(await eventually { r.music.current.title != "Notquiteyet" })
        let late = RemoteCommand.callOff(asked.id, issuedAt: Date())
        _ = await r.relay.simulate(late)
        #expect(await eventually { await r.relay.ack(for: late.id)?.accepted == true })
        #expect(r.music.playerState == "playing", "newer playback is never stopped")
    }

    @Test func aPhoneThatCannotHearOfItKeepsTheMacSilentThenPaused() async throws {
        let r = await rig(state: "paused")
        var asked = handOver()
        asked.waitsFor = 15
        _ = await r.relay.simulate(asked)
        #expect(await eventually { r.music.volume == 0 })
        await r.relay.disconnect()
        #expect(await eventually(within: 6) { r.music.position > 60 })
        try await Task.sleep(for: .seconds(2))
        #expect(!started(r) && r.music.heard.isEmpty, "nobody hears it while the phone plays on")
        await r.relay.connect(hello: Hello(device: Self.device))
        #expect(await eventually { started(r) && r.music.volume == 100 && r.music.playerState == "playing" }, "back in time, so it goes ahead")
    }

    // MARK: The station, after its song (25 December 2026)

    private static let station = StationPlace(id: "ra.100004166", name: "Made-Up Radio")

    /// The song on its way over from a station, playing here.
    private func fromAStation(_ repeating: RepeatMode? = nil) async -> Rig {
        let r = await rig(state: "paused")
        var command = RemoteCommand.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", station: Self.station, issuedAt: Date())
        command.repeatMode = repeating
        _ = await r.relay.simulate(command)
        #expect(await eventually { r.companion.events.contains { $0.text.contains("the song itself") } })
        return r
    }
    private func stations(_ r: Rig) -> [String] { r.music.openedLocations.filter { $0.contains("/station/") } }

    @Test func theStationTakesOverWhenTheSongEnds() async throws {
        let r = await fromAStation()
        #expect(await eventually { r.companion.events.contains { $0.text.contains("station follows") } })
        r.music.position = 240.2
        #expect(await eventually(within: 8) { !stations(r).isEmpty })
        #expect(stations(r).count == 1 && stations(r)[0].hasSuffix("/station/ra.100004166"))
        #expect(!r.music.heard.contains("Low Tide"), "the album doesn't go on")
    }

    @Test func nextGoesToTheStationAndPreviousRestartsTheSong() async throws {
        let r = await fromAStation()
        let skips = r.music.commands.filter { $0 == .next }.count
        _ = await r.relay.simulate(RemoteCommand(kind: .previous, issuedAt: Date()))
        #expect(await eventually { r.music.position < 5 && r.music.current.title == "Notquiteyet" })
        #expect(stations(r).isEmpty)
        let id = await r.relay.simulate(RemoteCommand(kind: .next, issuedAt: Date()))
        #expect(await eventually { await r.relay.ack(for: id)?.accepted == true })
        #expect(stations(r).count == 1 && r.music.commands.filter { $0 == .next }.count == skips, "the station, not the album's next song")
    }

    @Test func aStationThatOpensWithTheSongGoesOnToItsNext() async throws {
        let r = await fromAStation()
        let skips = r.music.commands.filter { $0 == .next }.count
        r.music.stationRepeatsTheSong()
        r.music.position = 239.8
        #expect(await eventually(within: 8) { stations(r).count == 1 })
        #expect(await eventually(within: 4) { r.music.commands.filter { $0 == .next }.count == skips + 1 })
        #expect(r.music.current.title == "Low Tide", "once, and no further")
        try await Task.sleep(for: .seconds(1))
        #expect(r.music.commands.filter { $0 == .next }.count == skips + 1)
    }

    @Test func aSkipMusicDropsIsAskedAgain() async throws {
        let r = await fromAStation()
        let skips = r.music.commands.filter { $0 == .next }.count
        r.music.stationRepeatsTheSong()
        r.music.dropSkips(1)
        r.music.position = 239.8
        #expect(await eventually(within: 12) { r.music.current.title == "Low Tide" })
        #expect(r.music.commands.filter { $0 == .next }.count == skips + 2)
    }

    @Test func pausingKeepsTheStationForLater() async throws {
        let r = await fromAStation()
        _ = await r.relay.simulate(RemoteCommand(kind: .pause, issuedAt: Date()))
        #expect(await eventually { r.music.playerState == "paused" })
        r.music.position = 240.3
        try await Task.sleep(for: .seconds(1))
        #expect(stations(r).isEmpty, "nothing starts by itself while paused")
        _ = await r.relay.simulate(RemoteCommand(kind: .play, issuedAt: Date()))
        #expect(await eventually(within: 6) { stations(r).count == 1 })
    }

    @Test func somethingElseChosenHereForgetsTheStation() async throws {
        let r = await fromAStation()
        _ = r.music.run(.command(.stop))
        try await Task.sleep(for: .seconds(6))
        r.music.showFirst(FakeMusic.standardTracks)
        _ = r.music.run(.command(.play))
        #expect(await eventually { r.music.current.title == "Glasshouse Avenue" })
        _ = r.music.run(.seek(473))
        try await Task.sleep(for: .seconds(1))
        #expect(stations(r).isEmpty)
    }

    @Test func aSongOnRepeatHasNoStationAfterIt() async throws {
        let r = await fromAStation(.one)
        r.music.position = 240.2
        try await Task.sleep(for: .seconds(1))
        #expect(stations(r).isEmpty)
    }

    /// Every hand-over failed after live radio, until something else played.
    @Test func aSongStartsAfterLiveRadio() async throws {
        let r = await rig(state: "playing")
        r.music.playLiveRadio()
        _ = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", issuedAt: Date()))
        #expect(await eventually(within: 6) { r.music.playerState == "playing" && r.music.position > 60 })
        #expect(await eventually { r.music.heard.last == "Notquiteyet" })
        #expect(stations(r).allSatisfy { $0.hasSuffix("ra.1000017069") }, "the song's own, unheard")
        #expect(!r.music.heard.contains("Paper Orchard"))
    }

    @Test func aPlaylistThePhoneJustAddedIsWaitedForThenPlayed() async throws {
        let r = await rig(state: "paused")
        r.companion.libraryPoll = .milliseconds(20)
        let remote = PlaylistRemote(.played(index: 59), music: r.music, notHereFirst: 3)
        r.companion.remote = remote
        var added = Self.place
        added.addedToLibrary = true
        let id = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", playlist: added,
                                                     repeatMode: .one, issuedAt: Date()))
        await eventually { await r.relay.ack(for: id) != nil }
        #expect(await r.relay.ack(for: id)?.accepted == true, "answered at once; the wait goes on afterwards")
        #expect(await r.relay.ack(for: id)?.startedAtTheSong == nil, "nothing has started yet, so the phone's own checks decide")
        #expect(await eventually { remote.asked.count == 4 })
        #expect(await eventually { r.music.position > 60 }, "seeked to where the phone is once it plays")
        #expect(r.music.openedLocations.isEmpty, "nothing opened")
        #expect(r.music.repeatMode == .one)
    }

    @Test func aPlaylistThatNeverArrivesIsTheSongAndAnotherCommandEndsTheWait() async throws {
        let r = await rig(state: "paused")
        r.companion.libraryPoll = .milliseconds(20)
        r.companion.librarySyncWait = 0.3
        r.companion.remote = PlaylistRemote(.notHere, music: r.music)
        var added = Self.place
        added.addedToLibrary = true
        let late = await r.relay.simulate(.playStation(seededBy: "1000017069", playlist: added, issuedAt: Date()))
        await eventually { await r.relay.ack(for: late)?.accepted == true }
        #expect(await eventually { r.music.heard == ["Notquiteyet"] })

        let r2 = await rig(state: "paused")
        r2.companion.libraryPoll = .milliseconds(200)
        r2.companion.remote = PlaylistRemote(.notHere, music: r2.music)
        let waiting = await r2.relay.simulate(.playStation(seededBy: "1000017069", playlist: added, issuedAt: Date()))
        await eventually { await r2.relay.ack(for: waiting)?.accepted == true }
        let pause = await r2.relay.simulate(RemoteCommand(kind: .pause, issuedAt: Date()))
        await eventually { await r2.relay.ack(for: pause) != nil }
        try await Task.sleep(for: .milliseconds(500))
        #expect(r2.music.openedLocations.isEmpty, "the wait ended without a station")
    }

    @Test func theSongWhenTheMacHasNoSuchPlaylistOrCantPlayIt() async throws {
        for outcome in [PlaylistPlayOutcome.notHere, .failed("Music's remote protocol didn't answer")] {
            let r = await rig(state: "paused")
            let remote = PlaylistRemote(outcome, music: r.music)
            r.companion.remote = remote
            let id = await r.relay.simulate(.playStation(seededBy: "1000017069", position: 61, title: "Notquiteyet", playlist: Self.place,
                                                         issuedAt: Date()))
            await eventually { await r.relay.ack(for: id) != nil }
            #expect(await r.relay.ack(for: id)?.accepted == true)
            #expect(remote.asked.count == 1)
            #expect(await eventually { r.music.heard == ["Notquiteyet"] })
        }
    }

    @Test func theSongWhenNotConnectedToMusicOrThePlaceIsUnusable() async throws {
        let r = await rig(state: "paused")
        let id = await r.relay.simulate(.playStation(seededBy: "1000017069", playlist: Self.place, issuedAt: Date()))
        await eventually { await r.relay.ack(for: id)?.accepted == true }
        #expect(await eventually { r.music.heard == ["Notquiteyet"] })
        #expect(r.companion.events.contains { $0.text.contains("not connected to Music") })

        let remote = PlaylistRemote(.played(index: 0), music: r.music)
        r.companion.remote = remote
        let broken = PlaylistPlace(name: "Road Trip", count: 3, index: 7)
        let second = await r.relay.simulate(.playStation(seededBy: "1000017069", playlist: broken, issuedAt: Date()))
        await eventually { await r.relay.ack(for: second)?.accepted == true }
        #expect(remote.asked.isEmpty)
        #expect(await eventually { r.music.openedLocations.count == 2 })
    }

    @Test func aValueCommandWithoutItsValueIsInvalidAndNeverReachesMusic() async throws {
        let r = await rig()
        let before = r.music.scripts.count
        for command in [RemoteCommand(kind: .seek), RemoteCommand(kind: .setVolume), RemoteCommand(kind: .selectOutput, outputID: ""),
                        RemoteCommand(kind: .playStation), RemoteCommand(kind: .playStation, catalogID: "1/../2")] {
            let id = await r.relay.simulate(command)
            await eventually { await r.relay.ack(for: id) != nil }
            #expect(await r.relay.ack(for: id)?.error?.code == .invalidRequest)
        }
        #expect(r.music.scripts.count == before)
    }

    @Test func artworkIsIdentifiedRequestedAndUploaded() async throws {
        let r = await rig()
        let expectedID = ArtworkID.make(sourceBytes: r.music.current.artwork!)
        let state = try #require(await states(r.relay).last)
        #expect(state.track?.artworkID == expectedID)
        await eventually { await r.relay.uploads[expectedID] != nil }
        let descriptor = try #require(await r.relay.uploads[expectedID])
        #expect(descriptor.contentType == "image/jpeg")
        #expect(descriptor.width == 600)
        #expect(await r.relay.sent.contains(.artwork(descriptor)))
        #expect(r.companion.artwork?.artworkID == expectedID)
    }

    // MARK: Catalogue artwork, for tracks Music has none for

    private static let bareTrack = FakeMusic.Track(title: "Notquiteyet", artist: "Ivo Marsh", album: "Notquiteyet",
                                                   duration: 240.5, pid: "542CEB17C137B3A5", artwork: nil)

    @Test func catalogueArtworkFollowsInALaterStateAndIsServed() async throws {
        let catalogue = FakeCatalogue(.image(FakeMusic.png(side: 400)))
        let r = await rig(tracks: [Self.bareTrack], artworkLookup: catalogue)
        let first = try #require(await states(r.relay).first)
        #expect(first.track?.artworkID == nil, "the title isn't held up for the lookup")
        await eventually { await states(r.relay).last?.track?.artworkID != nil }
        let later = try #require(await states(r.relay).last)
        let expectedID = ArtworkID.make(sourceBytes: FakeMusic.png(side: 400))
        #expect(later.track?.artworkID == expectedID)
        #expect(later.revision > first.revision)
        #expect(await catalogue.queries == [CatalogQuery(title: "Notquiteyet", artist: "Ivo Marsh", album: "Notquiteyet", duration: 240.5)])
        await eventually { await r.relay.uploads[expectedID] != nil }
        #expect(await r.relay.uploads[expectedID]?.width == 400)
    }

    /// For the phone's Continue Listening status (16 November 2026).
    @Test func eachStateSaysWhetherTheMacIsConnectedToMusic() async throws {
        let r = await rig()
        #expect(await states(r.relay).last?.musicConnection == .notConnected)
        r.companion.remote = ConnectionRemote(forgotten: false)
        #expect(await eventually { await states(r.relay).last?.musicConnection == .connected })
        r.companion.remote = ConnectionRemote(forgotten: true)
        #expect(await eventually { await states(r.relay).last?.musicConnection == .forgotten })
        r.companion.remote = nil
        #expect(await eventually { await states(r.relay).last?.musicConnection == .notConnected })
    }

    /// Music's remote protocol whose repeat changes after the first read.
    private actor ChangingRemote: MusicRemoteReading {
        private(set) var reads = 0
        func queue(current track: MusicTrack?) async -> RemoteQueue? {
            reads += 1
            return RemoteQueue(catalogID: "1000017069", upNext: [QueuedTrack(catalogID: "1", title: "A", artist: "B", duration: 100)],
                               repeatMode: reads == 1 ? .off : .all)
        }
    }

    @Test func aRepeatChangePartWayThroughASongReachesThePhone() async throws {
        let remote = ChangingRemote()
        let r = await rig(remote: remote)
        r.companion.remoteRereadInterval = 0
        await eventually { await states(r.relay).last?.repeatMode == .off }
        #expect(await eventually { await states(r.relay).last?.repeatMode == .all }, "read again, and sent without a new song")
        #expect(await states(r.relay).last?.track?.title == (await states(r.relay).first { $0.repeatMode == .off })?.track?.title)
    }

    /// Music's remote protocol whose Up Next gains a song after the first
    /// read, as when one is added with Play Next. Shuffle, repeat and the
    /// source stay as they were.
    private actor GrowingQueueRemote: MusicRemoteReading {
        private(set) var reads = 0
        func queue(current track: MusicTrack?) async -> RemoteQueue? {
            reads += 1
            var upNext = [QueuedTrack(catalogID: "1", title: "Low Sun", artist: "Drift Hotel", duration: 214)]
            if reads > 1 { upNext.insert(QueuedTrack(catalogID: "2", title: "Small Hours", artist: "Fen Lights", duration: 252), at: 0) }
            return RemoteQueue(catalogID: "100000001", upNext: upNext, repeatMode: .off)
        }
    }

    /// Music's remote protocol answering slower than `remoteWait` the first
    /// time, for a song it has no catalogue ID for.
    private actor SlowQueueRemote: MusicRemoteReading {
        private(set) var reads = 0
        func queue(current track: MusicTrack?) async -> RemoteQueue? {
            reads += 1
            if reads == 1 { try? await Task.sleep(for: .milliseconds(700)) }
            return RemoteQueue(catalogID: nil, upNext: [QueuedTrack(catalogID: nil, title: "Low Sun", artist: "Drift Hotel", duration: 214)],
                               repeatMode: .off)
        }
    }

    /// A slow first read used to leave Up Next out until the next visible
    /// change, for a song without a catalogue ID (review, 5 December 2026).
    @Test func aSlowFirstReadStillSendsUpNextAtTheSameRevision() async throws {
        let r = await rig(remote: SlowQueueRemote())
        #expect(await eventually { await states(r.relay).last?.upNext?.count == 1 }, "the late read, sent")
        let sent = await states(r.relay)
        let filled = try #require(sent.last)
        let first = try #require(sent.first { $0.track?.id == filled.track?.id })
        #expect(first.upNext == nil, "the state went out before the read came back")
        #expect(filled.revision == first.revision)
        // More reads of Music: the queue (with its repeat setting) is no
        // change, as before Up Next was re-sent. No new revision, no push.
        r.companion.refresh()
        try? await Task.sleep(for: .milliseconds(200))
        r.companion.refresh()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(await states(r.relay).allSatisfy { $0.revision <= filled.revision })
    }

    /// For the phone's Up Next (5 December 2026): an edit to Up Next reaches
    /// the relay without a new revision, so it costs the phone no push.
    @Test func anUpNextEditReachesTheRelayAtTheSameRevision() async throws {
        let remote = GrowingQueueRemote()
        let r = await rig(remote: remote)
        r.companion.remoteRereadInterval = 0
        #expect(await eventually { await states(r.relay).last?.upNext?.count == 2 }, "read again, and sent")
        let sent = await states(r.relay)
        let after = try #require(sent.last)
        let before = try #require(sent.dropLast().last, "a state before the edit")
        #expect(before.upNext?.count == 1)
        #expect(after.revision == before.revision, "Up Next alone is no new revision")
        #expect(after.upNext?.first?.title == "Small Hours")
        #expect(after.track == before.track)
        #expect(after.state == before.state)
        #expect(r.companion.message?.upNext?.count == 2)
    }

    // MARK: The queue's controls (7 December 2026)

    /// Music's remote protocol with the queue's controls: shuffle and repeat
    /// as the fake Music has them, and a queue a clear empties.
    private actor QueueRemote: MusicRemoteReading, MusicRemoteQueueing {
        let music: FakeMusic
        var edit: QueueEditOutcome = .done
        /// Whether Music will change shuffle and repeat: false in Autoplay.
        var modes: (shuffle: Bool?, repeating: Bool?) = (nil, nil)
        private(set) var played: [String] = []
        private(set) var clears = 0
        private(set) var reads = 0
        init(music: FakeMusic) { self.music = music }
        func answer(_ edit: QueueEditOutcome) { self.edit = edit }
        func offer(shuffle: Bool?, repeating: Bool?) { modes = (shuffle, repeating) }
        /// How long Music takes to say, as when it has to be found again.
        var modesDelay: Duration = .zero
        func answerModes(after delay: Duration) { modesDelay = delay }
        func queue(current track: MusicTrack?) async -> RemoteQueue? {
            reads += 1
            let upNext = clears > 0 ? [] : [QueuedTrack(catalogID: "2", title: "Small Hours", artist: "Fen Lights", duration: 252)]
            return RemoteQueue(catalogID: "1", upNext: upNext, repeatMode: music.repeatMode, shuffled: music.shuffle, queueControls: true,
                               canShuffle: modes.shuffle, canRepeat: modes.repeating)
        }
        func modesAvailable() async -> (shuffle: Bool?, repeating: Bool?) {
            if modesDelay > .zero { try? await Task.sleep(for: modesDelay) }
            return modes
        }
        func playUpNext(at index: Int, title: String, catalogID: String?) async -> QueueEditOutcome {
            played.append("\(index) \(title) \(catalogID ?? "-")")
            if edit == .done { music.startNextSong() }
            return edit
        }
        func clearUpNext() async -> QueueEditOutcome {
            if edit == .done { clears += 1 }
            return edit
        }
    }

    private func ack(_ r: Rig, _ command: RemoteCommand) async -> CommandAck? {
        let id = await r.relay.simulate(command)
        await eventually { await r.relay.ack(for: id) != nil }
        return await r.relay.ack(for: id)
    }

    @Test func shuffleAndRepeatGoToMusicAndReachThePhoneAtOnce() async throws {
        let r = await rig()
        let remote = QueueRemote(music: r.music)
        r.companion.remote = remote
        #expect(await eventually { await states(r.relay).last?.queueControls == true })
        let before = try #require(await states(r.relay).last)
        #expect(before.shuffled == false)
        #expect(await ack(r, .setShuffle(true))?.accepted == true)
        #expect(r.music.shuffle)
        #expect(await eventually { await states(r.relay).last?.shuffled == true }, "Music's queue read again, not the last answer")
        #expect(try #require(await states(r.relay).last).revision > before.revision, "a new revision: the phone is told")
        #expect(await ack(r, .setRepeat(.one))?.accepted == true)
        #expect(r.music.repeatMode == .one)
        #expect(await eventually { await states(r.relay).last?.repeatMode == .one })
    }

    /// Music takes the change in Autoplay and does nothing (7 December
    /// 2026): the phone hears so at once, not 8 s later.
    @Test func shuffleAndRepeatMusicWontChangeAreRefused() async throws {
        let r = await rig()
        let remote = QueueRemote(music: r.music)
        await remote.offer(shuffle: false, repeating: false)
        r.companion.remote = remote
        #expect(await eventually { await states(r.relay).last?.canShuffle == false })
        #expect(await states(r.relay).last?.canRepeat == false)
        #expect(await ack(r, .setShuffle(true))?.error?.code == .unavailable)
        #expect(await ack(r, .setRepeat(.all))?.error?.code == .unavailable)
        #expect(!r.music.shuffle && r.music.repeatMode == .off, "Music isn't asked")
        await remote.offer(shuffle: true, repeating: nil)
        #expect(await ack(r, .setShuffle(true))?.accepted == true)
        #expect(await ack(r, .setRepeat(.all))?.accepted == true, "unknown: tried")
        #expect(r.music.shuffle && r.music.repeatMode == .all)
    }

    /// Finding Music again can take 3 s; the relay waits 1.2 s for the ack.
    @Test func aSlowAnswerFromMusicDoesntHoldTheAck() async throws {
        let r = await rig()
        let remote = QueueRemote(music: r.music)
        await remote.offer(shuffle: false, repeating: nil)
        r.companion.remote = remote
        #expect(await eventually { await states(r.relay).last?.canShuffle == false })
        await remote.answerModes(after: .seconds(3))
        let clock = ContinuousClock()
        var refused: CommandAck?
        let took = await clock.measure { refused = await ack(r, .setShuffle(true)) }
        #expect(refused?.error?.code == .unavailable, "the last state said so")
        #expect(took < .seconds(1))
        let repeated = await clock.measure { #expect(await ack(r, .setRepeat(.all))?.accepted == true, "unknown: tried") }
        #expect(repeated < .seconds(1))
        #expect(r.music.repeatMode == .all && !r.music.shuffle)
    }

    @Test func aSongTappedInUpNextPlays() async throws {
        let r = await rig()
        let remote = QueueRemote(music: r.music)
        r.companion.remote = remote
        await eventually { await states(r.relay).last?.queueControls == true }
        let title = r.music.current.title
        #expect(await ack(r, .playQueueItem(at: 0, title: "Small Hours", catalogID: "2"))?.accepted == true)
        #expect(await remote.played == ["0 Small Hours 2"])
        #expect(await eventually { await states(r.relay).last?.track?.title != title })
        #expect(r.companion.events.contains { $0.text.hasPrefix("command playQueueItem 0 → accepted") })
        #expect(!r.companion.events.contains { $0.text.contains("Small Hours") }, "the log has the place, never the title")
    }

    @Test func aSongGoneFromUpNextIsRefusedAsChanged() async throws {
        let r = await rig()
        let remote = QueueRemote(music: r.music)
        r.companion.remote = remote
        await remote.answer(.changed)
        let refused = try #require(await ack(r, .playQueueItem(at: 0, title: "Small Hours", catalogID: nil)))
        #expect(refused.error?.code == .queueChanged)
        await remote.answer(.failed("Music answered playnow with 403"))
        #expect(await ack(r, .clearUpNext())?.error?.code == .commandFailed)
    }

    @Test func clearEmptiesUpNextAndThePhoneHearsOfIt() async throws {
        let r = await rig()
        r.companion.remote = QueueRemote(music: r.music)
        #expect(await eventually { await states(r.relay).last?.upNext?.count == 1 })
        #expect(await ack(r, .clearUpNext())?.accepted == true)
        #expect(await eventually { await states(r.relay).last?.upNext == [] })
    }

    @Test func withoutMusicsRemoteProtocolTheQueueCommandsFail() async throws {
        let r = await rig()
        #expect(await ack(r, .clearUpNext())?.error?.code == .commandFailed)
        #expect(await ack(r, .playQueueItem(at: 0, title: "Small Hours", catalogID: nil))?.error?.code == .commandFailed)
        let invalid = RemoteCommand(kind: .playQueueItem, title: "Small Hours", queueIndex: 30)
        #expect(await ack(r, invalid)?.error?.code == .invalidRequest)
        #expect(await states(r.relay).last?.queueControls == nil, "no queue read: no controls")
    }

    private struct ConnectionRemote: MusicRemoteReading {
        let forgotten: Bool
        func queue(current track: MusicTrack?) async -> RemoteQueue? { nil }
        var isForgottenByMusic: Bool { get async { forgotten } }
    }

    /// Music's remote protocol, giving artwork (or none) after a delay.
    private actor ArtworkRemote: MusicRemoteReading {
        let image: Data?
        let delay: Duration
        private(set) var asked: [String] = []
        init(_ image: Data?, after delay: Duration = .zero) { self.image = image; self.delay = delay }
        func queue(current track: MusicTrack?) async -> RemoteQueue? { nil }
        func artwork(for track: MusicTrack) async -> Data? {
            asked.append(track.title)
            try? await Task.sleep(for: delay)
            return image
        }
    }

    @Test func musicsRemoteArtworkComesBeforeTheCatalogue() async throws {
        let catalogue = FakeCatalogue(.image(FakeMusic.png(side: 400)))
        let remote = ArtworkRemote(FakeMusic.png(side: 300))
        let r = await rig(tracks: [Self.bareTrack], artworkLookup: catalogue, remote: remote)
        let expectedID = ArtworkID.make(sourceBytes: FakeMusic.png(side: 300))
        await eventually { await states(r.relay).last?.track?.artworkID == expectedID }
        await eventually { await r.relay.uploads[expectedID] != nil }
        #expect(await r.relay.uploads[expectedID]?.width == 300)
        await r.companion.settle()
        #expect(await catalogue.queries.isEmpty)
        #expect(await remote.asked == ["Notquiteyet"])
    }

    @Test func slowRemoteArtworkFollowsInALaterState() async throws {
        let catalogue = FakeCatalogue(.image(FakeMusic.png(side: 400)))
        let remote = ArtworkRemote(FakeMusic.png(side: 300), after: .milliseconds(800))
        let r = await rig(tracks: [Self.bareTrack], artworkLookup: catalogue, remote: remote)
        let first = try #require(await states(r.relay).first)
        #expect(first.track?.artworkID == nil, "the title isn't held up for Music's artwork")
        let expectedID = ArtworkID.make(sourceBytes: FakeMusic.png(side: 300))
        await eventually { await states(r.relay).last?.track?.artworkID == expectedID }
        #expect(await catalogue.queries.isEmpty, "a slow answer isn't taken as none")
        #expect(await remote.asked.count == 1)
    }

    @Test func noRemoteArtworkFallsBackToTheCatalogue() async throws {
        let catalogue = FakeCatalogue(.image(FakeMusic.png(side: 400)))
        let remote = ArtworkRemote(nil)
        let r = await rig(tracks: [Self.bareTrack], artworkLookup: catalogue, remote: remote)
        await eventually { await states(r.relay).last?.track?.artworkID == ArtworkID.make(sourceBytes: FakeMusic.png(side: 400)) }
        r.music.position = 120
        r.companion.refresh()
        await eventually { await states(r.relay).last.map { abs($0.elapsedTime - 120) < 1 } ?? false }
        #expect(await remote.asked.count == 1, "a miss isn't asked again on every read")
        #expect(await catalogue.queries.count == 1)
    }

    @Test func catalogueIsAskedOncePerTrack() async throws {
        let catalogue = FakeCatalogue(.image(FakeMusic.png(side: 400)))
        let r = await rig(tracks: [Self.bareTrack], artworkLookup: catalogue)
        await eventually { await states(r.relay).last?.track?.artworkID != nil }
        r.music.position = 120
        r.companion.refresh()
        await eventually { await states(r.relay).last.map { abs($0.elapsedTime - 120) < 1 } ?? false }
        #expect(await states(r.relay).last?.track?.artworkID != nil)
        #expect(await catalogue.queries.count == 1)
    }

    @Test func musicsOwnArtworkMeansNoLookup() async throws {
        let catalogue = FakeCatalogue(.image(FakeMusic.png(side: 400)))
        let r = await rig(artworkLookup: catalogue)
        let state = try #require(await states(r.relay).last)
        #expect(state.track?.artworkID == ArtworkID.make(sourceBytes: r.music.current.artwork!))
        await r.companion.settle()
        #expect(await catalogue.queries.isEmpty)
    }

    @Test func noCatalogueMatchLeavesTheTrackWithoutArtwork() async throws {
        let catalogue = FakeCatalogue(.noMatch)
        let r = await rig(tracks: [Self.bareTrack], artworkLookup: catalogue)
        await eventually { r.companion.events.contains { $0.text.hasPrefix("no catalogue artwork matches") } }
        await r.companion.settle()
        #expect(await states(r.relay).allSatisfy { $0.track?.artworkID == nil })
    }

    @Test func aFailedLookupIsNotRetriedOnEveryRead() async throws {
        let catalogue = FakeCatalogue(.failure)
        let r = await rig(tracks: [Self.bareTrack], artworkLookup: catalogue)
        await eventually { r.companion.events.contains { $0.text.hasPrefix("catalogue artwork lookup failed") } }
        r.music.position = 60
        r.companion.refresh()
        await eventually { await states(r.relay).last.map { abs($0.elapsedTime - 60) < 1 } ?? false }
        #expect(await catalogue.queries.count == 1)
    }

    // MARK: Artwork across skips

    private func skip(_ r: Rig) async {
        let id = await r.relay.simulateCommand(.next)
        await eventually { await r.relay.ack(for: id) != nil }
    }

    /// An autoplay queue: Music gives every song the same persistent ID.
    @Test func songsSharingAPersistentIDGetTheirOwnArtwork() async throws {
        let a = FakeMusic.Track(title: "Larch Wood Summer", artist: "Kestrel Row", album: "Kestrel Row", duration: 200, pid: "3C97D19625454E5C", artwork: FakeMusic.png(side: 800))
        let b = FakeMusic.Track(title: "Paper Orchard", artist: "The Weatherboards", album: "Paper Orchard", duration: 214, pid: "3C97D19625454E5C", artwork: FakeMusic.png(side: 300))
        let r = await rig(tracks: [a, b])
        let first = try #require(await states(r.relay).last)
        await skip(r)
        await eventually { await states(r.relay).last?.track?.title == "Paper Orchard" }
        let second = try #require(await states(r.relay).last)
        #expect(second.track?.id != first.track?.id)
        #expect(second.track?.artworkID == ArtworkID.make(sourceBytes: FakeMusic.png(side: 300)))
    }

    @Test func theCatalogueIsAskedForEachSongEvenWithASharedPersistentID() async throws {
        let a = FakeMusic.Track(title: "Far Pier", artist: "Tobin Ashe", album: "The Kindest Rooms", duration: 201, pid: "3C97D19625454E5C", artwork: nil)
        let b = FakeMusic.Track(title: "Wait at the Gate", artist: "Wenna", album: "Wenna", duration: 188, pid: "3C97D19625454E5C", artwork: nil)
        let catalogue = FakeCatalogue(.image(FakeMusic.png(side: 400)))
        let r = await rig(tracks: [a, b], artworkLookup: catalogue)
        await eventually { await catalogue.queries.count == 1 }
        await skip(r)
        await eventually { await catalogue.queries.count == 2 }
        #expect(await catalogue.queries.map(\.title) == ["Far Pier", "Wait at the Gate"])
    }

    @Test func thePreviousSongsArtworkRightAfterASkipIsReadAgain() async throws {
        let a = FakeMusic.Track(title: "Glasshouse Avenue", artist: "The Marram Grass", album: "The Marram Grass", duration: 473, pid: "542CEB17C137B39E", artwork: FakeMusic.png(side: 800))
        let c = FakeMusic.Track(title: "Paper Orchard", artist: "The Weatherboards", album: "Paper Orchard", duration: 214, pid: "542CEB17C137B3AC", artwork: FakeMusic.png(side: 300))
        let r = await rig(tracks: [a, c])
        r.music.returnPreviousArtworkAfterSkip(reads: 1)
        await skip(r)
        await eventually { r.companion.events.contains { $0.text.hasPrefix("artwork matches the previous track's") } }
        let right = ArtworkID.make(sourceBytes: FakeMusic.png(side: 300)), wrong = ArtworkID.make(sourceBytes: FakeMusic.png(side: 800))
        #expect(await states(r.relay).last?.track?.artworkID != wrong)
        r.companion.refresh()
        await eventually { await states(r.relay).last?.track?.artworkID == right }
        #expect(await states(r.relay).filter { $0.track?.title == "Paper Orchard" }.allSatisfy { $0.track?.artworkID != wrong })
    }

    /// Seen on 11 Nov 2026: Music went on returning the previous song's image.
    @Test func artworkThatStaysThePreviousSongsFallsBackToTheCatalogue() async throws {
        final class Clock: @unchecked Sendable { var date = Date() }
        let clock = Clock()
        let a = FakeMusic.Track(title: "Lamp Oil", artist: "Made-Up Band", album: "Lamp Oil", duration: 230, pid: "3C97D19625454E5C", artwork: FakeMusic.png(side: 800))
        let c = FakeMusic.Track(title: "Bright Spell", artist: "Hollis Grey", album: "Bright Spell", duration: 190, pid: "3C97D19625454E5C", artwork: FakeMusic.png(side: 300))
        let catalogue = FakeCatalogue(.image(FakeMusic.png(side: 400)))
        let r = await rig(now: { clock.date }, tracks: [a, c], artworkLookup: catalogue)
        r.music.returnPreviousArtworkAfterSkip(reads: 1000)
        await skip(r)
        await eventually { r.companion.events.contains { $0.text.hasPrefix("artwork matches the previous track's") } }
        clock.date = clock.date.addingTimeInterval(Companion.staleArtworkWindow + 1)
        r.companion.refresh()
        let fromCatalogue = ArtworkID.make(sourceBytes: FakeMusic.png(side: 400))
        await eventually { await states(r.relay).last?.track?.artworkID == fromCatalogue }
        #expect(await catalogue.queries.map(\.title) == ["Bright Spell"])
        #expect(await states(r.relay).filter { $0.track?.title == "Bright Spell" }.allSatisfy { $0.track?.artworkID != ArtworkID.make(sourceBytes: FakeMusic.png(side: 800)) })
    }

    /// Music can report the previous track's image, then none, right after a
    /// skip; its artwork is read only once the track has settled.
    @Test func musicsArtworkIsReadOnlyOnceTheTrackHasSettled() async throws {
        let a = FakeMusic.Track(title: "Wonderin Bout Rain", artist: "Otto Fairweather", album: "harbour GREEN", duration: 200, pid: "3C97D19625454E5C", artwork: FakeMusic.png(side: 800))
        let b = FakeMusic.Track(title: "All That I've Been Keeping", artist: "Tamarisk", album: "Tamarisk", duration: 210, pid: "3C97D19625454E5C", artwork: FakeMusic.png(side: 300))
        let r = await rig(tracks: [a, b])
        r.companion.artworkSettle = 0.5
        let reads = r.music.scripts.filter { if case .artwork = $0 { true } else { false } }.count
        await skip(r)
        await eventually { await states(r.relay).last?.track?.title == "All That I've Been Keeping" }
        #expect(await states(r.relay).last?.track?.artworkID == nil, "too soon after the skip")
        #expect(r.music.scripts.filter { if case .artwork = $0 { true } else { false } }.count == reads)
        await eventually { await states(r.relay).last?.track?.artworkID == ArtworkID.make(sourceBytes: FakeMusic.png(side: 300)) }
    }

    @Test func artworkSharedWithinAnAlbumIsKeptAtOnce() async throws {
        let art = FakeMusic.png(side: 500)
        let a = FakeMusic.Track(title: "Shingle Path", artist: "The Weatherboards", album: "Paper Orchard", duration: 200, pid: "542CEB17C137B3B1", artwork: art)
        let b = FakeMusic.Track(title: "Paper Orchard", artist: "The Weatherboards", album: "Paper Orchard", duration: 214, pid: "542CEB17C137B3B2", artwork: art)
        let r = await rig(tracks: [a, b])
        await skip(r)
        await eventually { await states(r.relay).last?.track?.title == "Paper Orchard" }
        #expect(await states(r.relay).last?.track?.artworkID == ArtworkID.make(sourceBytes: art))
        #expect(!r.companion.events.contains { $0.text.hasPrefix("artwork matches the previous track's") })
    }

    /// The next song from the same album shows the album's artwork with its
    /// title, before Music's own can be trusted.
    @Test func theNextSongFromTheSameAlbumGetsItsArtworkAtOnce() async throws {
        let art = FakeMusic.png(side: 500)
        let a = FakeMusic.Track(title: "Shingle Path", artist: "The Weatherboards", album: "Paper Orchard", duration: 200, pid: "542CEB17C137B3B1", artwork: art)
        let b = FakeMusic.Track(title: "Paper Orchard", artist: "The Weatherboards", album: "Paper Orchard", duration: 214, pid: "542CEB17C137B3B2", artwork: art)
        let r = await rig(tracks: [a, b])
        r.companion.artworkSettle = 0.5
        let reads = r.music.scripts.filter { if case .artwork = $0 { true } else { false } }.count
        await skip(r)
        await eventually { await states(r.relay).contains { $0.track?.title == "Paper Orchard" } }
        let first = try #require(await states(r.relay).first { $0.track?.title == "Paper Orchard" })
        #expect(first.track?.artworkID == ArtworkID.make(sourceBytes: art))
        #expect(r.music.scripts.filter { if case .artwork = $0 { true } else { false } }.count == reads, "Music not asked yet")
    }

    /// The stand-in is replaced once Music's own artwork can be read.
    @Test func aSameAlbumStandInGivesWayToTheSongsOwnArtwork() async throws {
        let a = FakeMusic.Track(title: "Shingle Path", artist: "The Weatherboards", album: "Paper Orchard", duration: 200, pid: "542CEB17C137B3B1", artwork: FakeMusic.png(side: 500))
        let b = FakeMusic.Track(title: "Paper Orchard", artist: "The Weatherboards", album: "Paper Orchard", duration: 214, pid: "542CEB17C137B3B2", artwork: FakeMusic.png(side: 300))
        let r = await rig(tracks: [a, b])
        r.companion.artworkSettle = 0.3
        await skip(r)
        await eventually { await states(r.relay).last?.track?.artworkID == ArtworkID.make(sourceBytes: FakeMusic.png(side: 300)) }
        let first = try #require(await states(r.relay).first { $0.track?.title == "Paper Orchard" })
        #expect(first.track?.artworkID == ArtworkID.make(sourceBytes: FakeMusic.png(side: 500)))
    }

    /// Same album name, another artist: not the same album, so no stand-in.
    @Test func anAlbumOfTheSameNameByAnotherArtistWaitsForMusic() async throws {
        let a = FakeMusic.Track(title: "Fieldfare", artist: "Rowan Ashby", album: "Greatest Hits", duration: 200, pid: "542CEB17C137B3C1", artwork: FakeMusic.png(side: 500))
        let b = FakeMusic.Track(title: "Pier Head Waltz", artist: "The Lido Set", album: "Greatest Hits", duration: 230, pid: "542CEB17C137B3C2", artwork: FakeMusic.png(side: 300))
        let r = await rig(tracks: [a, b])
        r.companion.artworkSettle = 0.5
        await skip(r)
        await eventually { await states(r.relay).contains { $0.track?.title == "Pier Head Waltz" } }
        let first = try #require(await states(r.relay).first { $0.track?.title == "Pier Head Waltz" })
        #expect(first.track?.artworkID == nil)
        await eventually { await states(r.relay).last?.track?.artworkID == ArtworkID.make(sourceBytes: FakeMusic.png(side: 300)) }
    }

    /// Music handing out the previous song's image is asked again soon, not on
    /// the next poll (which these tests put an hour away).
    @Test func thePreviousSongsArtworkIsReadAgainWithoutWaitingForAPoll() async throws {
        let a = FakeMusic.Track(title: "Glasshouse Avenue", artist: "The Marram Grass", album: "The Marram Grass", duration: 473, pid: "542CEB17C137B39E", artwork: FakeMusic.png(side: 800))
        let c = FakeMusic.Track(title: "Paper Orchard", artist: "The Weatherboards", album: "Paper Orchard", duration: 214, pid: "542CEB17C137B3AC", artwork: FakeMusic.png(side: 300))
        let r = await rig(tracks: [a, c])
        r.music.returnPreviousArtworkAfterSkip(reads: 1)
        let skipped = ContinuousClock.now
        await skip(r)
        await eventually { await states(r.relay).last?.track?.artworkID == ArtworkID.make(sourceBytes: FakeMusic.png(side: 300)) }
        #expect(ContinuousClock.now - skipped < .milliseconds(1500), "about half a second, not a poll later")
        #expect(r.companion.events.contains { $0.text.hasPrefix("artwork matches the previous track's") })
    }

    @Test func albumKeyUsesTheAlbumArtistWhenThereIsOne() {
        let feat = MusicTrack(title: "a", artist: "X feat. Y", album: "Album", albumArtist: "X", duration: 1)
        let plain = MusicTrack(title: "b", artist: "X", album: "Album", albumArtist: "", duration: 1)
        #expect(Companion.albumKey(feat) == Companion.albumKey(plain))
        #expect(Companion.albumKey(MusicTrack(title: "c", artist: "X", album: "", duration: 1)) == nil)
    }

    /// The phone's extension gets about a second after an update to fetch the
    /// image; the relay must already have it.
    @Test func artworkIsUploadedBeforeTheStateThatNamesIt() async throws {
        let r = await rig()
        let id = ArtworkID.make(sourceBytes: r.music.current.artwork!)
        await eventually { await r.relay.uploads[id] != nil }
        let timeline = await r.relay.timeline
        let upload = try #require(timeline.firstIndex(of: "upload \(id)"))
        let state = try #require(timeline.firstIndex(of: "state \(id)"))
        #expect(upload < state)
        #expect(!(await r.relay.sent).contains { if case .error = $0 { true } else { false } })
        #expect(timeline.filter { $0 == "upload \(id)" }.count == 1, "sent once, not again when the relay would ask")
    }

    @Test func waitAtMostGivesUpButLetsTheWorkFinish() async {
        let slow = await Companion.waitAtMost(.milliseconds(50)) { () -> Int in
            try? await Task.sleep(for: .milliseconds(500))
            return 1
        }
        #expect(slow == nil)
        #expect(await Companion.waitAtMost(.seconds(1)) { 7 } == 7)
    }

    @Test func unknownArtworkRequestGetsAnError() async {
        let r = await rig()
        await r.relay.simulate(.artworkRequest(artworkID: String(repeating: "0", count: 64)))
        await eventually { await r.relay.sent.contains { if case .error(let e) = $0 { e.code == .artworkUnavailable } else { false } } }
    }

    @Test func reconnectResendsTheSameState() async throws {
        let r = await rig()
        let before = try #require(await states(r.relay).last)
        await r.relay.simulateDrop(retryAt: Date())
        await r.relay.connect(hello: Hello(device: Self.device))
        await eventually { await states(r.relay).count >= 2 }
        let resent = try #require(await states(r.relay).last)
        #expect(resent == before)
    }

    @Test func quittingSaysGoodbye() async {
        let r = await rig()
        await r.companion.stop()
        #expect(await r.relay.sent.last == .goodbye(reason: "app_quit"))
    }

    @Test func revisionsKeepRisingAcrossARestartEvenIfTheClockGoesBack() async throws {
        let defaults = UserDefaults(suiteName: "CompanionTests-\(UUID().uuidString)")!
        let first = await rig(defaults: defaults)
        let last = try #require(await states(first.relay).last).revision
        await first.companion.stop()
        let second = await rig(defaults: defaults, now: { Date(timeIntervalSince1970: 0) })
        let next = try #require(await states(second.relay).last).revision
        #expect(next > last)
        await second.companion.stop()
    }

    @Test func menuControlsUseTheSamePath() async throws {
        let r = await rig()
        r.companion.perform(.playPause)
        await eventually { await states(r.relay).last?.state == .paused }
        #expect(r.music.commands == [.playPause])
        #expect(r.companion.lastAck == nil)   // no ack for a local command
    }
}

extension CompanionTests {
    /// Found against real Music: a read from before a command, applied after it.
    @Test func olderReadArrivingLateIsDropped() async throws {
        let r = await rig()
        let latest = try #require(await states(r.relay).last)
        let stale = MusicSnapshot(state: .paused, position: 1, capturedAt: latest.capturedAt.addingTimeInterval(-1),
                                  track: MusicTrack(title: "Old", artist: "A", album: "B", duration: 100, persistentID: "OLD"))
        r.companion.monitor.onSnapshot?(stale, .notification)
        await r.companion.settle()
        #expect(await states(r.relay).last == latest)
        #expect(r.companion.snapshot?.track?.title == "Glasshouse Avenue")
    }
}

extension CompanionTests {
    /// Seen live: after a relaunch Music is stopped with nothing loaded, and
    /// takes "next track" as a success that does nothing.
    @Test func skipWithNothingLoadedIsRefused() async throws {
        let r = await rig()
        r.music.running = false
        r.companion.refresh()
        await eventually { await states(r.relay).last?.state == .notRunning }
        r.music.running = true
        r.music.state = "stopped"   // relaunched, nothing loaded
        let id = await r.relay.simulateCommand(.next)
        await eventually { await r.relay.ack(for: id) != nil }
        #expect(await r.relay.ack(for: id)?.error?.code == .noCurrentTrack)
        #expect(r.music.commands.isEmpty)
        #expect(await states(r.relay).last?.state == .stopped)
    }
}

extension CompanionTests {
    /// Unpaired from the phone, or the relay was reset: the owner re-registers.
    @Test func aRejectedCredentialIsReportedOnce() async throws {
        let r = await rig()
        var calls = 0
        r.companion.onCredentialsRejected = { calls += 1 }
        await r.relay.simulateStatus(.failed(ProtocolError(.pairingRevoked)))
        await eventually { calls == 1 }
        await r.relay.simulateStatus(.reconnecting(at: Date(), after: ProtocolError(.notConnected)))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(calls == 1)
        #expect(r.companion.pairedPhone == nil)
    }
}
