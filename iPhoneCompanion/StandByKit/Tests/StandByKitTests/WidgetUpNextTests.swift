import Foundation
import Testing
@testable import StandByKit

/// The large Mac Playback widget's Up Next (14 December 2026): only the
/// queue that follows the Mac's current song, only while that's current.
@Suite struct WidgetUpNextTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func queued(_ count: Int) -> [QueuedTrack] {
        (0..<count).map { QueuedTrack(catalogID: "17000000\($0)", title: "Queued \($0)", artist: "Band \($0)", duration: 200) }
    }

    private func playback(upNext: [QueuedTrack]?, controls: Bool? = true, connection: MusicConnection? = .connected,
                          track trackValue: TrackMetadata? = track(), revision: UInt64 = 1) -> PlaybackMessage {
        var value = message(revision: revision, track: trackValue)
        value.upNext = upNext
        value.queueControls = controls
        value.musicConnection = connection
        return value
    }

    private func state(_ playback: PlaybackMessage?, connected: Bool = true) -> SessionState {
        SessionState(sessionID: "s1", mac: PairedMac(id: "a", name: "Studio Mac"), macConnected: connected, playback: playback, attributes: nil)
    }

    private func attributes(_ title: String, playing: Bool = true, revision: UInt64 = 2) -> MacPlaybackAttributes {
        MacPlaybackAttributes(id: "s1", macName: "Studio Mac", revision: revision, isPlaying: playing, elapsedTime: 0, timestamp: t0,
                              track: SessionTrack(id: title, title: title, artist: "Artist", album: "Album", duration: 200, artworkID: nil),
                              canGoNext: true, canGoPrevious: true)
    }

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "widget-up-next-\(UUID().uuidString)")! }

    // MARK: Reading the Mac's queue

    @Test func keepsTheFirstThreeSongsWithTheirPlaces() throws {
        let queue = try #require(WidgetUpNext(playback(upNext: queued(5))))
        #expect(queue.songs.map(\.position) == [0, 1, 2])
        #expect(queue.songs.map(\.title) == ["Queued 0", "Queued 1", "Queued 2"])
        #expect(queue.songs.first?.catalogID == "170000000")
        #expect(queue.takesCommands && queue.readable)
        #expect(queue.follows(title: "Song", artist: "Artist"))
        #expect(!queue.follows(title: "Another", artist: "Artist"))
    }

    @Test func aQueueNotReadYetIsUnknownNotEmpty() throws {
        // Connected to Music, but the slow read hasn't come back: unknown.
        #expect(WidgetUpNext(playback(upNext: nil, connection: .connected)) == nil)
        // Not connected to Music: the Mac can't read it, which is known.
        let unreadable = try #require(WidgetUpNext(playback(upNext: nil, connection: nil)))
        #expect(!unreadable.readable && unreadable.songs.isEmpty && !unreadable.takesCommands)
        // Nothing queued is an empty queue, read.
        let empty = try #require(WidgetUpNext(playback(upNext: [])))
        #expect(empty.readable && empty.songs.isEmpty)
        // No song, no queue.
        #expect(WidgetUpNext(playback(upNext: queued(2), track: nil)) == nil)
    }

    @Test func aMacWithoutQueueControlsShowsButDoesNotTakeTaps() throws {
        let queue = try #require(WidgetUpNext(playback(upNext: queued(2), controls: nil)))
        #expect(queue.songs.count == 2 && !queue.takesCommands)
    }

    @Test func anEmptyCatalogueIDIsNone() throws {
        let queue = try #require(WidgetUpNext(playback(upNext: [QueuedTrack(catalogID: "", title: "Own", artist: "Me", duration: 0)])))
        #expect(queue.songs.first?.catalogID == nil)
    }

    // MARK: Kept with its song, never shown old

    @Test func theRelaysStateBringsTheQueue() {
        let snapshot = WidgetSnapshot.from(state(playback(upNext: queued(4))), previous: nil)
        #expect(snapshot.upNext?.songs.count == 3)
        #expect(snapshot.upNext(at: t0.addingTimeInterval(10)) != nil)
    }

    @Test func aPushForTheSameSongKeepsItAndANewSongDropsIt() {
        var previous = WidgetSnapshot.from(attributes("Song", revision: 1), previous: nil)
        previous.upNext = WidgetUpNext(playback(upNext: queued(3)))
        // Paused, same song: the queue still follows it.
        let paused = WidgetSnapshot.from(attributes("Song", playing: false), previous: previous)
        #expect(paused.upNext == previous.upNext)
        // The next song: the old queue says nothing about what follows it.
        let next = WidgetSnapshot.from(attributes("Queued 0", revision: 3), previous: previous)
        #expect(next.upNext == nil)
        #expect(next.needsUpNext(at: t0))
    }

    @Test func aStateWithoutTheQueueYetKeepsTheSameSongsLast() {
        let previous = WidgetSnapshot.from(state(playback(upNext: queued(3))), previous: nil)
        let again = WidgetSnapshot.from(state(playback(upNext: nil, revision: 2)), previous: previous)
        #expect(again.upNext == previous.upNext)
    }

    @Test func theQueueShowsOnlyWhileTheMacIsCurrent() {
        var snapshot = WidgetSnapshot.from(state(playback(upNext: queued(3))), previous: nil)
        let now = Date(timeIntervalSince1970: 1_000_010)
        #expect(snapshot.upNext(at: now) != nil)
        #expect(!snapshot.needsUpNext(at: now))
        // Long past the song's end: last known, so no queue, and no read for one.
        let later = now.addingTimeInterval(3_600)
        #expect(snapshot.phase(at: later) == .lastKnown)
        #expect(snapshot.upNext(at: later) == nil)
        #expect(!snapshot.needsUpNext(at: later))
        // The music went to this iPhone: the Mac's queue isn't what plays next.
        snapshot.onIPhone = true
        #expect(snapshot.upNext(at: now) == nil)
        snapshot.onIPhone = false
        // The Mac went away.
        snapshot.macConnected = false
        #expect(snapshot.upNext(at: now) == nil)
        #expect(!snapshot.needsUpNext(at: now))
    }

    @Test func theMacAwayKeepsNoQueueInItsState() {
        let snapshot = WidgetSnapshot.from(state(playback(upNext: queued(3)), connected: false), previous: nil)
        #expect(snapshot.upNext(at: t0.addingTimeInterval(10)) == nil)
    }

    @Test func theAppsFresherQueueIsSavedOnlyWhenItChangesTheRows() throws {
        let store = defaults()
        WidgetSnapshot.publish(WidgetSnapshot.from(state(playback(upNext: queued(3))), previous: nil), to: store, reload: false)
        var edited = playback(upNext: Array(queued(4).reversed()))
        WidgetSnapshot.publishUpNext(from: edited, to: store, reload: false)
        #expect(WidgetSnapshot.load(from: store)?.upNext?.songs.first?.title == "Queued 3")
        // Another song's queue isn't this one's.
        edited.track = TrackMetadata(id: "t9", title: "Other", artist: "Artist", album: "Album", duration: 200)
        WidgetSnapshot.publishUpNext(from: edited, to: store, reload: false)
        #expect(WidgetSnapshot.load(from: store)?.upNext?.songs.first?.title == "Queued 3")
    }

    @Test func theAppPublishesTheQueueWithTheSong() {
        let store = defaults()
        WidgetSnapshot.publish(attributes("Song"), connected: true, message: playback(upNext: queued(2)), to: store)
        #expect(WidgetSnapshot.load(from: store)?.upNext?.songs.count == 2)
    }

    @Test func aSnapshotWithoutAQueueStillReads() throws {
        let old = #"{"macName":"Mac","title":"A","artist":"B","macPlaying":true,"onIPhone":false,"updatedAt":0,"revision":3}"#
        let snapshot = try JSONDecoder().decode(WidgetSnapshot.self, from: Data(old.utf8))
        #expect(snapshot.upNext == nil)
    }

    // MARK: Playing a song from Up Next

    private func control(_ relay: FakeRelay) -> WidgetMacControl { WidgetMacControl(client: relay, sleep: { _ in }) }

    @Test func aRowSendsItsSongNotJustItsPlace() async throws {
        let relay = FakeRelay(state(playback(upNext: queued(3))))
        await relay.setAfterCommand(state(playback(upNext: queued(1), track: track("t2"), revision: 2)))
        let song = WidgetUpNext.Song(position: 1, title: "Queued 1", artist: "Band 1", catalogID: "170000001")
        let outcome = try await control(relay).playFromUpNext(song)
        let sent = try #require(await relay.sent.first)
        #expect(sent.command.kind == .playQueueItem)
        #expect(sent.command.queueIndex == 1)
        #expect(sent.command.title == "Queued 1")
        #expect(sent.command.catalogID == "170000001")
        #expect(sent.sessionID == "s1")
        #expect(outcome.confirmed)
    }

    @Test func aMacWithoutQueueControlsIsNotAsked() async {
        let relay = FakeRelay(state(playback(upNext: queued(3), controls: nil)))
        let song = WidgetUpNext.Song(position: 0, title: "Queued 0", artist: "Band 0")
        await #expect(throws: TransportError.commandRejected(.unavailable)) { try await control(relay).playFromUpNext(song) }
        #expect(await relay.sent.isEmpty)
    }

    @Test func aMacAwayIsAwayBeforeAnythingElse() async {
        let relay = FakeRelay(state(playback(upNext: queued(3), controls: nil), connected: false))
        let song = WidgetUpNext.Song(position: 0, title: "Queued 0", artist: "Band 0")
        await #expect(throws: WidgetMacControl.MacAway.self) { try await control(relay).playFromUpNext(song) }
        #expect(await relay.sent.isEmpty)
    }

    @Test func aSongNoLongerQueuedSaysSo() async throws {
        let relay = FakeRelay(state(playback(upNext: queued(3))))
        await relay.refuse(with: .queueChanged)
        let song = WidgetUpNext.Song(position: 2, title: "Queued 2", artist: "Band 2")
        let error = await #expect(throws: TransportError.self) { try await control(relay).playFromUpNext(song) }
        let message = WidgetMacControl.message(for: try #require(error))
        #expect(message == "No longer in Up Next")
        #expect(message.count <= 24)
        #expect(WidgetMacControl.message(for: TransportError.commandRejected(.unavailable)).count <= 24)
    }
}

/// Up Next's covers, from Apple's public catalogue lookup (14 December 2026).
@Suite struct QueueArtworkTests {
    private func container() throws -> SharedContainer {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("queue-art-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return SharedContainer(directory: folder, isShared: false)
    }

    private func lookup(_ results: [(Int, String)]) -> FakeHTTP.Reply {
        let items = results.map { #"{"wrapperType":"track","kind":"song","trackId":\#($0.0),"artworkUrl100":"\#($0.1)"}"# }
        return FakeHTTP.Reply(body: Data(#"{"resultCount":\#(results.count),"results":[\#(items.joined(separator: ","))]}"#.utf8))
    }

    private let jpeg = FakeHTTP.Reply(body: Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]), headers: ["Content-Type": "image/jpeg"])

    @Test func asksAppleOnceForTheSongsItHasNot() async throws {
        let store = try container()
        let http = FakeHTTP([lookup([(1001, "https://is1-ssl.mzstatic.com/image/thumb/a/100x100bb.jpg"),
                                     (1002, "https://is2-ssl.mzstatic.com/image/thumb/b/100x100bb.jpg")]), jpeg])
        let artwork = QueueArtwork(container: store, http: http, country: "gb")
        await artwork.fetchMissing(["1001", "1002", "mock-art-low-sun", "1001"])
        let requests = await http.requests
        #expect(requests.count == 3)
        #expect(requests.first?.url?.absoluteString == "https://itunes.apple.com/lookup?id=1001,1002&country=gb")
        #expect(requests[1].url?.absoluteString == "https://is1-ssl.mzstatic.com/image/thumb/a/150x150bb.jpg")
        #expect(artwork.cover(catalogID: "1001") != nil && artwork.cover(catalogID: "1002") != nil)
        // Cached now: nothing more is asked.
        await artwork.fetchMissing(["1001", "1002"])
        #expect(await http.requests.count == 3)
    }

    @Test func onlyApplesImageHost() {
        #expect(QueueArtwork.coverURL(from: "https://is1-ssl.mzstatic.com/x/100x100bb.jpg") != nil)
        #expect(QueueArtwork.coverURL(from: "http://is1-ssl.mzstatic.com/x/100x100bb.jpg") == nil)
        #expect(QueueArtwork.coverURL(from: "https://example.com/x/100x100bb.jpg") == nil)
        #expect(QueueArtwork.coverURL(from: "https://mzstatic.com.example.com/x.jpg") == nil)
    }

    @Test func anAnswerItDidNotAskForOrThatIsNotAnImageIsIgnored() async throws {
        let store = try container()
        let html = FakeHTTP.Reply(body: Data("<html>".utf8), headers: ["Content-Type": "text/html"])
        let http = FakeHTTP([lookup([(9999, "https://is1-ssl.mzstatic.com/x/100x100bb.jpg"),
                                     (1001, "https://is1-ssl.mzstatic.com/y/100x100bb.jpg")]), html])
        let artwork = QueueArtwork(container: store, http: http, country: nil)
        await artwork.fetchMissing(["1001"])
        #expect(await http.requests.first?.url?.absoluteString == "https://itunes.apple.com/lookup?id=1001")
        #expect(await http.requests.count == 2)
        #expect(artwork.cover(catalogID: "1001") == nil)
        #expect(artwork.cover(catalogID: "9999") == nil)
    }

    @Test func aFailedLookupLeavesNoCover() async throws {
        let store = try container()
        let http = FakeHTTP([.network(.notConnectedToInternet)])
        let artwork = QueueArtwork(container: store, http: http)
        await artwork.fetchMissing(["1001"])
        #expect(artwork.cover(catalogID: "1001") == nil)
    }

    @Test func keepsOnlyTheNewest() async throws {
        let store = try container()
        let ids = (0..<(QueueArtwork.keep + 3)).map { String(5000 + $0) }
        for id in ids {
            let http = FakeHTTP([lookup([(Int(id)!, "https://is1-ssl.mzstatic.com/\(id)/100x100bb.jpg")]), jpeg])
            await QueueArtwork(container: store, http: http).fetchMissing([id])
        }
        let artwork = QueueArtwork(container: store)
        #expect(ids.prefix(3).allSatisfy { artwork.cover(catalogID: $0) == nil })
        #expect(ids.suffix(QueueArtwork.keep).allSatisfy { artwork.cover(catalogID: $0) != nil })
    }

    @Test func onlyDigitsAreLookedUp() {
        #expect(QueueArtwork.isValid("1700000001"))
        #expect(!QueueArtwork.isValid(""))
        #expect(!QueueArtwork.isValid("mock-art-low-sun"))
        #expect(!QueueArtwork.isValid("12/../34"))
        #expect(!QueueArtwork.isValid("١٢٣"))
    }
}
