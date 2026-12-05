import Foundation
import Testing
import StandByProtocol
@testable import CompanionCore

// Listening (5 December 2026): the tracker, the queue and the submitter.
// Songs are the demo's invented ones (MockLibrary), with lengths to suit
// each case, as everywhere in this public repository.

private let fourMinutes = ListenTrack(trackID: "A1", title: "Small Hours", artist: "Fen Lights", album: "Lit Windows", duration: 240)
private let tenMinutes = ListenTrack(trackID: "B2", title: "Tidewater", artist: "Brennan & Hale", album: "Estuary", duration: 600)
private let interlude = ListenTrack(trackID: "C3", title: "Ticket Hall", artist: "Polly Atlas", album: "Concourse", duration: 28)
private let stream = ListenTrack(trackID: "D4", title: "Allotment", artist: "The Small Holdings", album: "Seed Catalogue", duration: 0)

private func at(_ t: Double) -> Date { Date(timeIntervalSince1970: 1_000_000 + t) }

/// Plays `track` from `from` to `to` seconds, read every `every` seconds of
/// real time, starting at real time `start`. Returns every event.
private func playThrough(_ tracker: inout ListenTracker, _ track: ListenTrack, from: Double = 0, to: Double,
                         start: Double = 0, every: Double = 2) -> [ListenTracker.Event] {
    var events: [ListenTracker.Event] = []
    var position = from
    var clock = start
    while position <= to {
        events += tracker.observe(.init(at: at(clock), state: .playing, position: position, track: track))
        position += every
        clock += every
    }
    return events
}

private func listens(_ events: [ListenTracker.Event]) -> [Listen] {
    events.compactMap { if case .listened(let listen) = $0 { listen } else { nil } }
}

private func nowPlayings(_ events: [ListenTracker.Event]) -> Int {
    events.filter { if case .nowPlaying = $0 { true } else { false } }.count
}

@Suite struct ListenRuleTests {
    @Test func halfTheSongOrFourMinutes() {
        let rule = ListenRule.standard
        #expect(rule.threshold(forDuration: 240) == 120)
        #expect(rule.threshold(forDuration: 600) == 240)
        #expect(rule.threshold(forDuration: 31) == 15.5)
    }

    @Test func thirtySecondsOrLessNeverCounts() {
        #expect(ListenRule.standard.threshold(forDuration: 30) == nil)
        #expect(ListenRule.standard.threshold(forDuration: 12) == nil)
    }

    @Test func anUnknownLengthNeedsFourMinutes() {
        #expect(ListenRule.standard.threshold(forDuration: 0) == 240)
    }
}

@Suite struct ListenTrackerTests {
    @Test func aSongPlayedThroughCountsOnceAtHalfway() throws {
        var tracker = ListenTracker()
        let events = playThrough(&tracker, fourMinutes, to: 240)
        let counted = listens(events)
        try #require(counted.count == 1)
        #expect(counted[0].track == fourMinutes)
        #expect(counted[0].startedAt == at(0))
        #expect(counted[0].heard >= 120 && counted[0].heard < 123)
        #expect(nowPlayings(events) == 1)
        #expect(events.first == .nowPlaying(fourMinutes))
    }

    @Test func aLongSongCountsAtFourMinutes() throws {
        var tracker = ListenTracker()
        let counted = listens(playThrough(&tracker, tenMinutes, to: 600))
        try #require(counted.count == 1)
        #expect(counted[0].heard >= 240 && counted[0].heard < 243)
    }

    @Test func aSkipBeforeHalfwayDoesntCount() {
        var tracker = ListenTracker()
        var events = playThrough(&tracker, fourMinutes, to: 100)
        events += playThrough(&tracker, tenMinutes, to: 30, start: 102)
        #expect(listens(events).isEmpty)
        #expect(nowPlayings(events) == 2)
    }

    @Test func aSkipAfterHalfwayStillCounts() {
        var tracker = ListenTracker()
        var events = playThrough(&tracker, fourMinutes, to: 130)
        events += playThrough(&tracker, tenMinutes, to: 30, start: 132)
        #expect(listens(events).map(\.track) == [fourMinutes])
    }

    @Test func aPauseCountsNothing() {
        var tracker = ListenTracker()
        var events = playThrough(&tracker, fourMinutes, to: 100)
        // Paused at 100 for ten minutes.
        events += tracker.observe(.init(at: at(102), state: .paused, position: 100, track: fourMinutes))
        events += tracker.observe(.init(at: at(700), state: .paused, position: 100, track: fourMinutes))
        #expect(listens(events).isEmpty)
        #expect((tracker.play?.heard ?? 0) < 103)
        // Resuming says playing now again, and counts from there.
        let resumed = playThrough(&tracker, fourMinutes, from: 100, to: 130, start: 702)
        #expect(nowPlayings(resumed) == 1)
        #expect(listens(resumed).count == 1)
    }

    @Test func aSeekForwardCountsOnlyTheTimeItTook() {
        var tracker = ListenTracker()
        var events = playThrough(&tracker, fourMinutes, to: 10)
        // Dragged to 200 s between two reads 2 s apart.
        events += tracker.observe(.init(at: at(12), state: .playing, position: 200, track: fourMinutes))
        #expect(listens(events).isEmpty)
        #expect((tracker.play?.heard ?? 0) < 15)
        // The rest of the song, 40 s, still isn't half of it.
        events += playThrough(&tracker, fourMinutes, from: 202, to: 240, start: 14)
        #expect(listens(events).isEmpty)
    }

    @Test func aSeekBackKeepsCountingTheSamePlay() {
        var tracker = ListenTracker()
        var events = playThrough(&tracker, fourMinutes, to: 80)
        // Back to 40 s: not the start, so the same play.
        events += playThrough(&tracker, fourMinutes, from: 40, to: 90, start: 82)
        let counted = listens(events)
        #expect(counted.count == 1)
        #expect(counted.first?.startedAt == at(0))
    }

    @Test func playingACountedSongAgainIsASecondListen() {
        var tracker = ListenTracker()
        var events = playThrough(&tracker, fourMinutes, to: 150)
        // Back to the start, as Previous does.
        events += playThrough(&tracker, fourMinutes, from: 0, to: 150, start: 152)
        let counted = listens(events)
        #expect(counted.count == 2)
        #expect(counted.map(\.startedAt) == [at(0), at(152)])
        #expect(Set(counted.map(\.id)).count == 2)
    }

    @Test func goingBackToTheStartBeforeItCountedIsTheSamePlay() {
        var tracker = ListenTracker()
        var events = playThrough(&tracker, fourMinutes, to: 60)
        events += playThrough(&tracker, fourMinutes, from: 0, to: 70, start: 62)
        let counted = listens(events)
        #expect(counted.count == 1, "60 s and then 62 s more: one play, heard over half")
        #expect(counted.first?.startedAt == at(0))
    }

    @Test func repeatOneCountsEachTime() {
        var tracker = ListenTracker()
        var events: [ListenTracker.Event] = []
        for loop in 0..<3 {
            events += playThrough(&tracker, fourMinutes, to: 238, start: Double(loop) * 240)
        }
        #expect(listens(events).count == 3)
    }

    @Test func shortSongsNeverCountAndStreamsNeedFourMinutes() {
        var tracker = ListenTracker()
        var events = playThrough(&tracker, interlude, to: 28)
        #expect(listens(events).isEmpty)
        events = playThrough(&tracker, stream, from: 0, to: 230, start: 30)
        #expect(listens(events).isEmpty)
        events = playThrough(&tracker, stream, from: 232, to: 250, start: 262)
        #expect(listens(events).count == 1)
    }

    @Test func aSongWithoutTitleOrArtistIsNeverSent() {
        var tracker = ListenTracker()
        let nameless = ListenTrack(trackID: "E5", title: " ", artist: "Fen Lights", album: "", duration: 200)
        let events = playThrough(&tracker, nameless, to: 200)
        #expect(events.isEmpty)
    }

    @Test func aMacThatSleptCountsOnlyWhatMusicPlayed() {
        var tracker = ListenTracker()
        var events = playThrough(&tracker, tenMinutes, to: 60)
        // The lid closed while playing; Music stopped. An hour later the
        // first read shows the song only 3 s on.
        events += tracker.observe(.init(at: at(3662), state: .paused, position: 63, track: tenMinutes))
        #expect(listens(events).isEmpty)
        #expect((tracker.play?.heard ?? 0) <= 63)
    }

    @Test func aFailedReadNeitherEndsNorAdvancesThePlay() {
        var tracker = ListenTracker()
        _ = playThrough(&tracker, fourMinutes, to: 50)
        let before = tracker.play
        #expect(tracker.observe(.init(at: at(52), state: .error, position: 0, track: nil)).isEmpty)
        #expect(tracker.play == before)
        let events = playThrough(&tracker, fourMinutes, from: 54, to: 130, start: 54)
        #expect(listens(events).count == 1)
        #expect(listens(events).first?.startedAt == at(0))
    }

    @Test func stoppingThenPlayingAgainCountsNoGap() {
        var tracker = ListenTracker()
        _ = playThrough(&tracker, fourMinutes, to: 50)
        let heard = tracker.play?.heard
        _ = tracker.observe(.init(at: at(52), state: .stopped, position: 0, track: nil))
        // Started again much further in: the stop's 448 s aren't counted.
        let events = tracker.observe(.init(at: at(500), state: .playing, position: 200, track: fourMinutes))
        #expect(tracker.play?.heard == heard)
        #expect(events == [.nowPlaying(fourMinutes)])
    }

    @Test func aClockGoingBackCountsNothingNegative() {
        var tracker = ListenTracker()
        _ = playThrough(&tracker, fourMinutes, to: 50, start: 100)
        let heard = tracker.play?.heard ?? 0
        _ = tracker.observe(.init(at: at(90), state: .playing, position: 52, track: fourMinutes))
        #expect((tracker.play?.heard ?? 0) >= heard)
        #expect((tracker.play?.heard ?? 0) <= heard + 0.001)
    }

    @Test func aRelaunchCarriesOnWithoutCountingTwice() throws {
        var first = ListenTracker()
        var events = playThrough(&first, fourMinutes, to: 100)
        let saved = try JSONDecoder().decode(ListenTracker.Play.self, from: JSONEncoder().encode(first.play))
        var second = ListenTracker(restoring: saved)
        // Relaunched 4 s later; the song played on meanwhile.
        events += playThrough(&second, fourMinutes, from: 104, to: 240, start: 104)
        let counted = listens(events)
        #expect(counted.count == 1)
        #expect(counted.first?.startedAt == at(0))
        // And after it counted, a relaunch doesn't count it again.
        var third = ListenTracker(restoring: second.play)
        #expect(third.play?.counted == true)
        let after = third.observe(.init(at: at(242), state: .playing, position: 240, track: fourMinutes))
        #expect(listens(after).isEmpty)
    }

    @Test func anOldSavedPlayIsntCarriedOn() {
        var first = ListenTracker()
        _ = playThrough(&first, fourMinutes, to: 100)
        var second = ListenTracker(restoring: first.play)
        // The next morning, the same song at the same point.
        _ = second.observe(.init(at: at(100 + 8 * 3600), state: .playing, position: 100, track: fourMinutes))
        #expect(second.play?.heard == 0)
        #expect(second.play?.startedAt == at(8 * 3600))
    }

    @Test func continueOnMacCountsOnlyWhatTheMacHears() {
        var tracker = ListenTracker()
        _ = playThrough(&tracker, fourMinutes, to: 50)
        // Continue on iPhone: the Mac pauses at 50.
        _ = tracker.observe(.init(at: at(52), state: .paused, position: 50, track: fourMinutes))
        // 80 s later, Continue on Mac at 130. Music starts the song, then
        // seeks, so the first read is near the start.
        tracker.handoverBegins(at: at(131))
        var events = tracker.observe(.init(at: at(131.5), state: .playing, position: 0.4, track: fourMinutes))
        #expect(events.isEmpty, "before the seek: skipped")
        events += tracker.observe(.init(at: at(132), state: .playing, position: 130, track: fourMinutes))
        #expect(listens(events).isEmpty, "the iPhone's 80 s weren't heard here")
        #expect(tracker.play?.heard == 50)
        // 70 s more on the Mac makes the 120 s it needs.
        events += playThrough(&tracker, fourMinutes, from: 132, to: 202, start: 134)
        #expect(listens(events).count == 1)
        #expect(listens(events).first?.startedAt == at(0))
    }

    @Test func continueOnMacOfACountedSongDoesntCountItAgain() {
        var tracker = ListenTracker()
        _ = playThrough(&tracker, tenMinutes, to: 250)
        _ = tracker.observe(.init(at: at(252), state: .paused, position: 250, track: tenMinutes))
        tracker.handoverBegins(at: at(400))
        var events = tracker.observe(.init(at: at(400.5), state: .playing, position: 0.5, track: tenMinutes))
        events += tracker.observe(.init(at: at(402), state: .playing, position: 398, track: tenMinutes))
        events += playThrough(&tracker, tenMinutes, from: 400, to: 600, start: 404)
        #expect(listens(events).isEmpty, "the start before the seek isn't a replay")
        #expect(tracker.play?.startedAt == at(0))
    }

    @Test func aHandoverFromTheStartWaitsOnlySoLong() {
        var tracker = ListenTracker()
        _ = tracker.observe(.init(at: at(0), state: .paused, position: 0, track: fourMinutes))
        tracker.handoverBegins(at: at(100))
        // The iPhone was 2 s in: Music has nothing to seek to.
        #expect(tracker.observe(.init(at: at(101), state: .playing, position: 3, track: fourMinutes)).isEmpty)
        _ = tracker.observe(.init(at: at(111), state: .playing, position: 13, track: fourMinutes))
        #expect(tracker.play?.heard == 0, "what the iPhone played isn't counted")
        _ = tracker.observe(.init(at: at(113), state: .playing, position: 15, track: fourMinutes))
        #expect(tracker.play?.heard == 2, "what the Mac plays is")
    }

    @Test func aHandoverThatNeverLandedIsForgotten() {
        var tracker = ListenTracker()
        _ = playThrough(&tracker, fourMinutes, to: 50)
        _ = tracker.observe(.init(at: at(52), state: .paused, position: 50, track: fourMinutes))
        tracker.handoverBegins(at: at(60))
        // Played on the Mac much later: none of the gap is the iPhone's.
        _ = tracker.observe(.init(at: at(600), state: .playing, position: 150, track: fourMinutes))
        #expect((tracker.play?.heard ?? 0) <= 50.001)
    }

    @Test func continueOnMacOfAnotherSongStartsFromNothing() {
        var tracker = ListenTracker()
        _ = playThrough(&tracker, fourMinutes, to: 50)
        _ = tracker.observe(.init(at: at(52), state: .paused, position: 50, track: fourMinutes))
        // The iPhone moved on to another song and played 250 s of it over 300 s.
        tracker.handoverBegins(at: at(351))
        let events = tracker.observe(.init(at: at(352), state: .playing, position: 250, track: tenMinutes))
        #expect(listens(events).isEmpty, "none of it was heard here")
        #expect(tracker.play?.heard == 0)
        #expect(tracker.play?.startedAt == at(102))
    }

    @Test func theIPhoneClaimsNothing() {
        var tracker = ListenTracker()
        _ = tracker.observe(.init(at: at(0), state: .paused, position: 0, track: tenMinutes))
        // Handed back 30 s later at 300 s in.
        tracker.handoverBegins(at: at(29))
        _ = tracker.observe(.init(at: at(30), state: .playing, position: 300, track: tenMinutes))
        #expect(tracker.play?.heard == 0)
    }

    @Test func aLateReadFromBeforeTheHandoverDoesntEndIt() {
        var tracker = ListenTracker()
        _ = playThrough(&tracker, fourMinutes, to: 50)
        _ = tracker.observe(.init(at: at(52), state: .paused, position: 50, track: fourMinutes))
        tracker.handoverBegins(at: at(131))
        // A read taken just before Continue on Mac, arriving just after.
        _ = tracker.observe(.init(at: at(130), state: .paused, position: 50, track: fourMinutes))
        var events = tracker.observe(.init(at: at(131.5), state: .playing, position: 0.4, track: fourMinutes))
        #expect(events.isEmpty, "still waiting for the seek")
        events += tracker.observe(.init(at: at(132), state: .playing, position: 130, track: fourMinutes))
        #expect(listens(events).isEmpty)
        #expect(tracker.play?.startedAt == at(0), "the same play, not a replay")
        #expect(tracker.play?.heard == 50, "the iPhone's 80 s weren't heard here")
    }

    @Test func aRelaunchDoesntCountTheTimeItWasntRunning() {
        var first = ListenTracker()
        _ = playThrough(&first, fourMinutes, to: 60)
        // Quit at 60 s in; relaunched 100 s later, the song 100 s further on.
        var second = ListenTracker(restoring: first.play)
        let events = second.observe(.init(at: at(160), state: .playing, position: 160, track: fourMinutes))
        #expect(listens(events).isEmpty)
        #expect(second.play?.heard == 60)
    }

    @Test func withoutAHandoverThePausedMacCountsNothing() {
        var tracker = ListenTracker()
        _ = playThrough(&tracker, fourMinutes, to: 50)
        _ = tracker.observe(.init(at: at(52), state: .paused, position: 50, track: fourMinutes))
        // Continue on iPhone, which played to the end; the Mac never played on.
        let events = tracker.observe(.init(at: at(300), state: .paused, position: 50, track: fourMinutes))
        #expect(listens(events).isEmpty)
    }

    @Test func aSnapshotBecomesAnObservation() {
        let song = MusicTrack(title: "Small Hours", artist: "Fen Lights", album: "Lit Windows", albumArtist: "",
                              duration: 240, persistentID: "0A0B0C0D0E0F1011")
        let o = ListenTracker.Observation(MusicSnapshot(state: .playing, position: 12, capturedAt: at(5), track: song),
                                          catalogID: "1234")
        #expect(o.track?.trackID == song.trackID)
        #expect(o.track?.catalogID == "1234")
        #expect(o.track?.albumArtist == nil)
        #expect(o.position == 12)
    }
}

@Suite struct ListenLedgerTests {
    private func listen(_ track: ListenTrack = fourMinutes, at t: Double) -> Listen {
        Listen(track: track, startedAt: at(t), heard: 120)
    }

    @Test func theSamePlayIsQueuedOnce() {
        var ledger = ListenLedger()
        let first = ledger.add(listen(at: 0))
        let again = ledger.add(listen(at: 0))
        let secondsOff = ledger.add(listen(at: 3))
        let replayed = ledger.add(listen(at: 240))
        let another = ledger.add(listen(tenMinutes, at: 3))
        #expect(first)
        #expect(!again)
        #expect(!secondsOff, "a start a few seconds off is the same play")
        #expect(replayed)
        #expect(another)
        #expect(ledger.pending.count == 3)
    }

    @Test func aSentListenIsntQueuedAgain() {
        var ledger = ListenLedger()
        let first = listen(at: 0)
        ledger.add(first)
        ledger.remove([first.id])
        #expect(ledger.pending.isEmpty)
        let again = ledger.add(first)
        #expect(!again)
    }

    @Test func oldestFirstInBatches() {
        var ledger = ListenLedger()
        ledger.add(listen(at: 500))
        ledger.add(listen(tenMinutes, at: 100))
        ledger.add(listen(at: 0))
        #expect(ledger.next(2).map(\.startedAt) == [at(0), at(100)])
        #expect(ledger.next(0).isEmpty)
    }

    @Test func listensPastFourteenDaysAreDropped() {
        var ledger = ListenLedger()
        ledger.add(listen(at: 0))
        ledger.add(listen(tenMinutes, at: 86_400))
        ledger.prune(now: at(14 * 86_400 + 10))
        #expect(ledger.pending.map(\.track) == [tenMinutes])
    }

    @Test func theQueueIsBounded() {
        var ledger = ListenLedger()
        for i in 0..<(ListenLedger.mostPending + 5) {
            ledger.add(listen(at: Double(i) * 300))
        }
        #expect(ledger.pending.count == ListenLedger.mostPending)
        #expect(ledger.pending.first?.startedAt == at(5 * 300))
    }

    @Test func withoutAServiceNothingIsQueuedButRepeatsAreStillCaught() {
        var ledger = ListenLedger()
        let first = ledger.add(listen(at: 0), queue: false)
        #expect(first)
        #expect(ledger.pending.isEmpty)
        let again = ledger.add(listen(at: 0), queue: true)
        #expect(!again, "the same play, counted already")
    }

    @Test func disconnectingDropsWhatWaitsButNotWhatWasCounted() {
        var ledger = ListenLedger()
        ledger.add(listen(at: 0))
        ledger.dropPending()
        #expect(ledger.pending.isEmpty)
        let again = ledger.add(listen(at: 0))
        #expect(!again, "reconnecting doesn't send it again")
    }

    @Test func theFileKeepsTheQueueAndThePlay() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("listening-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("listening.json")
        let file = ListeningFile(url: url)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(file.load() == nil)
        var tracker = ListenTracker()
        _ = playThrough(&tracker, fourMinutes, to: 20)
        var ledger = ListenLedger()
        ledger.add(listen(tenMinutes, at: 0))
        let contents = ListeningFile.Contents(ledger: ledger, play: tracker.play)
        try file.save(contents)
        #expect(file.load() == contents)
        try file.erase()
        #expect(file.load() == nil)
        try file.erase()
    }

    @Test func anUnreadableFileStartsAfresh() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("listening-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not json".utf8).write(to: url)
        #expect(ListeningFile(url: url).load() == nil)
    }
}

/// A service that answers as told, and records what it was sent.
private actor FakeService: ScrobbleProvider {
    nonisolated let name = "Fake"
    nonisolated let batchLimit: Int
    var answers: [Result<Set<String>, ScrobbleError>] = []
    /// Refuses any batch holding this listen.
    var refuses: String?
    private(set) var batches: [[String]] = []
    private(set) var nowPlayingCount = 0
    var nowPlayingError: ScrobbleError?

    init(batchLimit: Int = 50) {
        self.batchLimit = batchLimit
    }

    func answer(_ answers: [Result<Set<String>, ScrobbleError>]) { self.answers = answers }
    private var firstSubmit: (@Sendable () async -> Void)?
    func onFirstSubmit(_ action: @escaping @Sendable () async -> Void) { firstSubmit = action }
    func refuse(_ id: String) { refuses = id }
    func failNowPlaying(_ error: ScrobbleError?) { nowPlayingError = error }

    func nowPlaying(_ track: ListenTrack) async throws {
        nowPlayingCount += 1
        if let nowPlayingError { throw nowPlayingError }
    }

    func submit(_ listens: [Listen]) async throws -> Set<String> {
        batches.append(listens.map(\.id))
        if let action = firstSubmit {
            firstSubmit = nil
            await action()
        }
        if let refuses, listens.contains(where: { $0.id == refuses }) { throw ScrobbleError.refused }
        guard !answers.isEmpty else { return [] }
        return try answers.removeFirst().get()
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Double = 30 * 86_400
    func now() -> Date { lock.withLock { at(t) } }
    func advance(_ seconds: Double) { lock.withLock { t += seconds } }
}

@Suite struct ScrobbleSubmitterTests {
    private func listens(_ n: Int) -> [Listen] {
        (0..<n).map { Listen(track: fourMinutes, startedAt: at(29 * 86_400 + Double($0) * 300), heard: 120) }
    }

    private func submitter(_ service: FakeService, _ clock: TestClock, saved: ManagedSaves = ManagedSaves()) -> ScrobbleSubmitter {
        ScrobbleSubmitter(provider: service, ledger: ListenLedger(), now: { clock.now() }, onChange: { saved.append($0) })
    }

    @Test func sendsEverythingInBatchesOldestFirst() async {
        let service = FakeService(batchLimit: 50)
        let clock = TestClock()
        let saves = ManagedSaves()
        let s = submitter(service, clock, saved: saves)
        for l in listens(120) { await s.record(l) }
        await s.flush()
        let batches = await service.batches
        #expect(batches.map(\.count) == [50, 50, 20])
        #expect(batches.first?.first == listens(1)[0].id)
        #expect(await s.ledger.pending.isEmpty)
        #expect(await s.status == .idle)
        #expect(saves.last?.pending.isEmpty == true, "the empty queue was saved")
    }

    @Test func offlineKeepsTheQueueAndWaitsLongerEachTime() async {
        let service = FakeService()
        let clock = TestClock()
        let s = submitter(service, clock)
        for l in listens(3) { await s.record(l) }
        await service.answer([.failure(.tryAgainLater(after: nil))])
        await s.flush()
        #expect(await s.ledger.pending.count == 3)
        #expect(await s.status == .waiting(until: clock.now().addingTimeInterval(60)))
        // Too soon: nothing is sent.
        clock.advance(30)
        await s.flush()
        #expect(await service.batches.count == 1)
        // Then it fails again: two minutes.
        clock.advance(31)
        await service.answer([.failure(.tryAgainLater(after: nil))])
        await s.flush()
        #expect(await s.status == .waiting(until: clock.now().addingTimeInterval(120)))
        clock.advance(121)
        await s.flush()
        #expect(await s.ledger.pending.isEmpty)
        #expect(await s.status == .idle)
    }

    @Test func aServiceThatAsksToWaitIsHeeded() async {
        let service = FakeService()
        let clock = TestClock()
        let s = submitter(service, clock)
        await s.record(listens(1)[0])
        await service.answer([.failure(.tryAgainLater(after: 900))])
        await s.flush()
        #expect(await s.status == .waiting(until: clock.now().addingTimeInterval(900)))
    }

    @Test func theBackoffStopsAtAnHour() {
        #expect(ScrobbleSubmitter.backoff(failures: 1) == 60)
        #expect(ScrobbleSubmitter.backoff(failures: 3) == 240)
        #expect(ScrobbleSubmitter.backoff(failures: 20) == 3600)
    }

    @Test func aLapsedSignInStopsSendingButKeepsTheQueue() async {
        let service = FakeService()
        let clock = TestClock()
        let s = submitter(service, clock)
        for l in listens(2) { await s.record(l) }
        await service.answer([.failure(.signInAgain)])
        await s.flush()
        #expect(await s.status == .needsSignIn)
        await s.flush()
        await s.nowPlaying(fourMinutes)
        #expect(await service.batches.count == 1)
        #expect(await service.nowPlayingCount == 0)
        #expect(await s.ledger.pending.count == 2)
        await s.signedIn()
        await s.flush()
        #expect(await s.ledger.pending.isEmpty)
    }

    @Test func oneBadListenIsFoundAndDroppedAndTheRestGo() async {
        let service = FakeService(batchLimit: 50)
        let clock = TestClock()
        let s = submitter(service, clock)
        let all = listens(5)
        for l in all { await s.record(l) }
        await service.refuse(all[2].id)
        await s.flush()
        let batches = await service.batches
        #expect(batches.first?.count == 5)
        #expect(batches.dropFirst().allSatisfy { $0.count == 1 })
        #expect(batches.count == 6)
        #expect(await s.ledger.pending.isEmpty)
        #expect(await s.status == .idle)
    }

    @Test func listensTheServiceIgnoredArentSentAgain() async {
        let service = FakeService()
        let clock = TestClock()
        let s = submitter(service, clock)
        let two = listens(2)
        for l in two { await s.record(l) }
        await service.answer([.success([two[0].id])])
        await s.flush()
        #expect(await s.ledger.pending.isEmpty)
        #expect(await s.record(two[0]) == false)
    }

    @Test func anythingElseThrownCountsAsTryAgainLater() async {
        let service = UnpluggedService()
        let clock = TestClock()
        let s = ScrobbleSubmitter(provider: service, ledger: ListenLedger(), now: { clock.now() })
        await s.record(listens(1)[0])
        await s.flush()
        #expect(await s.status == .waiting(until: clock.now().addingTimeInterval(60)))
        #expect(await s.ledger.pending.count == 1)
    }

    @Test func playingNowIsNeverRetried() async {
        let service = FakeService()
        let clock = TestClock()
        let s = submitter(service, clock)
        await service.failNowPlaying(.tryAgainLater(after: nil))
        await s.nowPlaying(fourMinutes)
        #expect(await service.nowPlayingCount == 1)
        #expect(await s.status == .idle)
        await service.failNowPlaying(.signInAgain)
        await s.nowPlaying(fourMinutes)
        #expect(await s.status == .needsSignIn)
    }

    @Test func listensTooOldForAnyServiceAreDroppedBeforeSending() async {
        let service = FakeService()
        let clock = TestClock()
        let s = submitter(service, clock)
        // 13 days old when queued: still wanted.
        let old = Listen(track: fourMinutes, startedAt: clock.now().addingTimeInterval(-13 * 86_400), heard: 120)
        await s.record(old)
        await service.answer([.failure(.tryAgainLater(after: nil))])
        await s.flush()
        #expect(await service.batches.count == 1)
        // Offline for two days more: past 14, so it's dropped, not sent.
        clock.advance(2 * 86_400)
        await s.flush()
        #expect(await service.batches.count == 1)
        #expect(await s.ledger.pending.isEmpty)
    }

    @Test func aServiceRefusingEverythingKeepsTheQueue() async {
        let service = RefusingService()
        let clock = TestClock()
        let s = ScrobbleSubmitter(provider: service, ledger: ListenLedger(), now: { clock.now() })
        for l in listens(3) { await s.record(l) }
        await s.flush()
        #expect(await s.ledger.pending.count == 3)
        #expect(await s.status == .waiting(until: clock.now().addingTimeInterval(60)))
    }

    @Test func stoppingEndsACatchUpUnderWay() async {
        let all = listens(3)
        let service = FakeService(batchLimit: 1)
        let clock = TestClock()
        let s = submitter(service, clock)
        for listen in all { await s.record(listen) }
        // Disconnect, while the first of three goes.
        await service.onFirstSubmit { await s.stop() }
        await s.flush()
        #expect(await service.batches.count == 1, "only the request already under way")
        await s.flush()
        await s.nowPlaying(all[0].track)
        #expect(await service.batches.count == 1)
        #expect(await service.nowPlayingCount == 0)
    }

    @Test func aListenQueuedWhileSendingIsSentToo() async {
        let all = listens(2)
        let service = FakeService(batchLimit: 50)
        let clock = TestClock()
        let s = submitter(service, clock)
        await s.record(all[0])
        await service.onFirstSubmit { await s.record(all[1]) }
        await s.flush()
        #expect(await service.batches == [[all[0].id], [all[1].id]])
        #expect(await s.ledger.pending.isEmpty)
    }
}

private struct RefusingService: ScrobbleProvider {
    let name = "Refusing"
    let batchLimit = 50
    func nowPlaying(_ track: ListenTrack) async throws {}
    func submit(_ listens: [Listen]) async throws -> Set<String> { throw ScrobbleError.refused }
}

private struct UnpluggedService: ScrobbleProvider {
    struct Unplugged: Error {}
    let name = "Unplugged"
    let batchLimit = 50
    func nowPlaying(_ track: ListenTrack) async throws { throw Unplugged() }
    func submit(_ listens: [Listen]) async throws -> Set<String> { throw Unplugged() }
}

/// What `onChange` saved, in order.
private final class ManagedSaves: @unchecked Sendable {
    private let lock = NSLock()
    private var saves: [ListenLedger] = []
    func append(_ ledger: ListenLedger) { lock.withLock { saves.append(ledger) } }
    var last: ListenLedger? { lock.withLock { saves.last } }
}
