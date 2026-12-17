import Foundation
import os
import StandByProtocol
import Testing
@testable import CompanionCore

/// Music as DACP answers it, built from the shapes seen from the real Music
/// on 12 November 2026 (with made-up songs).
private enum Fake {
    static func node(_ tag: String, _ children: Data...) -> Data { DMAPNode.encode(tag, children: children) }
    static func text(_ tag: String, _ value: String) -> Data { DMAPNode.encode(tag, string: value) }
    static func u32(_ tag: String, _ value: UInt32) -> Data { DMAPNode.encode(tag, uint32: value) }
    static func u64(_ tag: String, _ value: UInt64) -> Data { DMAPNode.encode(tag, uint64: value) }

    static let login = node("mlog", u32("mstt", 200), u32("mlid", 850_003_812))
    static let databases = node("avdb", u32("mstt", 200), node("mlcl", node("mlit", u32("miid", 61), text("minm", "Library"))))
    /// Two library songs: the current one and the next.
    static let library = node("adbs", u32("mstt", 200), node("mlcl",
        node("mlit", u32("miid", 40798), text("minm", "Song"), u64("mper", 0x71F8_D700_86B0_C8D9), u32("aeSI", 1_000_000_418)),
        node("mlit", u32("miid", 40778), text("minm", "Ticket Hall"), u64("mper", 0x1907_0902_329B_99DF), u32("aeSI", 1_000_000_994)),
        node("mlit", u32("miid", 1), u64("mper", 1), u32("aeSI", 0))))   // no catalogue ID: left out
    static func spec(item: UInt32) -> Data {
        DMAPNode.encode("ceQs", Data([0, 0, 0, 0x3D, 0, 0, 0xC5, 0x86, 0, 0, 0xD2, 0x81]) + withUnsafeBytes(of: item.bigEndian) { Data($0) })
    }
    /// Section headers first, as Music sends them, then the songs.
    static let queue = node("ceQR", u32("mstt", 200), node("mlcl",
        node("ceQS", node("mlit", u32("ceQk", 0x6D61_696E), u32("ceQm", 100))),
        node("mlit", spec(item: 40778), text("ceQn", "Ticket Hall"), text("ceQr", "Polly Atlas"), u32("astm", 312_308)),
        node("mlit", spec(item: 99999), text("ceQn", "Not in the library"), text("ceQr", "Nobody"), u32("astm", 1000))))
    static func playing(_ title: String, by artist: String) -> Data {
        node("cmst", u32("mstt", 200), u32("cmsr", 7), u32("caps", 4), text("cann", title), text("cana", artist), text("canl", "Album"))
    }
    static let artwork = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
}

/// Answers by path, counting what was asked.
private final class FakeDACP: LocalHTTP, Sendable {
    let answers: OSAllocatedUnfairLock<[(prefix: String, status: Int, body: Data)]>
    let asked = OSAllocatedUnfairLock<[String]>(initialState: [])

    init(_ answers: [(String, Int, Data)]) {
        self.answers = OSAllocatedUnfairLock(initialState: answers.map { ($0.0, $0.1, $0.2) })
    }

    func get(port: Int, path: String) async throws -> (status: Int, body: Data) {
        asked.withLock { $0.append(path) }
        let answer = answers.withLock { list -> (Int, Data)? in
            guard let index = list.firstIndex(where: { path.hasPrefix($0.prefix) }) else { return nil }
            return (list[index].status, list[index].body)
        }
        return answer ?? (404, Data())
    }

    func setAnswer(_ prefix: String, _ status: Int, _ body: Data) {
        answers.withLock { list in
            list.removeAll { $0.prefix == prefix }
            list.insert((prefix, status, body), at: 0)
        }
    }

    func count(_ prefix: String) -> Int { asked.withLock { $0.filter { $0.hasPrefix(prefix) }.count } }
}

private func song(_ persistentID: String) -> MusicTrack {
    MusicTrack(title: "Song", artist: "Artist", album: "Album", duration: 200, persistentID: persistentID)
}

private let pairing = MusicRemotePairing(guid: "0123456789ABCDEF", serviceName: "8C8A8C27179DD8F0")

private func client(_ music: FakeDACP, now: @escaping @Sendable () -> Date = { Date() }) -> MusicRemoteClient {
    MusicRemoteClient(pairing: pairing, http: music, locate: { $0 == pairing.serviceName ? 58003 : nil }, now: now)
}

private func standardMusic() -> FakeDACP {
    FakeDACP([("/login", 200, Fake.login), ("/databases/61/items", 200, Fake.library), ("/databases", 200, Fake.databases),
               ("/ctrl-int/1/playqueue-contents", 200, Fake.queue)])
}

@Suite struct DMAPTests {
    @Test func nestedTagsRoundTrip() throws {
        let data = Fake.node("cmst", Fake.u32("caps", 4), Fake.text("cann", "Song"), Fake.u64("asai", 258_389_302_050_206_131))
        let root = try #require(DMAPNode.parse(data).first)
        #expect(root.tag == "cmst")
        #expect(root.first("caps")?.integer == 4)
        #expect(root.first("cann")?.string == "Song")
        #expect(root.first("asai")?.integer == 258_389_302_050_206_131)
        #expect(DMAPNode.parse(Data([0x6D, 0x6C, 0x69, 0x64, 0, 0, 0, 9, 1])).isEmpty, "a value cut short is dropped, not read past")
    }
}

@Suite struct MusicRemotePairerTests {
    @Test func readsMusicsServiceNameFromThePairRequest() {
        let request = "GET /pair?pairingcode=6A3F0C1D2E4B5A69788796A5B4C3D2E1&servicename=8C8A8C27179DD8F0 HTTP/1.1\r\nHost: x\r\n\r\n"
        #expect(MusicRemotePairer.serviceName(inPairRequest: request) == "8C8A8C27179DD8F0")
        #expect(MusicRemotePairer.serviceName(inPairRequest: "GET /other?servicename=X HTTP/1.1\r\n\r\n") == nil)
        #expect(MusicRemotePairer.serviceName(inPairRequest: "GET /pair?pairingcode=1 HTTP/1.1\r\n\r\n") == nil)
        #expect(MusicRemotePairer.serviceName(inPairRequest: "") == nil)
    }

    @Test func answersWithItsGUIDNameAndType() throws {
        let reply = try #require(DMAPNode.parse(MusicRemotePairer.pairResponse(guid: "0123456789ABCDEF", name: "Second Chair")).first)
        #expect(reply.tag == "cmpa")
        #expect(reply.first("cmpg")?.value == Data([0x01, 0x23, 0x45, 0x67, 0x89, 0xAB, 0xCD, 0xEF]))
        #expect(reply.first("cmnm")?.string == "Second Chair")
        #expect(reply.first("cmty")?.string == "iPhone")
        let pairer = MusicRemotePairer()
        #expect(pairer.code.count == 4 && pairer.code.allSatisfy(\.isNumber))
    }
}

@Suite struct MusicRemoteClientTests {
    @Test func findsTheCatalogueIDAndUpNext() async throws {
        let music = standardMusic()
        let queue = try #require(await client(music).queue(current: song("71f8d70086b0c8d9")))
        #expect(queue.catalogID == "1000000418", "matched case-insensitively on the persistent ID")
        #expect(queue.upNext == [QueuedTrack(catalogID: "1000000994", title: "Ticket Hall", artist: "Polly Atlas", duration: 312.308),
                                 QueuedTrack(catalogID: nil, title: "Not in the library", artist: "Nobody", duration: 1)])
        #expect(music.asked.withLock { $0 }.allSatisfy { $0.hasPrefix("/login") || $0.contains("session-id=850003812") })
    }

    /// 1 December 2026: Music restarted, renumbered its songs, and a table
    /// read before then gave the phone the album's and artist's other songs.
    @Test func readsTheLibraryAgainWhenMusicHasRenumberedItsSongs() async throws {
        let music = standardMusic()
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_000_000))
        let remote = client(music, now: { clock.withLock { $0 } })
        let current = song("71F8D70086B0C8D9")
        #expect(try #require(await remote.queue(current: current)).upNext.first?.catalogID == "1000000994")
        // Music renumbers: item 40778 is now another song, and Ticket Hall is 40801.
        music.setAnswer("/databases/61/items", 200, Fake.node("adbs", Fake.u32("mstt", 200), Fake.node("mlcl",
            Fake.node("mlit", Fake.u32("miid", 40798), Fake.text("minm", "Song"), Fake.u64("mper", 0x71F8_D700_86B0_C8D9),
                      Fake.u32("aeSI", 1_000_000_418)),
            Fake.node("mlit", Fake.u32("miid", 40778), Fake.text("minm", "Another Song"), Fake.u64("mper", 0x22),
                      Fake.u32("aeSI", 1_234_567)),
            Fake.node("mlit", Fake.u32("miid", 40801), Fake.text("minm", "Ticket Hall"), Fake.u64("mper", 0x1907_0902_329B_99DF),
                      Fake.u32("aeSI", 1_000_000_994)))))
        music.setAnswer("/ctrl-int/1/playqueue-contents", 200, Fake.node("ceQR", Fake.u32("mstt", 200), Fake.node("mlcl",
            Fake.node("mlit", Fake.spec(item: 40778), Fake.text("ceQn", "Another Song"), Fake.text("ceQr", "Made-Up Band"),
                      Fake.u32("astm", 200_000)),
            Fake.node("mlit", Fake.spec(item: 40801), Fake.text("ceQn", "Ticket Hall"), Fake.text("ceQr", "Polly Atlas"),
                      Fake.u32("astm", 312_308)))))
        // Within the minute: no second library read, but never another song's ID.
        let soon = try #require(await remote.queue(current: current))
        #expect(soon.upNext.map(\.catalogID) == [nil, nil], "the old table names 40778 Ticket Hall: left for the phone to find")
        #expect(music.count("/databases/61/items") == 1)
        // A minute on: read again, and each song has its own ID.
        clock.withLock { $0 += MusicRemoteClient.libraryRefreshInterval }
        let later = try #require(await remote.queue(current: current))
        #expect(later.upNext.map(\.catalogID) == ["1234567", "1000000994"])
        #expect(music.count("/databases/61/items") == 2)
        // Nothing renumbered since: no further read.
        clock.withLock { $0 += MusicRemoteClient.libraryRefreshInterval }
        _ = await remote.queue(current: current)
        #expect(music.count("/databases/61/items") == 2)
    }

    @Test func saysUnpairedWhenMusicHasForgottenThePairing() async {
        let music = FakeDACP([("/login", 503, Data())])
        let remote = client(music)
        #expect(await remote.queue(current: song("71F8D70086B0C8D9")) == nil)
        #expect(await remote.status == .unpaired)
    }

    @Test func logsInAgainWhenMusicLetsTheSessionGo() async throws {
        let music = standardMusic()
        let remote = client(music)
        _ = await remote.queue(current: song("71F8D70086B0C8D9"))
        music.setAnswer("/ctrl-int/1/playqueue-contents", 403, Data())
        let failed = await remote.queue(current: song("71F8D70086B0C8D9"))
        #expect(failed == nil, "still 403 after logging in again: give up for this read")
        #expect(music.count("/login") == 2)
        music.setAnswer("/ctrl-int/1/playqueue-contents", 200, Fake.queue)
        #expect(await remote.queue(current: song("71F8D70086B0C8D9"))?.upNext.count == 2)
        #expect(await remote.status == .connected)
    }

    @Test func readsTheLibraryAtMostOnceAMinuteForUnknownSongs() async {
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1000))
        let music = standardMusic()
        let remote = client(music, now: { clock.withLock { $0 } })
        for _ in 0..<3 { _ = await remote.queue(current: song("AAAAAAAAAAAAAAAA")) }   // the radio: not in the library
        #expect(music.count("/databases/61/items") == 1)
        clock.withLock { $0 += 61 }
        _ = await remote.queue(current: song("AAAAAAAAAAAAAAAA"))
        #expect(music.count("/databases/61/items") == 2)
        _ = await remote.queue(current: song("71F8D70086B0C8D9"))   // known: no read
        #expect(music.count("/databases/61/items") == 2)
    }

    @Test func takesMusicsArtworkWhenItsPlayingTheSameSong() async {
        let music = FakeDACP([("/login", 200, Fake.login), ("/ctrl-int/1/playstatusupdate", 200, Fake.playing("SONG", by: "artist")),
                              ("/ctrl-int/1/nowplayingartwork", 200, Fake.artwork)])
        #expect(await client(music).artwork(for: song("71F8D70086B0C8D9")) == Fake.artwork, "matched ignoring case")
        #expect(music.asked.withLock { $0 }.contains { $0.hasPrefix("/ctrl-int/1/nowplayingartwork?mw=600&mh=600&session-id=850003812") })
    }

    @Test func leavesArtworkAloneWhenMusicHasMovedOn() async {
        let music = FakeDACP([("/login", 200, Fake.login), ("/ctrl-int/1/playstatusupdate", 200, Fake.playing("Next Song", by: "Artist")),
                              ("/ctrl-int/1/nowplayingartwork", 200, Fake.artwork)])
        #expect(await client(music).artwork(for: song("71F8D70086B0C8D9")) == nil)
        #expect(music.count("/ctrl-int/1/nowplayingartwork") == 0, "never asked: it would be the next song's cover")
    }

    @Test func hasNoArtworkWhenMusicHasNone() async {
        let music = FakeDACP([("/login", 200, Fake.login), ("/ctrl-int/1/playstatusupdate", 200, Fake.playing("Song", by: "Artist"))])
        let remote = client(music)
        #expect(await remote.artwork(for: song("71F8D70086B0C8D9")) == nil, "Music answers 404")
        #expect(await remote.artwork(for: song("71F8D70086B0C8D9")) == nil)
        #expect(music.count("/login") == 1, "a 404 doesn't cost the session")
    }

    @Test func isUnreachableWhenMusicIsntAdvertised() async {
        let remote = MusicRemoteClient(pairing: pairing, http: standardMusic(), locate: { _ in nil })
        #expect(await remote.queue(current: nil) == nil)
        #expect(await remote.status == .unreachable)
    }
}

@Suite struct PublisherQueueTests {
    private let track = MusicTrack(title: "Slow Ferry Home", artist: "Isla Penrose", album: "Slow Ferry Home", duration: 4337.5,
                                   persistentID: "71F8D70086B0C8D9")
    private func snap(_ t: Double = 1000) -> MusicSnapshot {
        MusicSnapshot(state: .playing, position: 10, capturedAt: Date(timeIntervalSince1970: t), track: track)
    }

    @Test func carriesTheCatalogueIDAndUpNextButUpNextAloneSendsNothing() throws {
        var p = PlaybackPublisher(revisions: RevisionCounter(lastPersisted: nil, now: Date(timeIntervalSince1970: 1000)))
        let upNext = [QueuedTrack(catalogID: "1000000994", title: "Ticket Hall", artist: "Polly Atlas", duration: 312)]
        let sent = p.ingest(snap(), artworkID: nil, queue: RemoteQueue(catalogID: "1000000418", upNext: upNext))
        let m = try #require(sent)
        #expect(m.track?.catalogID == "1000000418")
        #expect(m.upNext == upNext)
        let edited = RemoteQueue(catalogID: "1000000418", upNext: upNext + upNext)
        #expect(p.ingest(snap(1001), artworkID: nil, queue: edited) == nil, "a queue edit alone costs no push")
        #expect(p.ingest(snap(1001), artworkID: nil, queue: nil) != nil, "losing the catalogue ID is a change")
    }

    @Test func appleMusicSinceIsKeptWhileTheMacStaysOnAppleMusic() throws {
        var p = PlaybackPublisher(revisions: RevisionCounter(lastPersisted: nil, now: Date(timeIntervalSince1970: 1000)))
        let upNext = [QueuedTrack(catalogID: "2", title: "Next", artist: "A", duration: 200)]
        let firstOut = p.ingest(snap(), artworkID: nil, queue: RemoteQueue(catalogID: "1000000418", upNext: upNext, fromAppleMusic: true))
        let first = try #require(firstOut)
        #expect(first.appleMusicSince == first.capturedAt)
        var next = snap(1001)
        next.track?.title = "Next"
        let secondOut = p.ingest(next, artworkID: nil, queue: RemoteQueue(catalogID: "2", upNext: upNext, fromAppleMusic: true))
        let second = try #require(secondOut)
        #expect(second.appleMusicSince == first.appleMusicSince, "the next song keeps it")
        let libraryOut = p.ingest(snap(1002), artworkID: nil, queue: RemoteQueue(catalogID: "1000000418", upNext: upNext))
        let library = try #require(libraryOut)
        #expect(library.appleMusicSince == nil)
    }

    /// A first read slower than the Mac waits went out without the queue.
    /// Its re-send at the same revision brings the queue's controls with the
    /// songs (7 December 2026). Shuffle and repeat stay as sent, for
    /// Continue on iPhone.
    @Test func aSlowFirstReadSendsTheQueuesControlsWithItsSongs() throws {
        var p = PlaybackPublisher(revisions: RevisionCounter(lastPersisted: nil, now: Date(timeIntervalSince1970: 1000)))
        let firstOut = p.ingest(snap(), artworkID: nil, queue: nil)
        let first = try #require(firstOut)
        #expect(first.queueControls == nil && first.shuffled == nil)
        let upNext = [QueuedTrack(catalogID: "1000000994", title: "Ticket Hall", artist: "Polly Atlas", duration: 312)]
        let read = RemoteQueue(catalogID: nil, upNext: upNext, repeatMode: .all, shuffled: true, queueControls: true,
                               canShuffle: false, canRepeat: false)
        let resentOut = p.refreshingUpNext(from: read, trackID: track.trackID)
        let resent = try #require(resentOut)
        #expect(resent.revision == first.revision)
        #expect(resent.upNext == upNext && resent.queueControls == true)
        #expect(resent.canShuffle == false && resent.canRepeat == false)
        #expect(resent.shuffled == nil && resent.repeatMode == nil, "as sent")
    }

    /// In Autoplay Music won't change shuffle or repeat (7 December 2026):
    /// the phone dims its buttons as soon as it's told. A failed read of
    /// whether it can (nil) is no news.
    @Test func whetherMusicWillChangeShuffleOrRepeatIsSent() throws {
        var p = PlaybackPublisher(revisions: RevisionCounter(lastPersisted: nil, now: Date(timeIntervalSince1970: 1000)))
        let upNext = [QueuedTrack(catalogID: "1000000994", title: "Ticket Hall", artist: "Polly Atlas", duration: 312)]
        let able = RemoteQueue(catalogID: "1000000418", upNext: upNext, canShuffle: true, canRepeat: true)
        #expect(p.ingest(snap(), artworkID: nil, queue: able) != nil)
        let unknown = RemoteQueue(catalogID: "1000000418", upNext: upNext)
        #expect(p.ingest(snap(1001), artworkID: nil, queue: unknown) == nil, "unknown counts as able")
        let locked = RemoteQueue(catalogID: "1000000418", upNext: upNext, canShuffle: false, canRepeat: false)
        let lockedOut = p.ingest(snap(1002), artworkID: nil, queue: locked)
        let sent = try #require(lockedOut)
        #expect(sent.canShuffle == false && sent.canRepeat == false)
    }

    /// 17 November 2026: the phone needs these for Continue on iPhone.
    @Test func aChangeOfRepeatShuffleOrSourceOnTheSameSongIsSent() throws {
        var p = PlaybackPublisher(revisions: RevisionCounter(lastPersisted: nil, now: Date(timeIntervalSince1970: 1000)))
        let upNext = [QueuedTrack(catalogID: "1000000994", title: "Ticket Hall", artist: "Polly Atlas", duration: 312)]
        let place = PlaylistPlace(name: "Road Trip", count: 5, index: 1)
        let first = p.ingest(snap(), artworkID: nil, queue: RemoteQueue(catalogID: "1000000418", upNext: upNext, playlist: place, repeatMode: .off))
        #expect(first != nil)
        let repeating = p.ingest(snap(1001), artworkID: nil, queue: RemoteQueue(catalogID: "1000000418", upNext: upNext, playlist: place,
                                                                               repeatMode: .all))
        #expect(repeating?.repeatMode == .all)
        var shuffled = place
        shuffled.shuffled = true
        let reshuffled = p.ingest(snap(1001), artworkID: nil, queue: RemoteQueue(catalogID: "1000000418", upNext: upNext.reversed(),
                                                                                playlist: shuffled, repeatMode: .all))
        #expect(reshuffled?.playlist?.isShuffled == true)
        #expect(p.ingest(snap(1001), artworkID: nil, queue: RemoteQueue(catalogID: "1000000418", upNext: upNext, playlist: shuffled,
                                                                       repeatMode: .all)) == nil, "the same again is no change")
    }
}

/// The iTunes Search API, answering album searches from a fixed catalogue.
private final class FakeSearchAPI: Sendable {
    let searches = OSAllocatedUnfairLock<[String]>(initialState: [])
    let songs: [String: [ITunesCatalogArtwork.Song]]
    init(_ songs: [String: [ITunesCatalogArtwork.Song]]) { self.songs = songs }

    func fetch(_ url: URL) async throws -> Data {
        let term = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "term" }?.value ?? ""
        searches.withLock { $0.append(term) }
        let results = songs.first { term.localizedCaseInsensitiveContains($0.key) }?.value ?? []
        let json = results.map { s in
            #"{"kind":"song","trackName":"\#(s.trackName ?? "")","artistName":"\#(s.artistName ?? "")","collectionName":"\#(s.collectionName ?? "")","trackTimeMillis":\#(s.trackTimeMillis ?? 0),"trackId":\#(s.trackId ?? 0)}"#
        }
        return Data(#"{"results":[\#(json.joined(separator: ","))]}"#.utf8)
    }
}

private func catalogueSong(_ title: String, _ millis: Int, _ id: Int, album: String = "Hedgerows") -> ITunesCatalogArtwork.Song {
    ITunesCatalogArtwork.Song(trackName: title, artistName: "Rufus Kemble & The Semaphores", collectionName: album,
                              trackTimeMillis: millis, artworkUrl100: nil, trackId: id)
}

@Suite struct CatalogIDTests {
    private let hedgerows = FakeSearchAPI(["Hedgerows": [
        catalogueSong("Bramble Gate", 301_480, 1_700_000_001), catalogueSong("Sweethearts' Weekend", 205_707, 1_700_000_002),
        catalogueSong("Barley Moon", 296_000, 1_700_000_004),
    ]])

    private func query(_ title: String, _ seconds: Double, album: String = "Hedgerows") -> CatalogQuery {
        CatalogQuery(title: title, artist: "Rufus Kemble & The Semaphores & Noel Tarrant", album: album, duration: seconds)
    }

    @Test func findsAWholeAlbumInOneSearchAndRemembersIt() async {
        let catalogue = hedgerows
        let lookup = ITunesCatalogIDs(country: "AU", fetch: { try await catalogue.fetch($0) })
        let ids = await lookup.catalogIDs(for: [query("Bramble Gate", 301.5), query("Sweethearts' Weekend", 205.7), query("Not on it", 100)])
        #expect(ids == ["1700000001", "1700000002", nil])
        #expect(catalogue.searches.withLock { $0 } == ["Rufus Kemble Hedgerows"], "one search, by lead artist and album")
        _ = await lookup.catalogIDs(for: [query("Bramble Gate", 301.5), query("Barley Moon", 296)])
        #expect(catalogue.searches.withLock { $0.count } == 1, "the album is kept")
    }

    @Test func searchesAtMostFourAlbumsACallAndRetriesMissesLater() async {
        let catalogue = FakeSearchAPI([:])
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1000))
        let lookup = ITunesCatalogIDs(country: "AU", fetch: { try await catalogue.fetch($0) }, now: { clock.withLock { $0 } })
        let six = (1...6).map { query("Song \($0)", 200, album: "Album \($0)") }
        #expect(await lookup.catalogIDs(for: six).allSatisfy { $0 == nil })
        #expect(catalogue.searches.withLock { $0.count } == ITunesCatalogIDs.searchesPerCall)
        _ = await lookup.catalogIDs(for: six)
        #expect(catalogue.searches.withLock { $0.count } == 6, "the next call takes the rest; misses aren't searched again")
        clock.withLock { $0 += ITunesCatalogIDs.missRetry + 1 }
        _ = await lookup.catalogIDs(for: Array(six.prefix(1)))
        #expect(catalogue.searches.withLock { $0.count } == 7, "a miss is tried again after half an hour")
    }

    /// A failed search isn't a miss: after a burst of skips Apple's search
    /// can refuse for a while, and the song is in the catalogue (16 Nov 2026).
    @Test func aFailedSearchIsTriedAgainAfterAMinute() async {
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1000))
        let lookup = ITunesCatalogIDs(country: "AU", fetch: { _ in
            attempts.withLock { $0 += 1 }
            throw URLError(.badServerResponse)
        }, now: { clock.withLock { $0 } })
        let song = [query("Song", 200, album: "Album")]
        _ = await lookup.catalogIDs(for: song)
        _ = await lookup.catalogIDs(for: song)
        #expect(attempts.withLock { $0 } == 1, "not again straight away")
        clock.withLock { $0 += ITunesCatalogIDs.failureRetry + 1 }
        _ = await lookup.catalogIDs(for: song)
        #expect(attempts.withLock { $0 } == 2, "again after a minute, not half an hour")
    }
}

private struct FixedRemote: MusicRemoteReading {
    let answer: RemoteQueue
    func queue(current track: MusicTrack?) async -> RemoteQueue? { answer }
}

private actor ListedLookup: CatalogIDLookup {
    private(set) var asked: [CatalogQuery] = []
    func catalogIDs(for queries: [CatalogQuery]) async -> [String?] {
        asked += queries
        return queries.map { $0.title == "Unknown" ? nil : "id:\($0.title)" }
    }
}

private actor PlayingRemote: MusicRemoteReading, MusicRemotePlaying {
    private(set) var asked: [String] = []
    func queue(current track: MusicTrack?) async -> RemoteQueue? { RemoteQueue(catalogID: "1", upNext: [], playlist: PlaylistPlace(name: "Road Trip", count: 5, index: 1)) }
    func play(_ catalogID: String, in place: PlaylistPlace) async -> PlaylistPlayOutcome {
        asked.append(catalogID)
        return .played(index: place.index)
    }
}

@Suite struct CatalogFillingRemoteTests {
    /// The app wraps its client in this: Continue on Mac's playlist must
    /// still reach the client (it didn't, on the first try on 17 November 2026).
    @Test func passesPlaylistsThroughBothWays() async throws {
        let inner = PlayingRemote()
        let wrapped: any MusicRemoteReading = CatalogFillingRemote(remote: inner, lookup: ListedLookup())
        let player = try #require(wrapped as? any MusicRemotePlaying)
        #expect(await player.play("13", in: PlaylistPlace(name: "Road Trip", count: 5, index: 2)) == .played(index: 2))
        #expect(await inner.asked == ["13"])
        #expect(await wrapped.queue(current: nil)?.playlist == PlaylistPlace(name: "Road Trip", count: 5, index: 1))

        let readOnly = CatalogFillingRemote(remote: FixedRemote(answer: RemoteQueue(catalogID: "1", upNext: [])), lookup: ListedLookup())
        if case .failed = await readOnly.play("13", in: PlaylistPlace(name: "Road Trip", count: 5, index: 2)) {} else {
            Issue.record("a remote that can't play says so, and the companion plays the station")
        }
    }

    @Test func fillsTheCurrentSongAndUpNextWhereMusicGaveNoID() async throws {
        let remote = FixedRemote(answer: RemoteQueue(catalogID: nil, upNext: [
            QueuedTrack(catalogID: "1000000994", title: "Ticket Hall", artist: "Polly Atlas", album: "SFH", duration: 312),
            QueuedTrack(catalogID: nil, title: "Bramble Gate", artist: "Rufus Kemble", album: "Hedgerows", duration: 301),
            QueuedTrack(catalogID: nil, title: "Unknown", artist: "Nobody", album: nil, duration: 10),
        ]))
        let lookup = ListedLookup()
        let current = MusicTrack(title: "Hedgerows", artist: "Rufus Kemble", album: "Hedgerows", duration: 250, persistentID: "64E7403688CA3632")
        let queue = try #require(await CatalogFillingRemote(remote: remote, lookup: lookup).queue(current: current))
        #expect(queue.catalogID == "id:Hedgerows")
        #expect(queue.upNext.map(\.catalogID) == ["1000000994", "id:Bramble Gate", nil])
        #expect(await lookup.asked.map(\.title) == ["Hedgerows", "Bramble Gate", "Unknown"], "songs Music already identified aren't looked up")
    }

    @Test func asksNothingWhenMusicIdentifiedEverything() async {
        let remote = FixedRemote(answer: RemoteQueue(catalogID: "1", upNext: [QueuedTrack(catalogID: "2", title: "A", artist: "B", duration: 1)]))
        let lookup = ListedLookup()
        _ = await CatalogFillingRemote(remote: remote, lookup: lookup).queue(current: nil)
        #expect(await lookup.asked.isEmpty)
    }
}

// MARK: Playlists (17 November 2026)

/// A library with a playlist, as Music's remote protocol answered on 17
/// November 2026 (made-up songs): the library itself (`abpl`), one of
/// Music's own lists (`aePS`), "Road Trip" with five songs, and a smaller "Road Trip"
/// that doesn't have the song.
private enum Lists {
    static let aa: UInt32 = 52001
    static let aaPersistent: UInt64 = 0x2A3B_4C5D_6E7F_8091
    static let smallAA: UInt32 = 55391
    /// The current song (persistent 71F8…, catalogue 1000000418) is Road Trip's second.
    static let aaSongs: [(item: UInt32, catalog: UInt32)] = [(101, 11), (102, 1_000_000_418), (103, 13), (104, 14), (105, 15)]
    static let playlists = Fake.node("aply", Fake.u32("mstt", 200), Fake.node("mlcl",
        Fake.node("mlit", Fake.u32("miid", 62), Fake.u64("mper", 5), Fake.text("minm", "Library"), Fake.u32("abpl", 1), Fake.u32("mimc", 3312)),
        Fake.node("mlit", Fake.u32("miid", 50500), Fake.u64("mper", 77), Fake.text("minm", "Music"), Fake.u32("aePS", 6), Fake.u32("mimc", 3312)),
        Fake.node("mlit", Fake.u32("miid", aa), Fake.u64("mper", aaPersistent), Fake.text("minm", "Road Trip"), Fake.u32("mimc", 5)),
        Fake.node("mlit", Fake.u32("miid", smallAA), Fake.u64("mper", 0x1234), Fake.text("minm", "Road Trip"), Fake.u32("mimc", 2))))
    static func songs(_ list: [(item: UInt32, catalog: UInt32)]) -> Data {
        Fake.node("apso", Fake.u32("mstt", 200), Fake.node("mlcl", list.map {
            Fake.node("mlit", Fake.u32("mcti", $0.item), Fake.u32("aeSI", $0.catalog))
        }.reduce(Data(), +)))
    }
    /// Up Next: these places in this playlist, in this order.
    static func queue(_ playlist: UInt32, _ items: [UInt32]) -> Data {
        Fake.node("ceQR", Fake.u32("mstt", 200), Fake.node("mlcl", items.map { item in
            let spec = [61, playlist, item, 40000 + item].reduce(Data()) { data, word in data + withUnsafeBytes(of: word.bigEndian) { Data($0) } }
            return Fake.node("mlit", DMAPNode.encode("ceQs", spec), Fake.text("ceQn", "Song \(item)"), Fake.text("ceQr", "Artist"), Fake.u32("astm", 200_000))
        }.reduce(Data(), +)))
    }
    static func music(upNext: Data) -> FakeDACP {
        FakeDACP([("/login", 200, Fake.login),
                  ("/databases/61/containers/\(aa)/items", 200, songs(aaSongs)),
                  ("/databases/61/containers/\(smallAA)/items", 200, songs([(201, 11), (202, 12)])),
                  ("/databases/61/containers", 200, playlists),
                  ("/databases/61/items", 200, Fake.library), ("/databases", 200, Fake.databases),
                  ("/ctrl-int/1/playqueue-contents", 200, upNext),
                  ("/ctrl-int/1/playspec", 204, Data())])
    }
}

@Suite struct MusicRemotePlaylistTests {
    private let current = song("71F8D70086B0C8D9")

    @Test func namesThePlaylistWhenUpNextIsTheRestOfItInOrder() async throws {
        let queue = try #require(await client(Lists.music(upNext: Lists.queue(Lists.aa, [103, 104, 105]))).queue(current: current))
        #expect(queue.playlist == PlaylistPlace(name: "Road Trip", count: 5, index: 1))
        #expect(queue.upNext.count == 3)
    }

    @Test func noPlaylistWhenUpNextIsShuffledOrStartsWithSomethingElse() async throws {
        let shuffled = await client(Lists.music(upNext: Lists.queue(Lists.aa, [103, 105, 101]))).queue(current: current)
        #expect(shuffled?.playlist == nil)
        // Play Next put a song from the library ahead of the playlist.
        let added = await client(Lists.music(upNext: Lists.queue(62, [9]))).queue(current: current)
        #expect(added?.playlist == nil)
        // Up Next goes on from the playlist, but the song before it there isn't the current one.
        let elsewhere = await client(Lists.music(upNext: Lists.queue(Lists.aa, [104, 105]))).queue(current: current)
        #expect(elsewhere?.playlist == nil)
        #expect(elsewhere?.upNext.count == 2, "Up Next is still read")
    }

    /// Near a playlist's end, Up Next goes on with Autoplay's songs.
    @Test func namesThePlaylistNearItsEndToo() async throws {
        let music = Lists.music(upNext: Lists.queue(Lists.aa, [105]) )
        music.setAnswer("/databases/61/containers/\(Lists.aa)/items", 200,
                        Lists.songs([(101, 11), (102, 12), (103, 13), (104, 1_000_000_418), (105, 15)]))
        let autoplay = Fake.node("ceQR", Fake.u32("mstt", 200), Fake.node("mlcl",
            [(Lists.aa, UInt32(105)), (62, 9), (62, 10)].map { playlist, item in
                let spec = [61, playlist, item, 40000 + item].reduce(Data()) { $0 + withUnsafeBytes(of: $1.bigEndian) { Data($0) } }
                return Fake.node("mlit", DMAPNode.encode("ceQs", spec), Fake.text("ceQn", "Song \(item)"), Fake.text("ceQr", "Artist"), Fake.u32("astm", 200_000))
            }.reduce(Data(), +)))
        music.setAnswer("/ctrl-int/1/playqueue-contents", 200, autoplay)
        let queue = try #require(await client(music).queue(current: current))
        #expect(queue.playlist == PlaylistPlace(name: "Road Trip", count: 5, index: 3))
    }

    @Test func playsThePlaylistFromTheSongWithTheQuotesAsTheyAre() async throws {
        let music = Lists.music(upNext: Lists.queue(Lists.aa, [103]))
        let outcome = await client(music).play("13", in: PlaylistPlace(name: "Road Trip", count: 5, index: 2))
        #expect(outcome == .played(index: 2))
        let asked = try #require(music.asked.withLock { $0 }.first { $0.hasPrefix("/ctrl-int/1/playspec") })
        #expect(asked == "/ctrl-int/1/playspec?database-spec='dmap.itemid:61'&container-spec='dmap.persistentid:0x2a3b4c5d6e7f8091'"
            + "&container-item-spec='dmap.containeritemid:103'&session-id=850003812")
        // URLSession leaves the quotes alone: Music answers %27 with 500.
        let url = try #require(URL(string: "http://127.0.0.1:1\(asked)"))
        #expect(url.absoluteString.contains("'dmap.itemid:61'"))
    }

    @Test func findsTheSongNearbyAndSkipsASameNamedPlaylistWithoutIt() async throws {
        let music = Lists.music(upNext: Data())
        // Sent as the smaller Road Trip's size, so that one is tried first; it lacks song 14.
        let outcome = await client(music).play("14", in: PlaylistPlace(name: "Road Trip", count: 2, index: 0))
        #expect(outcome == .played(index: 3))
        #expect(music.asked.withLock { $0 }.contains { $0.contains("container-item-spec='dmap.containeritemid:104'") })
    }

    @Test func notHereWhenNoPlaylistOfThatNameHasTheSong() async throws {
        let music = Lists.music(upNext: Data())
        #expect(await client(music).play("99", in: PlaylistPlace(name: "Road Trip", count: 5, index: 0)) == .notHere)
        #expect(await client(music).play("13", in: PlaylistPlace(name: "Music", count: 3312, index: 0)) == .notHere, "Music's own lists don't count")
        #expect(await client(music).play("13", in: PlaylistPlace(name: "Elsewhere", count: 5, index: 0)) == .notHere)
        #expect(music.count("/ctrl-int/1/playspec") == 0)
    }

    @Test func aRefusalIsAFailure() async throws {
        let music = Lists.music(upNext: Data())
        music.setAnswer("/ctrl-int/1/playspec", 500, Data())
        let outcome = await client(music).play("13", in: PlaylistPlace(name: "Road Trip", count: 5, index: 2))
        #expect(outcome == .failed("Music answered playspec with 500"))
    }
}

// MARK: Albums (17 November 2026)

/// A library with a two-disc album. Music lists the album out of order, as
/// it did on 17 November 2026; `cue` counts by disc, then track.
private enum Albums {
    static let album: UInt64 = 4_242_424_242_424_242_424
    static let library = Fake.node("adbs", Fake.u32("mstt", 200), Fake.node("mlcl",
        Fake.node("mlit", Fake.u32("miid", 501), Fake.u64("mper", 0x0A), Fake.u32("aeSI", 21), Fake.u64("asai", album)),
        Fake.node("mlit", Fake.u32("miid", 502), Fake.u64("mper", 0x0B), Fake.u32("aeSI", 77))))   // no album
    /// (disc, track, catalogue) in the order Music lists them.
    static let listed: [(UInt32, UInt32, UInt32)] = [(2, 2, 22), (1, 3, 13), (2, 1, 21), (1, 1, 11), (1, 2, 12)]
    static let songs = Fake.node("adbs", Fake.u32("mstt", 200), Fake.node("mlcl", listed.map { disc, track, catalog in
        Fake.node("mlit", Fake.u32("asdn", disc), Fake.u32("astn", track), Fake.text("minm", "Song \(catalog)"), Fake.u32("aeSI", catalog))
    }.reduce(Data(), +)))
    static func music(cue status: Int = 204) -> FakeDACP {
        FakeDACP([("/login", 200, Fake.login),
                  ("/databases/61/containers/50500/items?type=music&query=", 200, songs),
                  ("/databases/61/containers", 200, Lists.playlists),
                  ("/databases/61/items", 200, library), ("/databases", 200, Fake.databases),
                  ("/ctrl-int/1/cue", status, Data())])
    }
    static func node(_ rows: [(UInt32, UInt32, UInt32)]) -> Data {
        Fake.node("adbs", Fake.u32("mstt", 200), Fake.node("mlcl", rows.map { disc, track, catalog in
            Fake.node("mlit", Fake.u32("asdn", disc), Fake.u32("astn", track), Fake.text("minm", "Song \(catalog)"), Fake.u32("aeSI", catalog))
        }.reduce(Data(), +)))
    }
}

private actor Calls {
    private(set) var count = 0
    func add() { count += 1 }
}

@Suite struct MusicRemoteAlbumTests {
    @Test func playsTheAlbumFromTheSongCountingByDiscThenTrack() async throws {
        let music = Albums.music()
        let calls = Calls()
        let outcome = await client(music).playAlbum("21", in: AlbumPlace(title: "A", count: 5, index: 3), beforeStart: { await calls.add() })
        #expect(outcome == .played(index: 3), "disc 2 track 1 comes after disc 1's three")
        #expect(await calls.count == 1, "shuffle goes off before Music is told")
        let asked = music.asked.withLock { $0 }.filter { $0.hasPrefix("/ctrl-int/1/cue") }
        #expect(asked == ["/ctrl-int/1/cue?command=clear&session-id=850003812",
                          "/ctrl-int/1/cue?command=play&query='daap.songalbumid:\(Albums.album)'&index=3&sort=album&session-id=850003812"])
        #expect(music.asked.withLock { $0 }.contains {
            $0.hasPrefix("/databases/61/containers/50500/items?type=music&query='daap.songalbumid:\(Albums.album)'&meta=")
        }, "the album's songs come from the library's own list")
    }

    /// 16 December 2026: Music's database also holds Apple Music songs that
    /// aren't in the library, some on the library's albums, and `cue` counts
    /// only the library's. Counted over the database, Continue on Mac started
    /// the album on a neighbour, twice, on a real Mac.
    @Test func countsOnlyTheLibrarysSongsAsCueDoes() async throws {
        let music = Albums.music()
        // The database has 1-3 too, a song that isn't in the library.
        music.setAnswer("/databases/61/items?type=music&query=", 200, Albums.node([(1, 1, 11), (1, 2, 12), (1, 3, 13), (2, 1, 21)]))
        music.setAnswer("/databases/61/containers/50500/items?type=music&query=", 200, Albums.node([(1, 1, 11), (1, 2, 12), (2, 1, 21)]))
        let outcome = await client(music).playAlbum("21", in: AlbumPlace(title: "A", count: 3, index: 2), beforeStart: {})
        #expect(outcome == .played(index: 2), "the third of the library's songs, not the database's fourth")
        #expect(music.asked.withLock { $0 }.filter { $0.hasPrefix("/ctrl-int/1/cue?command=play") }.first?.contains("&index=2&") == true)
        #expect(!music.asked.withLock { $0 }.contains { $0.hasPrefix("/databases/61/items?type=music&query=") }, "the database isn't asked")
    }

    /// A song the database has on the album but the library doesn't: Music
    /// can't cue it from the album, so it's the station, not a neighbour.
    @Test func aSongOnlyInTheDatabaseIsNotHere() async throws {
        let music = Albums.music()
        music.setAnswer("/databases/61/containers/50500/items?type=music&query=", 200, Albums.node([(1, 1, 11), (1, 2, 12)]))
        #expect(await client(music).playAlbum("21", in: AlbumPlace(title: "A", count: 2, index: 1), beforeStart: {}) == .notHere)
        #expect(music.count("/ctrl-int/1/cue") == 0)
    }

    @Test func withoutTheLibrarysListsTheDatabaseIsWhereToLook() async throws {
        let music = Albums.music()
        let ownOnly = Fake.node("aply", Fake.u32("mstt", 200), Fake.node("mlcl",
            Fake.node("mlit", Fake.u32("miid", 52001), Fake.u64("mper", 0x2A3B), Fake.text("minm", "Road Trip"), Fake.u32("mimc", 5))))
        music.setAnswer("/databases/61/containers", 200, ownOnly)
        music.setAnswer("/databases/61/items?type=music&query=", 200, Albums.songs)
        #expect(await client(music).playAlbum("21", in: AlbumPlace(title: "A", count: 5, index: 3), beforeStart: {}) == .played(index: 3))
    }

    @Test func persistentIDsComeFromMusicsTable() async throws {
        let remote = client(Albums.music())
        _ = await remote.playAlbum("21", in: AlbumPlace(title: "A", count: 5, index: 3), beforeStart: {})
        #expect(await remote.persistentIDs(forCatalogID: "21") == ["000000000000000A"])
        #expect(await remote.persistentIDs(forCatalogID: "999").isEmpty)
    }

    @Test func aSongNotOnALibraryAlbumIsNotHereAndNothingChanges() async throws {
        let music = Albums.music()
        let calls = Calls()
        #expect(await client(music).playAlbum("77", in: AlbumPlace(title: "A", count: 5, index: 0), beforeStart: { await calls.add() }) == .notHere)
        #expect(await client(music).playAlbum("999", in: AlbumPlace(title: "A", count: 5, index: 0), beforeStart: { await calls.add() }) == .notHere)
        #expect(await calls.count == 0, "shuffle left alone")
        #expect(music.count("/ctrl-int/1/cue") == 0)
    }

    @Test func aRefusalIsAFailure() async throws {
        let outcome = await client(Albums.music(cue: 500)).playAlbum("21", in: AlbumPlace(title: "A", count: 5, index: 3), beforeStart: {})
        #expect(outcome == .failed("Music answered cue with 500"))
    }
}

// MARK: Where the song plays from (17 November 2026)

/// Music's shuffle and repeat, as `playstatusupdate` gives them.
private func modes(shuffle: UInt32, repeat mode: UInt32) -> Data {
    DMAPNode.encode("cmst", children: [DMAPNode.encode("mstt", uint32: 200), DMAPNode.encode("cash", uint32: shuffle),
                                       DMAPNode.encode("carp", uint32: mode)])
}

/// A library whose current song (persistent 0A, catalogue 21) is on a
/// five-song album, with the playlists from `Lists`. Up Next entries name a
/// playlist (62 is the library itself, 0 none) and a library item.
private enum Sources {
    static let album: UInt64 = 4_242_424_242_424_242_424
    static let current = song("000000000000000A")
    static let library = Fake.node("adbs", Fake.u32("mstt", 200), Fake.node("mlcl",
        Fake.node("mlit", Fake.u32("miid", 501), Fake.u64("mper", 0x0A), Fake.u32("aeSI", 21), Fake.u64("asai", album))))
    /// (disc, track, catalogue, item) in the order Music lists them: 11, 12, 13, 21, 22 by disc and track.
    static let albumSongs = Fake.node("adbs", Fake.u32("mstt", 200), Fake.node("mlcl",
        [(2, 2, 22, 602), (1, 3, 13, 513), (2, 1, 21, 501), (1, 1, 11, 511), (1, 2, 12, 512)].map { (disc: UInt32, track: UInt32, catalog: UInt32, item: UInt32) in
            Fake.node("mlit", Fake.u32("miid", item), Fake.u32("asdn", disc), Fake.u32("astn", track), Fake.text("minm", "Song \(catalog)"),
                      Fake.u32("aeSI", catalog), Fake.text("asal", "Made-Up Album"), Fake.text("asar", "Made-Up Band"))
        }.reduce(Data(), +)))
    static func upNext(_ entries: [(playlist: UInt32, item: UInt32, artist: String)]) -> Data {
        Fake.node("ceQR", Fake.u32("mstt", 200), Fake.node("mlcl", entries.map { entry in
            let spec = [61, entry.playlist, entry.item, entry.item].reduce(Data()) { $0 + withUnsafeBytes(of: $1.bigEndian) { Data($0) } }
            return Fake.node("mlit", DMAPNode.encode("ceQs", spec), Fake.text("ceQn", "Song \(entry.item)"), Fake.text("ceQr", entry.artist),
                             Fake.u32("astm", 200_000))
        }.reduce(Data(), +)))
    }
    static func music(upNext: Data, shuffle: UInt32, repeat mode: UInt32 = 0) -> FakeDACP {
        FakeDACP([("/login", 200, Fake.login),
                  ("/ctrl-int/1/playstatusupdate", 200, modes(shuffle: shuffle, repeat: mode)),
                  ("/databases/61/containers/50500/items?type=music&query=", 200, albumSongs),
                  ("/databases/61/containers", 200, Lists.playlists),
                  ("/databases/61/items", 200, library), ("/databases", 200, Fake.databases),
                  ("/ctrl-int/1/playqueue-contents", 200, upNext),
                  ("/ctrl-int/1/cue", 204, Data())])
    }
}

@Suite struct MusicRemoteSourceTests {
    @Test func aShuffledPlaylistIsNamedWithTheSongsPlaceAndRepeat() async throws {
        let music = Lists.music(upNext: Lists.queue(Lists.aa, [104, 101, 105]))
        music.setAnswer("/ctrl-int/1/playstatusupdate", 200, modes(shuffle: 1, repeat: 2))
        let queue = try #require(await client(music).queue(current: song("71F8D70086B0C8D9")))
        #expect(queue.playlist == PlaylistPlace(name: "Road Trip", count: 5, index: 1, shuffled: true))
        #expect(queue.repeatMode == .all)
        #expect(queue.album == nil && queue.shuffledLibrary == nil && queue.fromAppleMusic == nil)
    }

    @Test func anAlbumInOrderIsNamedByDiscThenTrack() async throws {
        // A cue'd album plays from Music's own "Music" list (50500 here), as it did on 17 November 2026.
        let queue = try #require(await client(Sources.music(upNext: Sources.upNext([(50500, 602, "Made-Up Band")]), shuffle: 0, repeat: 1))
            .queue(current: Sources.current))
        #expect(queue.album == AlbumPlace(title: "Made-Up Album", artist: "Made-Up Band", count: 5, index: 3))
        #expect(queue.repeatMode == .one)
        #expect(queue.playlist == nil && queue.shuffledLibrary == nil)
    }

    @Test func anAlbumShuffledIsNamedShuffled() async throws {
        let queue = try #require(await client(Sources.music(upNext: Sources.upNext([(62, 512, "Made-Up Band"), (62, 602, "Made-Up Band"),
                                                                                      (62, 511, "Made-Up Band")]), shuffle: 1))
            .queue(current: Sources.current))
        #expect(queue.album == AlbumPlace(title: "Made-Up Album", artist: "Made-Up Band", count: 5, index: 3, shuffled: true))
        #expect(queue.shuffledLibrary == nil)
    }

    @Test func theWholeLibraryShuffledIsNamedButNotAnArtistShuffled() async throws {
        let library = try #require(await client(Sources.music(upNext: Sources.upNext([(62, 900, "One"), (62, 901, "Two"), (62, 902, "Three")]),
                                                              shuffle: 1)).queue(current: Sources.current))
        #expect(library.shuffledLibrary == true)
        #expect(library.album == nil)
        // One artist's songs, shuffled from the library: not the whole library.
        let artist = await client(Sources.music(upNext: Sources.upNext([(62, 900, "Artist"), (62, 901, "Artist"), (62, 902, "Artist")]),
                                                shuffle: 1)).queue(current: Sources.current)
        #expect(artist?.shuffledLibrary == nil)
        // The library in order (as Songs lists it) isn't named: Up Next covers it.
        let inOrder = await client(Sources.music(upNext: Sources.upNext([(62, 900, "One"), (62, 901, "Two")]), shuffle: 0))
            .queue(current: Sources.current)
        #expect(inOrder?.shuffledLibrary == nil && inOrder?.album == nil)
    }

    @Test func upNextFromNoPlaylistIsAppleMusic() async throws {
        let queue = try #require(await client(Sources.music(upNext: Sources.upNext([(0, 0, "A"), (0, 0, "B")]), shuffle: 0))
            .queue(current: Sources.current))
        #expect(queue.fromAppleMusic == true)
        #expect(queue.playlist == nil && queue.album == nil && queue.shuffledLibrary == nil)
        #expect(queue.repeatMode == .off)
        #expect(queue.shuffled == false, "the phone shuffles an Apple Music source as the Mac does")
    }

    @Test func withoutPlayModesTheQueueStillReads() async throws {
        let music = Sources.music(upNext: Sources.upNext([(62, 602, "Made-Up Band")]), shuffle: 0)
        music.setAnswer("/ctrl-int/1/playstatusupdate", 500, Data())
        let queue = try #require(await client(music).queue(current: Sources.current))
        #expect(queue.repeatMode == nil)
        #expect(queue.album?.index == 3, "taken as not shuffled")
    }

    @Test func playInLibraryCuesTheSongsAlbumAtTheSongWithShuffleOffFirst() async throws {
        let music = Sources.music(upNext: Data(), shuffle: 0)
        let calls = Calls()
        #expect(await client(music).playInLibrary("21", beforeStart: { await calls.add() }) == .played(index: 3))
        #expect(await calls.count == 1)
        #expect(music.asked.withLock { $0 }.filter { $0.hasPrefix("/ctrl-int/1/cue") }.last
            == "/ctrl-int/1/cue?command=play&query='daap.songalbumid:\(Sources.album)'&index=3&sort=album&session-id=850003812")
        #expect(await client(music).playInLibrary("99", beforeStart: { await calls.add() }) == .notHere)
        #expect(await calls.count == 1)
    }
}

// MARK: The queue's controls (7 December 2026)

@Suite struct MusicRemoteQueueControlTests {
    private func edits(_ music: FakeDACP) -> [String] {
        music.asked.withLock { $0 }.filter { $0.hasPrefix("/ctrl-int/1/playqueue-edit") || $0.hasPrefix("/ctrl-int/1/cue") }
    }

    private func music() -> FakeDACP {
        let music = standardMusic()
        music.setAnswer("/ctrl-int/1/playqueue-edit", 204, Data())
        music.setAnswer("/ctrl-int/1/cue", 204, Data())
        return music
    }

    @Test func playsTheSongWhereThePhoneSawIt() async {
        let music = music()
        #expect(await client(music).playUpNext(at: 1, title: "Not in the library", catalogID: nil) == .done)
        #expect(edits(music) == ["/ctrl-int/1/playqueue-edit?command=playnow&index=\(1 + MusicRemoteClient.playNowFirst)&session-id=850003812"])
    }

    /// A song that ends in between moves Up Next up by one.
    @Test func findsTheSongWhereItIsNow() async {
        let music = music()
        #expect(await client(music).playUpNext(at: 1, title: "ticket hall", catalogID: "1000000994") == .done)
        #expect(edits(music).first?.contains("index=\(0 + MusicRemoteClient.playNowFirst)&") == true)
    }

    @Test func saysUpNextHasChangedWhenTheSongHasGone() async {
        let music = music()
        #expect(await client(music).playUpNext(at: 0, title: "Small Hours", catalogID: nil) == .changed)
        #expect(await client(music).playUpNext(at: 0, title: "Ticket Hall", catalogID: "1000000001") == .changed,
                "the same title, another song")
        #expect(edits(music).isEmpty, "Music isn't told anything")
    }

    @Test func aRefusalIsAFailure() async {
        let music = music()
        music.setAnswer("/ctrl-int/1/playqueue-edit", 403, Data())
        #expect(await client(music).playUpNext(at: 0, title: "Ticket Hall", catalogID: nil) == .failed("Music answered playnow with 403"))
        #expect(await client(music).clearUpNext() == .failed("Music answered clear with 403"), "Up Next's own section (`main`) is cleared")
    }

    /// Measured on 7 December 2026: clearing Up Next's own section (`main`)
    /// empties it and leaves the song loaded; Autoplay's is left, as Music's
    /// own Clear leaves it.
    @Test func clearsUpNextsOwnSectionsButNotAutoplayOrTheHistory() async {
        let music = music()
        music.setAnswer("/ctrl-int/1/playqueue-contents", 200, Fake.node("ceQR", Fake.u32("mstt", 200), Fake.node("mlcl",
            Fake.node("ceQS",
                      Fake.node("mlit", Fake.u32("ceQk", 0x6869_7374), Fake.u32("ceQi", 0), Fake.u32("ceQm", 200)),
                      Fake.node("mlit", Fake.u32("ceQk", 0x6375_7272), Fake.u32("ceQi", 0), Fake.u32("ceQm", 1)),
                      Fake.node("mlit", Fake.u32("ceQk", 0x6D61_696E), Fake.u32("ceQi", 1), Fake.u32("ceQm", 9)),
                      Fake.node("mlit", Fake.u32("ceQk", 0x6175_746F), Fake.u32("ceQi", 10), Fake.u32("ceQm", 10))))))
        #expect(await client(music).clearUpNext() == .done)
        #expect(edits(music) == ["/ctrl-int/1/playqueue-edit?command=clear&mode=0x6d61696e&session-id=850003812"])
    }

    /// A station, measured on 7 December 2026: its next song in `main`,
    /// shuffle and repeat unavailable (`caas`, `caar` 1), no Autoplay.
    private func station(next: Bool) -> Data {
        let sections = [Fake.node("mlit", Fake.u32("ceQk", 0x6869_7374), Fake.u32("ceQi", 0), Fake.u32("ceQm", 200)),
                        Fake.node("mlit", Fake.u32("ceQk", 0x6375_7272), Fake.u32("ceQi", 0), Fake.u32("ceQm", 1))]
            + (next ? [Fake.node("mlit", Fake.u32("ceQk", 0x6D61_696E), Fake.u32("ceQi", 1), Fake.u32("ceQm", 1))] : [])
        // Music lists one song either way: the next, or once that's cleared,
        // the song playing, outside every section.
        return Fake.node("ceQR", Fake.u32("mstt", 200), Fake.node("mlcl", DMAPNode.encode("ceQS", children: sections),
            Fake.node("mlit", Fake.spec(item: 99999), Fake.text("ceQn", next ? "Harbour Lights" : "Paper Lanterns"), Fake.text("ceQr", "Nobody"))))
    }

    @Test func aStationsUpNextIsntCleared() async {
        let music = music()
        music.setAnswer("/ctrl-int/1/playqueue-contents", 200, station(next: true))
        music.setAnswer("/ctrl-int/1/playstatusupdate", 200,
                        Fake.node("cmst", Fake.u32("mstt", 200), Fake.u32("caas", 1), Fake.u32("caar", 1)))
        #expect(await client(music).clearUpNext() == .unavailable)
        #expect(edits(music).isEmpty, "clearing would end the station")
        music.setAnswer("/ctrl-int/1/playstatusupdate", 200,
                        Fake.node("cmst", Fake.u32("mstt", 200), Fake.u32("caas", 2), Fake.u32("caar", 6)))
        #expect(await client(music).clearUpNext() == .done, "a playlist with Autoplay off is cleared")
    }

    @Test func theSongPlayingListedOutsideEverySectionIsntUpNext() async throws {
        let music = music()
        music.setAnswer("/ctrl-int/1/playqueue-contents", 200, station(next: false))
        let queue = try #require(await client(music).queue(current: song("71f8d70086b0c8d9")))
        #expect(queue.upNext.isEmpty)
        music.setAnswer("/ctrl-int/1/playqueue-contents", 200, station(next: true))
        #expect(try #require(await client(music).queue(current: song("71f8d70086b0c8d9"))).upNext.map(\.title) == ["Harbour Lights"])
        #expect(MusicRemoteClient.isStation([], canShuffle: false) == false, "nothing to clear")
    }

    @Test func autoplayBeginsAfterUpNextsOwnSongs() {
        typealias Section = MusicRemoteClient.QueueSection
        let main = Section(key: 0x6D61_696E, start: 1, count: 9), auto = Section(key: 0x6175_746F, start: 10, count: 10)
        let history = Section(key: 0x6869_7374, start: 0, count: 200), current = Section(key: 0x6375_7272, start: 0, count: 1)
        #expect(MusicRemoteClient.autoplayFrom(in: [history, current, main, auto], upNext: 19) == 9)
        #expect(MusicRemoteClient.autoplayFrom(in: [history, current, auto], upNext: 10) == 0, "only Autoplay, as after a clear")
        #expect(MusicRemoteClient.autoplayFrom(in: [history, current, main], upNext: 9) == nil, "Autoplay is off")
        #expect(MusicRemoteClient.autoplayFrom(in: [current, Section(key: 0x6D61_696E, start: 1, count: 40), auto], upNext: 25) == nil,
                "Autoplay starts past what's read")
    }

    /// The app wraps its client: the queue's commands must reach it.
    @Test func theAppsWrapperPassesTheCommandsOn() async {
        let music = music()
        let wrapped = CatalogFillingRemote(remote: client(music), lookup: ListedLookup())
        #expect(await wrapped.playUpNext(at: 0, title: "Ticket Hall", catalogID: nil) == .done)
        #expect(await wrapped.clearUpNext() == .done)
        #expect(edits(music).count == 2)
    }

    @Test func locatesTheNearestCopyOfTheSong() {
        let songs = ["A", "B", "A", "Café"].map { QueuedTrack(catalogID: nil, title: $0, artist: "X", duration: 1) }
        #expect(MusicRemoteClient.locate(title: "A", catalogID: nil, near: 3, in: songs) == 2)
        #expect(MusicRemoteClient.locate(title: "a", catalogID: nil, near: 1, in: songs) == 0, "a tie goes to the earlier: songs move up")
        #expect(MusicRemoteClient.locate(title: "cafe", catalogID: nil, near: 0, in: songs) == 3)
        #expect(MusicRemoteClient.locate(title: "D", catalogID: nil, near: 0, in: songs) == nil)
    }

    /// The phone's Shuffle button shows Music's shuffle whatever the source;
    /// it used to come only for Apple Music outside the library.
    @Test func sendsShuffleWhateverTheSourceAndSaysItTakesTheControls() async throws {
        let music = music()
        music.setAnswer("/ctrl-int/1/playstatusupdate", 200, Fake.node("cmst", Fake.u32("mstt", 200), Fake.u32("cash", 1), Fake.u32("carp", 2)))
        let queue = try #require(await client(music).queue(current: song("71f8d70086b0c8d9")))
        #expect(queue.fromAppleMusic == nil)
        #expect(queue.shuffled == true)
        #expect(queue.repeatMode == .all)
        #expect(queue.queueControls == true)
        #expect(queue.canShuffle == nil && queue.canRepeat == nil, "Music didn't say")
    }

    /// `caas` and `caar` were 2 and 6 with a library playlist and 1 and 1
    /// in Autoplay, where Music changed neither (7 December 2026).
    @Test func saysWhetherMusicWillChangeShuffleAndRepeat() async throws {
        let music = music()
        func status(_ shuffles: UInt32, _ repeats: UInt32) -> Data {
            Fake.node("cmst", Fake.u32("mstt", 200), Fake.u32("cash", 0), Fake.u32("carp", 0), Fake.u32("caas", shuffles), Fake.u32("caar", repeats))
        }
        music.setAnswer("/ctrl-int/1/playstatusupdate", 200, status(1, 1))
        var queue = try #require(await client(music).queue(current: song("71f8d70086b0c8d9")))
        #expect(queue.canShuffle == false && queue.canRepeat == false)
        #expect(await client(music).modesAvailable() == (false, false))
        music.setAnswer("/ctrl-int/1/playstatusupdate", 200, status(2, 6))
        queue = try #require(await client(music).queue(current: song("71f8d70086b0c8d9")))
        #expect(queue.canShuffle == true && queue.canRepeat == true)
        #expect(await client(music).modesAvailable() == (true, true))
        music.setAnswer("/ctrl-int/1/playstatusupdate", 500, Data())
        #expect(await client(music).modesAvailable() == (nil, nil), "unknown: the Mac tries anyway")
    }

    @Test func aChangeInWhatMusicWillChangeIsANewContext() {
        var queue = RemoteQueue(catalogID: nil, upNext: [], canShuffle: true, canRepeat: true)
        let before = queue.context
        queue.canShuffle = false
        #expect(queue.context != before)
        queue.canShuffle = nil
        #expect(queue.context == before, "unknown counts as able")
    }
}
