import Foundation
import Testing
@testable import StandByKit

/// Hand-overs that carry a library playlist itself (17 November 2026).
private let aa = PlaylistPlace(name: "Road Trip", count: 123, index: 39)
private let aaHere = PlaylistPlace(name: "Road Trip", cloudID: "pl.u-Zx9yW8vU7tS6r", count: 123, index: 39)

private func playingFromAA(at place: PlaylistPlace = aa, state: PlaybackState = .playing) -> PlaybackMessage {
    var song = track()
    song.catalogID = "1000000418"
    var m = message(state: state, track: song)
    m.upNext = [QueuedTrack(catalogID: "1000000994", title: "Ticket Hall", artist: "Polly Atlas", duration: 312),
                QueuedTrack(catalogID: "1000000746", title: "Allotment", artist: "The Small Holdings", duration: 277),
                QueuedTrack(catalogID: "1000000555", title: "Third", artist: "Artist", duration: 200),
                QueuedTrack(catalogID: "1000000444", title: "Fourth", artist: "Artist", duration: 200)]
    m.playlist = place
    return m
}

@MainActor
@Suite struct ContinueOnIPhoneWithAPlaylistTests {
    private func ready(_ m: PlaybackMessage) async -> (Harness, Task<Void, Never>) {
        let h = Harness()
        let task = await h.run()
        await h.connected()
        await h.transport.emit(.playback(m))
        await eventually("the Mac's song seen") { h.model.canContinueOnPhone && h.controller.isActive }
        return (h, task)
    }

    @Test func playsTheMacsPlaylistItselfAndRemembersIt() async {
        let (h, task) = await ready(playingFromAA())
        defer { task.cancel() }
        h.clock.advance(42)
        let phone = FakePhoneMusic()
        phone.playsPlaylist = aaHere
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(phone.playlistAsked.first?.id == "1000000418")
        #expect(phone.playlistAsked.first?.place == aa)
        #expect(phone.playlistAsked.first?.position == 42)
        #expect(phone.asked.isEmpty, "the playlist, not the Mac's next songs")
        #expect(await h.transport.sent.map(\.kind) == [.pause])
        #expect(HandoverMemory.defaults(h.defaults).loadPlaylist() == aaHere, "kept for the way back")
        #expect(phone.stationSeeds.isEmpty, "83 songs still to come")
    }

    /// Home's animation lands when the music moves, not when the hand-over
    /// has finished pausing the Mac and adding a station (23 November 2026).
    @Test func arrivalComesOnceTheSongPlaysHereAndBeforeTheMacPauses() async {
        let (h, task) = await ready(playingFromAA())
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.playsPlaylist = aaHere
        var arrivals = 0
        var playedWhenArrived = false
        let outcome = await h.model.continueOnPhone(with: phone) {
            arrivals += 1
            playedWhenArrived = !phone.playlistAsked.isEmpty
        }
        #expect(outcome == .continued)
        #expect(arrivals == 1)
        #expect(playedWhenArrived)
    }

    /// Every hand-over goes in the Lock Screen Record with where it came from
    /// (23 November 2026).
    @Test func aHandOverIsRecordedWithItsSource() async {
        let (h, task) = await ready(playingFromAA())
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.playsPlaylist = aaHere
        #expect(await h.model.continueOnPhone(with: phone, from: .shortcuts) == .continued)
        let recent = LockScreenRecord.entries(in: WidgetSnapshot.defaults).prefix(20).map(\.message)
        #expect(recent.contains { $0.hasPrefix("Continue on iPhone from Shortcuts: continued in ") })
    }

    @Test func noArrivalWhenTheSongDoesntStartHere() async {
        let (h, task) = await ready(playingFromAA())
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.starts = false
        var arrivals = 0
        let outcome = await h.model.continueOnPhone(with: phone) { arrivals += 1 }
        #expect(outcome == .didNotStart)
        #expect(arrivals == 0)
        #expect(await h.transport.sent.isEmpty, "the Mac plays on")
    }

    @Test func theMacsNextSongsWhenThePlaylistIsntHere() async {
        let (h, task) = await ready(playingFromAA())
        defer { task.cancel() }
        HandoverMemory.defaults(h.defaults).savePlaylist(aaHere)
        let phone = FakePhoneMusic()
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(phone.playlistAsked.count == 1)
        #expect(phone.asked.first?.ids == ["1000000418", "1000000994", "1000000746", "1000000555", "1000000444"])
        #expect(HandoverMemory.defaults(h.defaults).loadPlaylist() == nil, "an old playlist isn't kept")
        #expect(HandoverMemory.defaults(h.defaults).loadQueued() == phone.asked.first?.ids, "the queued songs are kept for the way back")
    }

    @Test func playingTheMacsPlaylistForgetsTheQueuedSongs() async {
        let (h, task) = await ready(playingFromAA())
        defer { task.cancel() }
        HandoverMemory.defaults(h.defaults).saveQueued(["1"])
        let phone = FakePhoneMusic()
        phone.playsPlaylist = aaHere
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(HandoverMemory.defaults(h.defaults).loadQueued() == nil)
    }

    @Test func aStationFollowsThePlaylistsLastSongs() async {
        let nearTheEnd = PlaylistPlace(name: "Road Trip", count: 123, index: 121)
        let (h, task) = await ready(playingFromAA(at: nearTheEnd))
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.playsPlaylist = nearTheEnd
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(phone.stationSeeds == ["1000000418"], "one song left, then the song's station")
    }

    @Test func anUnusablePlaceIsIgnored() async {
        let (h, task) = await ready(playingFromAA(at: PlaylistPlace(name: "Road Trip", count: 3, index: 9)))
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.playsPlaylist = aaHere
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(phone.playlistAsked.isEmpty)
        #expect(phone.asked.count == 1)
    }

    // MARK: Shuffled, albums, the library, Apple Music, repeat (17 November 2026)

    @Test func aShuffledPlaylistPlaysShuffledHereWithTheMacsRepeat() async {
        let shuffled = PlaylistPlace(name: "Road Trip", count: 123, index: 121, shuffled: true)
        var m = playingFromAA(at: shuffled)
        m.repeatMode = .all
        let (h, task) = await ready(m)
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.playsPlaylist = shuffled
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(phone.playlistAsked.first?.place == shuffled)
        #expect(phone.asked.isEmpty)
        #expect(phone.stationSeeds.isEmpty, "shuffled, the whole playlist is still to come")
        #expect(phone.repeatsSet == [.all])
    }

    @Test func theAlbumContinueOnIPhoneStartedIsRemembered() async throws {
        let album = AlbumPlace(title: "Made-Up Album", artist: "Made-Up Band", count: 10, index: 2, shuffled: true)
        var m = playingFromAA()
        m.playlist = nil
        m.album = album
        let (h, task) = await ready(m)
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.playsAlbum = album
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(HandoverMemory.defaults(h.defaults).loadAlbum() == album, "kept for the way back")
        // Anything else Continue on iPhone does forgets it.
        let (h2, task2) = await ready(playingFromAA())
        defer { task2.cancel() }
        HandoverMemory.defaults(h2.defaults).saveAlbum(album)
        let other = FakePhoneMusic()
        other.playsPlaylist = aaHere
        #expect(await h2.model.continueOnPhone(with: other) == .continued)
        #expect(HandoverMemory.defaults(h2.defaults).loadAlbum() == nil)
    }

    @Test func theMacsAlbumPlaysHere() async {
        let album = AlbumPlace(title: "Made-Up Album", artist: "Made-Up Band", count: 10, index: 2)
        var m = playingFromAA()
        m.playlist = nil
        m.album = album
        let (h, task) = await ready(m)
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.playsAlbum = album
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(phone.albumPlayAsked.map(\.id) == ["1000000418"])
        #expect(phone.asked.isEmpty && phone.playlistAsked.isEmpty)
        #expect(phone.repeatsSet.isEmpty, "the Mac sent no repeat")
        // Not here: the Mac's next songs.
        let (h2, task2) = await ready(m)
        defer { task2.cancel() }
        let missing = FakePhoneMusic()
        #expect(await h2.model.continueOnPhone(with: missing) == .continued)
        #expect(missing.asked.count == 1)
    }

    @Test func theMacsLibraryShuffledPlaysTheSongThenTheLibraryHere() async {
        var m = playingFromAA()
        m.playlist = nil
        m.shuffledLibrary = true
        let (h, task) = await ready(m)
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.playsLibrary = true
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(phone.libraryAsked == ["1000000418"])
        #expect(phone.asked.isEmpty)
        #expect(phone.stationSeeds.isEmpty)
    }

    @Test func appleMusicOnTheMacIsLookedUpInRecentlyPlayed() async {
        var m = playingFromAA()
        m.playlist = nil
        m.fromAppleMusic = true
        m.shuffled = true
        let (h, task) = await ready(m)
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.playsFromAppleMusic = .playlist(PlaylistPlace(name: "Today", cloudID: "pl.5e6f7a8b9c0d", count: 50, index: 5, shuffled: true))
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(phone.appleMusicAsked.count == 1)
        #expect(phone.appleMusicAsked.first?.shuffled == true)
        #expect(phone.appleMusicAsked.first?.allowStation == false, "four songs ahead on the Mac: not a station")
        #expect(phone.appleMusicAsked.first?.following == m.upNext,
                "the Mac's next songs go along, so an album that merely has the song isn't taken for the playlist")
        #expect(phone.appleMusicAsked.first?.title == "Song", "and the song's title, for a playlist that lists it under another ID")
        #expect(phone.asked.isEmpty)
    }

    /// 26 November 2026: the Mac two songs from the end of an Apple Music
    /// album, with Autoplay's songs after them. The album plays here, then
    /// the Mac's next songs, in its order, as they would have on the Mac.
    private func nearTheEndOfAnAppleMusicAlbum(shuffled: Bool = false) -> PlaybackMessage {
        var m = playingFromAA()
        m.playlist = nil
        m.fromAppleMusic = true
        m.shuffled = shuffled
        m.upNext = [QueuedTrack(catalogID: "2000000011", title: "Album Eleven", artist: "Made-Up Band", duration: 312),
                    QueuedTrack(catalogID: "2000000012", title: "Album Twelve", artist: "Made-Up Band", duration: 277),
                    QueuedTrack(catalogID: nil, title: "Autoplay One", artist: "Band", duration: 200),
                    QueuedTrack(catalogID: "2000000102", title: "Autoplay Two", artist: "Artist", duration: 200)]
        return m
    }

    private let albumNearItsEnd = AppleMusicSource.album(AlbumPlace(title: "Made-Up Album", artist: "Made-Up Band", count: 12, index: 9),
                                                         id: "1440000001")

    @Test func theMacsSongsAfterAnAppleMusicAlbumFollowItHere() async {
        let (h, task) = await ready(nearTheEndOfAnAppleMusicAlbum())
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.catalog = [CatalogCandidate(id: "901", title: "Autoplay One", artist: "Band", duration: 200)]
        phone.playsFromAppleMusic = albumNearItsEnd
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(phone.asked.isEmpty, "the album itself, not a list of the Mac's songs")
        #expect(phone.appended == [["901", "2000000102"]],
                "after the album's last two songs, the Mac's next ones, found here where the Mac has no ID")
        #expect(phone.stationSeeds.isEmpty, "four songs to come")
        #expect(h.model.log.contains { $0.message == "Continue on iPhone: then the Mac's next 2 songs, after the album" })
    }

    @Test func withoutTheMacsLaterSongsAStationFollowsTheAlbum() async {
        let (h, task) = await ready(nearTheEndOfAnAppleMusicAlbum())
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.playsFromAppleMusic = albumNearItsEnd
        phone.appends = 0
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(phone.appended.count == 1)
        #expect(phone.stationSeeds == ["1000000418"], "two songs left, then the song's station")
        #expect(h.model.log.contains { $0.message == "Continue on iPhone: couldn't add the Mac's songs after the album" })
    }

    @Test func aShuffledOrRoomyListHasNothingAddedAfterIt() async {
        // Shuffled, the Mac's next songs are the album's own, in no order.
        let (h, task) = await ready(nearTheEndOfAnAppleMusicAlbum(shuffled: true))
        defer { task.cancel() }
        let shuffled = FakePhoneMusic()
        shuffled.playsFromAppleMusic = .album(AlbumPlace(title: "Made-Up Album", artist: "Made-Up Band", count: 12, index: 9, shuffled: true),
                                              id: "1440000001")
        #expect(await h.model.continueOnPhone(with: shuffled) == .continued)
        #expect(shuffled.appended.isEmpty)
        // A playlist with more songs left than the Mac sent.
        let (h2, task2) = await ready(nearTheEndOfAnAppleMusicAlbum())
        defer { task2.cancel() }
        let roomy = FakePhoneMusic()
        roomy.playsFromAppleMusic = .playlist(PlaylistPlace(name: "Today", cloudID: "pl.5e6f7a8b9c0d", count: 50, index: 5))
        #expect(await h2.model.continueOnPhone(with: roomy) == .continued)
        #expect(roomy.appended.isEmpty)
    }

    /// The log says why recently played didn't do: before 26 November 2026
    /// it said only that Apple Music didn't list what the Mac plays from,
    /// even when it had, and the album hadn't started.
    @Test func whyAppleMusicDidntPlayTheMacsListGoesInTheLog() async {
        let (h, task) = await ready(nearTheEndOfAnAppleMusicAlbum())
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.appleMusicNotes = ["recently played has a library album whose next songs aren't the Mac's", "the album didn't start here"]
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        let log = h.model.log.map(\.message)
        #expect(log.contains("Continue on iPhone: recently played has a library album whose next songs aren't the Mac's"))
        #expect(log.contains("Continue on iPhone: the album didn't start here"))
        #expect(phone.asked.count == 1, "then the Mac's next songs")
    }

    /// 25 November 2026: a Mac playing an Apple Music playlist had catalogue
    /// IDs for only the songs in its library, 9 of its 18 next songs, and the
    /// phone queued just those 9 when recently played didn't list the playlist.
    @Test func theMacsNextSongsWithoutCatalogueIDsAreFoundHere() async {
        var m = message(state: .playing)   // "Song" by "Artist", 200 s, no catalogue ID: outside the Mac's library
        m.fromAppleMusic = true
        m.upNext = [QueuedTrack(catalogID: nil, title: "Outside One", artist: "Band", duration: 200),
                    QueuedTrack(catalogID: "1000000994", title: "Ticket Hall", artist: "Polly Atlas", duration: 312),
                    QueuedTrack(catalogID: nil, title: "Outside Two", artist: "Band & Friend", duration: 180),
                    QueuedTrack(catalogID: nil, title: "Nowhere", artist: "Band", duration: 150)]
        let (h, task) = await ready(m)
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.catalog = [CatalogCandidate(id: "777", title: "Song", artist: "Artist", duration: 200),
                         CatalogCandidate(id: "901", title: "Outside One", artist: "Band", duration: 200),
                         CatalogCandidate(id: "902", title: "Outside Two", artist: "Band & Friend", duration: 181)]
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(phone.appleMusicAsked.first?.id == "777", "recently played is tried first")
        #expect(phone.asked.first?.ids == ["777", "901", "1000000994", "902"],
                "in the Mac's order, with what the phone found; one it can't find is left out")
        #expect(Set(phone.searches) == ["Song Artist", "Outside One Band", "Outside Two Band & Friend", "Nowhere Band"])
    }

    @Test func aStationOnTheMacFollowsTheSongHereAndRecentlyPlayedLaggingFallsBack() async {
        var m = playingFromAA()
        m.playlist = nil
        m.fromAppleMusic = true
        m.upNext = Array(m.upNext!.prefix(1))   // a station lists one song ahead
        let (h, task) = await ready(m)
        defer { task.cancel() }
        let phone = FakePhoneMusic()
        phone.playsFromAppleMusic = .station(StationPlace(id: "ra.100004166", name: "Made-Up Radio"))
        #expect(await h.model.continueOnPhone(with: phone) == .continued)
        #expect(phone.appleMusicAsked.first?.allowStation == true)
        #expect(phone.stationSeeds.isEmpty, "the Mac's station follows, not the song's")

        // Started on the Mac under a minute ago: recently played may still name the one before.
        var fresh = m
        fresh.appleMusicSince = Date().addingTimeInterval(-10)
        let (h3, task3) = await ready(fresh)
        defer { task3.cancel() }
        let early = FakePhoneMusic()
        early.playsFromAppleMusic = .station(StationPlace(id: "ra.100004166", name: "Made-Up Radio"))
        _ = await h3.model.continueOnPhone(with: early)
        #expect(early.appleMusicAsked.first?.allowStation == false)

        let (h2, task2) = await ready(m)
        defer { task2.cancel() }
        let lagging = FakePhoneMusic()
        #expect(await h2.model.continueOnPhone(with: lagging) == .continued)
        #expect(lagging.asked.first?.ids == ["1000000418", "1000000994"], "the Mac's next songs")
        #expect(lagging.stationSeeds == ["1000000418"], "then the song's station")
    }
}

/// Continue on Mac through the relay, as the hand-back and Shortcuts do.
@MainActor
@Suite struct ContinueOnMacWithAPlaylistTests {
    private func mac(_ playback: PlaybackMessage) -> SessionState {
        SessionState(sessionID: "s1", mac: PairedMac(id: "a", name: "Studio Mac"), macConnected: true, playback: playback, attributes: nil)
    }

    private func macPlays(_ catalogID: String, title: String = "Song Sixty", at elapsed: TimeInterval = 61.5) -> SessionState {
        var song = TrackMetadata(id: "t9", title: title, artist: "Artist", album: "Album", duration: 279, artworkID: nil)
        song.catalogID = catalogID
        var playback = message(revision: 2, state: .playing, track: song)
        playback.elapsedTime = elapsed
        return mac(playback)
    }

    private func phone(_ catalogID: String, playlist: PlaylistPlace?) -> FakePhoneMusic {
        let phone = FakePhoneMusic()
        phone.current = PhoneNowPlaying(catalogID: catalogID, position: 61, isPlaying: true, title: "Song Sixty")
        phone.playlistHere = playlist
        return phone
    }

    private func handBack(_ relay: FakeRelay, _ phone: FakePhoneMusic, remembering: PlaylistPlace? = nil,
                          rememberingAlbum: AlbumPlace? = nil) async throws -> SendBackOutcome {
        let clock = MutableClock()
        let memory = HandoverMemory(load: { nil }, save: { _ in }, loadPlaylist: { remembering }, savePlaylist: { _ in },
                                    loadAlbum: { rememberingAlbum })
        let remote = MacRemote(client: relay, gate: HandoverGate(), now: { clock.now }, sleep: { clock.advance($0) }, memory: memory)
        try await remote.read()
        return await remote.handover().sendBackToMac(with: phone)
    }

    @Test func aSongOutsideTheMacsQueueGoesWithThePhonesPlaylist() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setNext(macPlays("100000724"))
        let here = PlaylistPlace(name: "Road Trip", cloudID: "pl.u-Zx9yW8vU7tS6r", count: 123, index: 59)
        let phone = phone("100000724", playlist: here)
        #expect(try await handBack(relay, phone, remembering: aaHere) == .sentBack)
        let sent = await relay.sent.map(\.command)
        #expect(sent.map(\.kind) == [.playStation])
        #expect(sent.first?.playlist == here)
        #expect(sent.first?.catalogID == "100000724" && sent.first?.position == 61 && sent.first?.title == "Song Sixty")
        #expect(phone.remembered == [aaHere], "the playlist Continue on iPhone started is offered too")
        #expect(phone.pauses == 1)
    }

    @Test func farIntoTheMacsQueueThePlaylistBeatsSkipping() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setNext(macPlays("1000000444", title: "Fourth"))
        let phone = phone("1000000444", playlist: PlaylistPlace(name: "Road Trip", count: 123, index: 43))
        phone.current?.title = "Fourth"
        #expect(try await handBack(relay, phone) == .sentBack)
        #expect(await relay.sent.map(\.command.kind) == [.playStation], "one command instead of four skips")
    }

    @Test func aFewSongsOnTheMacSkipsAsBefore() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        var two = macPlays("1000000746", title: "Allotment")
        two.playback?.revision = 2
        await relay.setNext(two)
        let phone = phone("1000000746", playlist: aaHere)
        phone.current?.title = "Allotment"
        #expect(try await handBack(relay, phone) == .sentBack)
        #expect(await relay.sent.map(\.command.kind) == [.next, .next, .seek, .play], "the Mac's queue is the same playlist")
    }

    /// The Mac has the song, but in another queue, as after the song's
    /// station: the phone's playlist goes instead (a six-song playlist, 17 November 2026).
    @Test func theSongInAnotherQueueOnTheMacStillGoesWithThePhonesPlaylist() async throws {
        var stationOnTheMac = playingFromAA(state: .paused)
        stationOnTheMac.playlist = nil
        stationOnTheMac.track?.catalogID = "1000048185"
        let relay = FakeRelay(mac(stationOnTheMac))
        await relay.setNext(macPlays("1000048185", title: "Song Three"))   // where the phone is: no seek from here
        let sunday = PlaylistPlace(name: "Sunday", count: 6, index: 2)
        let phone = phone("1000048185", playlist: sunday)
        phone.current?.title = "Song Three"
        #expect(try await handBack(relay, phone) == .sentBack)
        let sent = await relay.sent.map(\.command)
        #expect(sent.map(\.kind) == [.playStation])
        #expect(sent.first?.playlist == sunday)
    }

    // MARK: Albums (17 November 2026)

    private static let album = AlbumPlace(title: "Album", artist: "Artist", count: 12, index: 5)

    @Test func withoutAPlaylistTheSongGoesWithItsAlbum() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setNext(macPlays("100000724"))
        let phone = phone("100000724", playlist: nil)
        phone.albumHere = Self.album
        #expect(try await handBack(relay, phone) == .sentBack)
        let sent = await relay.sent.map(\.command)
        #expect(sent.map(\.kind) == [.playStation])
        #expect(sent.first?.album == Self.album)
        #expect(sent.first?.playlist == nil)
    }

    @Test func theRememberedAlbumIsOfferedOnTheWayBack() async throws {
        let album = AlbumPlace(title: "Made-Up Album", artist: "Made-Up Band", count: 10, index: 2, shuffled: true)
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setNext(macPlays("100000724"))
        let back = phone("100000724", playlist: nil)
        back.albumHere = album
        #expect(try await handBack(relay, back, rememberingAlbum: album) == .sentBack)
        #expect(back.rememberedAlbums == [album], "the remembered album is offered")
    }

    @Test func aPausedPhoneSaysItsPositionIsntMovingOn() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setNext(macPlays("100000724"))
        let paused = phone("100000724", playlist: nil)
        paused.current?.isPlaying = false
        #expect(try await handBack(relay, paused) == .sentBack)
        #expect(await relay.sent.map(\.command).first?.positionIsPaused == true)

        let relay2 = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay2.setNext(macPlays("100000724"))
        #expect(try await handBack(relay2, phone("100000724", playlist: nil)) == .sentBack)
        #expect(await relay2.sent.map(\.command).first?.positionIsPaused == nil, "a playing phone leaves it out")
    }

    @Test func aPlaylistMeansTheAlbumIsntLookedUp() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setNext(macPlays("100000724"))
        let phone = phone("100000724", playlist: aaHere)
        phone.albumHere = Self.album
        #expect(try await handBack(relay, phone) == .sentBack)
        let sent = await relay.sent.map(\.command)
        #expect(sent.first?.playlist == aaHere && sent.first?.album == nil)
        #expect(phone.albumAsks == 0)
    }

    /// 16 December 2026: a wrong album index started a neighbour on the Mac,
    /// and the hand-over was reported done. Another song of the album or
    /// playlist asked for isn't the song: nothing here is paused.
    @Test func anotherSongOfTheAlbumAskedForIsNotAHandOver() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        var neighbour = macPlays("100000725", title: "Song Sixty-One")
        neighbour.playback?.album = AlbumPlace(title: "Album", artist: "Artist", count: 12, index: 6)
        neighbour.playback?.playlist = nil
        await relay.setNext(neighbour)
        let phone = phone("100000724", playlist: nil)
        phone.albumHere = Self.album
        #expect(try await handBack(relay, phone) == .macPlaysOther)
        #expect(phone.pauses == 0, "the song plays on here")
    }

    @Test func anotherSongOfThePlaylistAskedForIsNotAHandOver() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        let here = PlaylistPlace(name: "Sunday Best", count: 30, index: 9)
        var neighbour = macPlays("100000725", title: "Song Sixty-One")
        neighbour.playback?.playlist = PlaylistPlace(name: "Sunday Best", count: 30, index: 10)
        await relay.setNext(neighbour)
        let phone = phone("100000724", playlist: here)
        #expect(try await handBack(relay, phone) == .macPlaysOther)
        #expect(phone.pauses == 0)
    }

    /// An older Mac didn't find the album and played the song's station,
    /// which started on another album's song.
    @Test func anAlbumsStationFallbackIsNotTheSong() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        var station = macPlays("100000725", title: "Song Sixty-One")
        station.playback?.playlist = nil
        station.playback?.album = nil
        station.playback?.track?.album = "Another Album"
        await relay.setNext(station)
        let phone = phone("100000724", playlist: nil)
        phone.albumHere = Self.album
        #expect(try await handBack(relay, phone) == .macRefused)
        #expect(phone.pauses == 0)
    }

    /// A Mac that says it started its library at the song (16 December 2026):
    /// any other song is not the hand-over, even one it doesn't place in an
    /// album or playlist, so the phone plays on and nothing is reported done.
    @Test func whenTheMacStartedAtTheSongOnlyThatSongCounts() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setStartsAtTheSong()
        var other = macPlays("100000725", title: "Song Sixty-One")
        other.playback?.playlist = nil
        other.playback?.album = nil
        other.playback?.track?.album = "Another Album"
        await relay.setNext(other)
        let phone = phone("100000724", playlist: nil)
        phone.albumHere = Self.album
        #expect(try await handBack(relay, phone) == .macPlaysOther)
        #expect(phone.pauses == 0, "the song plays on here")

        // The song itself still arrives as before.
        let right = FakeRelay(mac(playingFromAA(state: .paused)))
        await right.setStartsAtTheSong()
        await right.setNext(macPlays("100000724"))
        let again = self.phone("100000724", playlist: nil)
        again.albumHere = Self.album
        #expect(try await handBack(right, again) == .sentBack)
        #expect(again.pauses == 1)
    }

    /// From a Mac that doesn't say, another song of the album asked for,
    /// known by the song's own album: not taken for a station.
    @Test func anotherSongOfTheAlbumFromAnOlderMacIsNotAHandOver() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        var neighbour = macPlays("100000725", title: "Song Sixty-One")
        neighbour.playback?.playlist = nil
        neighbour.playback?.album = nil
        neighbour.playback?.track?.album = "album"
        await relay.setNext(neighbour)
        let phone = phone("100000724", playlist: nil)
        phone.albumHere = Self.album
        #expect(try await handBack(relay, phone) == .macPlaysOther)
        #expect(phone.pauses == 0)
    }

    /// The Mac's answer to `playStation` is lost (final review, 16 December
    /// 2026): the phone carries on as for an older Mac, and another song of
    /// the album asked for still isn't the hand-over.
    @Test func aLostAnswerThenAnotherSongOfTheAlbumIsNotAHandOver() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.loseTheAck()
        var neighbour = macPlays("100000725", title: "Song Sixty-One")
        neighbour.playback?.album = AlbumPlace(title: "Album", artist: "Artist", count: 12, index: 6)
        neighbour.playback?.playlist = nil
        await relay.setNext(neighbour)
        let phone = phone("100000724", playlist: nil)
        phone.albumHere = Self.album
        #expect(try await handBack(relay, phone) == .macPlaysOther)
        #expect(phone.pauses == 0, "the song plays on here")
    }

    /// Music shows another song for a moment, then the one asked for: the
    /// phone waits for it, rather than giving up at the first wrong song.
    @Test func aWrongSongThenTheRightOneIsTheHandOver() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setStartsAtTheSong()
        var neighbour = macPlays("100000725", title: "Song Sixty-One")
        neighbour.playback?.playlist = nil
        await relay.setAfterCommand([neighbour, neighbour, neighbour, macPlays("100000724")])
        let phone = phone("100000724", playlist: nil)
        phone.albumHere = Self.album
        #expect(try await handBack(relay, phone) == .sentBack)
        #expect(phone.pauses == 1)
    }

    /// The Mac played the album, the phone took its next songs: coming back
    /// a song on, the Mac skips ahead in its own queue, which is the album.
    @Test func anAlbumRoundTripSkipsAheadInTheMacsQueue() async throws {
        var albumOnTheMac = playingFromAA(state: .paused)
        albumOnTheMac.playlist = nil
        let relay = FakeRelay(mac(albumOnTheMac))
        var next = macPlays("1000000994", title: "Ticket Hall")
        next.playback?.track?.album = "Album"
        await relay.setNext(next)
        let phone = phone("1000000994", playlist: nil)
        phone.current?.title = "Ticket Hall"
        phone.albumHere = Self.album
        #expect(try await handBack(relay, phone) == .sentBack)
        #expect(await relay.sent.map(\.command.kind) == [.next, .seek, .play], "the Mac's queue is the album")
    }

    // MARK: Apple Music, stations, the library and repeat (17 November 2026)

    private func handBack(_ relay: FakeRelay, _ phone: FakePhoneMusic, addsToLibrary: Bool) async throws -> SendBackOutcome {
        try await library(relay, phone, preference: addsToLibrary ? .add : .station).outcome
    }

    /// The setting, and what Remember my choice saved.
    @MainActor final class Setting {
        var preference: LibraryPreference
        var saved: [LibraryPreference] = []
        init(_ preference: LibraryPreference) { self.preference = preference }
    }

    /// Continue on Mac with the library setting, and someone to ask when given.
    private func library(_ relay: FakeRelay, _ phone: FakePhoneMusic, preference: LibraryPreference = .ask,
                         setting: Setting? = nil, from source: HandoverSource = .app,
                         ask: LibraryAsker? = nil, record: UserDefaults? = nil) async throws -> (outcome: SendBackOutcome, handover: Handover) {
        let clock = MutableClock()
        let setting = setting ?? Setting(preference)
        let memory = HandoverMemory(load: { nil }, save: { _ in }, libraryPreference: { setting.preference },
                                    saveLibraryPreference: { setting.preference = $0; setting.saved.append($0) })
        let remote = MacRemote(client: relay, gate: HandoverGate(), now: { clock.now }, sleep: { clock.advance($0) }, memory: memory)
        try await remote.read()
        var handover = remote.handover()
        if let record { handover.widgetDefaults = record }
        return (await handover.sendBackToMac(with: phone, from: source, askLibrary: ask), handover)
    }

    private static let online = PlaylistPlace(name: "Today", cloudID: "pl.5e6f7a8b9c0d", count: 50, index: 5)

    @Test func anAppleMusicPlaylistIsAddedToTheLibraryForTheMac() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setNext(macPlays("100000724"))
        let phone = phone("100000724", playlist: nil)
        phone.appleMusicHere = .playlist(Self.online)
        phone.repeatHere = .one
        #expect(try await handBack(relay, phone, addsToLibrary: true) == .sentBack)
        #expect(phone.added == [.playlist(Self.online)])
        let sent = await relay.sent.map(\.command)
        var expected = Self.online
        expected.addedToLibrary = true
        #expect(sent.first?.playlist == expected)
        #expect(sent.first?.repeatMode == .one)
    }

    /// 28 November 2026: the old switch becomes the new setting once, and
    /// only a switch someone flipped counts as a choice.
    @Test func theOldSwitchMigratesOnceAndAnUntouchedOneAsks() {
        func fresh() -> UserDefaults { UserDefaults(suiteName: "library-\(UUID().uuidString)")! }
        let untouched = fresh()
        #expect(HandoverMemory.defaults(untouched).libraryPreference() == .ask, "never flipped: Ask Every Time")
        #expect(untouched.string(forKey: HandoverMemory.libraryPreferenceKey) == "ask", "written once, so it stays put")
        let on = fresh()
        on.set(true, forKey: HandoverMemory.addsToLibraryKey)
        #expect(HandoverMemory.defaults(on).libraryPreference() == .add)
        let off = fresh()
        off.set(false, forKey: HandoverMemory.addsToLibraryKey)
        #expect(HandoverMemory.defaults(off).libraryPreference() == .station, "turned on, then off: they had the station")
        #expect(off.object(forKey: HandoverMemory.addsToLibraryKey) as? Bool == false, "the old key is left for an older build")
        // Once migrated, the new setting wins, whatever the old switch says.
        HandoverMemory.defaults(off).saveLibraryPreference(.add)
        #expect(HandoverMemory.defaults(off).libraryPreference() == .add)
        #expect(HandoverMemory.none.libraryPreference() == .ask)
    }

    // MARK: Asking before adding to the library (28 November 2026)

    /// Answers with each of `answers` in turn and remembers the questions.
    @MainActor final class Person {
        var answers: [LibraryAnswer]
        var questions: [LibraryQuestion] = []
        var meanwhile: ((Int) async -> Void)?
        init(_ answers: LibraryAnswer...) { self.answers = answers }
        var asker: LibraryAsker {
            { question in
                self.questions.append(question)
                await self.meanwhile?(self.questions.count)
                return self.answers.isEmpty ? .cancel : self.answers.removeFirst()
            }
        }
    }

    private func onlinePlaylistPhone() -> FakePhoneMusic {
        let phone = phone("100000724", playlist: nil)
        phone.appleMusicHere = .playlist(Self.online)
        return phone
    }

    private func pausedMacThatPlays() async -> FakeRelay {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setAfterCommand(macPlays("100000724"))
        return relay
    }

    @Test func addAndContinueAddsItThenSendsThePlaylist() async throws {
        let relay = await pausedMacThatPlays(), phone = onlinePlaylistPhone()
        let person = Person(.add(remember: false)), setting = Setting(.ask)
        #expect(try await library(relay, phone, setting: setting, ask: person.asker).outcome == .sentBack)
        #expect(person.questions == [LibraryQuestion(kind: .playlist, name: "Today")])
        #expect(phone.added == [.playlist(Self.online)])
        var expected = Self.online
        expected.addedToLibrary = true
        #expect(await relay.sent.map(\.command).first?.playlist == expected)
        #expect(setting.saved.isEmpty && setting.preference == .ask, "not remembered")
        #expect(phone.pauses == 1)
    }

    @Test func playSongStationAddsNothing() async throws {
        let relay = await pausedMacThatPlays(), phone = onlinePlaylistPhone()
        let person = Person(.station(remember: false))
        #expect(try await library(relay, phone, ask: person.asker).outcome == .sentBack)
        #expect(person.questions.count == 1 && phone.added.isEmpty)
        let sent = await relay.sent.map(\.command)
        #expect(sent.first?.kind == .playStation && sent.first?.playlist == nil && sent.first?.album == nil)
    }

    @Test func cancelMovesNothingAndAddsNothing() async throws {
        let relay = await pausedMacThatPlays(), phone = onlinePlaylistPhone()
        let person = Person(.cancel), setting = Setting(.ask)
        #expect(try await library(relay, phone, setting: setting, ask: person.asker).outcome == .cancelled)
        #expect(await relay.sent.isEmpty, "the Mac was told nothing")
        #expect(phone.added.isEmpty && phone.pauses == 0, "the phone plays on")
        #expect(setting.saved.isEmpty, "Cancel is never remembered")
    }

    @Test func rememberMyChoiceSavesItAndTheNextOneIsOneTap() async throws {
        for (answer, saved) in [(LibraryAnswer.add(remember: true), LibraryPreference.add), (.station(remember: true), .station)] {
            let setting = Setting(.ask)
            let person = Person(answer)
            _ = try await library(await pausedMacThatPlays(), onlinePlaylistPhone(), setting: setting, ask: person.asker)
            #expect(setting.saved == [saved] && setting.preference == saved)
            // The next hand-over asks nothing and does as saved.
            let again = Person(.cancel), phone = onlinePlaylistPhone()
            #expect(try await library(await pausedMacThatPlays(), phone, setting: setting, ask: again.asker).outcome == .sentBack)
            #expect(again.questions.isEmpty)
            #expect(phone.added.count == (saved == .add ? 1 : 0))
        }
    }

    @Test func libraryMusicStationsAndShuffleAskNothing() async throws {
        func neverAsked(_ phone: FakePhoneMusic, _ relay: FakeRelay) async throws {
            let person = Person(.cancel)
            let outcome = try await library(relay, phone, ask: person.asker).outcome
            #expect(person.questions.isEmpty, "asked for \(outcome)")
            #expect(outcome == .sentBack || outcome == .macRefused)
        }
        try await neverAsked(phone("100000724", playlist: aaHere), await pausedMacThatPlays())
        let album = phone("100000724", playlist: nil)
        album.albumHere = Self.album
        try await neverAsked(album, await pausedMacThatPlays())
        let station = phone("100000724", playlist: nil)
        station.appleMusicHere = .station(StationPlace(id: "ra.100004166", name: "Made-Up Radio"))
        let stationRelay = FakeRelay(mac(playingFromAA(state: .paused)))
        await stationRelay.setNext(macPlays("555", title: "Another Song"))
        try await neverAsked(station, stationRelay)
        let shuffled = phone("100000724", playlist: nil)
        shuffled.shufflingLibrary = true
        try await neverAsked(shuffled, await pausedMacThatPlays())
        let plain = phone("100000724", playlist: nil)
        try await neverAsked(plain, await pausedMacThatPlays())
    }

    /// Recently played isn't proof of the library, even with a library-like
    /// ID: these go as the setting says, exactly as the switch did them.
    @Test func recentlyPlayedIsNotTakenAsProofOfTheLibrary() async throws {
        let sources: [AppleMusicSource] = [
            .album(AlbumPlace(title: "Album", count: 10, index: 2), id: "l.AbCdEf"),
            .playlist(PlaylistPlace(name: "Shared", cloudID: "pl.u-Someone", count: 30, index: 4)),
        ]
        for source in sources {
            let asked = phone("100000724", playlist: nil)
            asked.appleMusicHere = source
            let person = Person(.cancel)
            #expect(try await library(await pausedMacThatPlays(), asked, ask: person.asker).outcome == .cancelled)
            #expect(person.questions.count == 1, "Ask Every Time asks")
            // Play Song Station Instead (the switch off): the station, nothing added.
            let station = phone("100000724", playlist: nil)
            station.appleMusicHere = source
            let relay = await pausedMacThatPlays()
            #expect(try await library(relay, station, preference: .station).outcome == .sentBack)
            let sent = await relay.sent.map(\.command).first
            #expect(sent?.playlist == nil && sent?.album == nil && station.added.isEmpty)
            // Add to Library (the switch on): as before, the album or playlist.
            let added = phone("100000724", playlist: nil)
            added.appleMusicHere = source
            let addRelay = await pausedMacThatPlays()
            #expect(try await library(addRelay, added, preference: .add).outcome == .sentBack)
            let addSent = await addRelay.sent.map(\.command).first
            #expect(addSent?.playlist != nil || addSent?.album != nil)
        }
    }

    @Test func aSlowAnswerSendsWhereThePhoneIsWhenItCame() async throws {
        let relay = await pausedMacThatPlays(), phone = onlinePlaylistPhone()
        let person = Person(.station(remember: false))
        person.meanwhile = { _ in phone.current?.position = 91 }   // 30 s on
        #expect(try await library(relay, phone, ask: person.asker).outcome == .sentBack)
        #expect(await relay.sent.map(\.command).first?.position == 91)
    }

    @Test func aSongChangeWhileAskedIsCheckedAgainBeforeAnythingIsAdded() async throws {
        let relay = await pausedMacThatPlays(), phone = onlinePlaylistPhone()
        let person = Person(.add(remember: false))
        // Meanwhile the phone moved on to a library playlist: nothing to add.
        person.meanwhile = { _ in
            phone.appleMusicHere = nil
            phone.playlistHere = aaHere
        }
        #expect(try await library(relay, phone, ask: person.asker).outcome == .sentBack)
        #expect(phone.added.isEmpty, "the answer was for a playlist the phone no longer plays")
        #expect(await relay.sent.map(\.command).first?.playlist == aaHere)
    }

    @Test func anotherPlaylistWhileAskedIsAskedAboutItself() async throws {
        let relay = await pausedMacThatPlays(), phone = onlinePlaylistPhone()
        let other = PlaylistPlace(name: "Tomorrow", cloudID: "pl.0000other", count: 20, index: 1)
        let person = Person(.add(remember: false), .station(remember: false))
        person.meanwhile = { asked in if asked == 1 { phone.appleMusicHere = .playlist(other) } }
        #expect(try await library(relay, phone, ask: person.asker).outcome == .sentBack)
        #expect(person.questions.map(\.name) == ["Today", "Tomorrow"])
        #expect(phone.added.isEmpty, "yes to Today isn't yes to Tomorrow")
    }

    @Test func theMacGoingAwayWhileAskedAddsNothing() async throws {
        let relay = await pausedMacThatPlays(), phone = onlinePlaylistPhone()
        var gone = mac(playingFromAA(state: .paused))
        gone.macConnected = false
        let person = Person(.add(remember: false))
        person.meanwhile = { _ in await relay.setNext(gone) }
        #expect(try await library(relay, phone, ask: person.asker).outcome == .macRefused)
        #expect(phone.added.isEmpty && phone.pauses == 0)
        #expect(await relay.sent.isEmpty)
    }

    @Test func aFailedAddIsNeverQuietlyTheStation() async throws {
        // Try Again, then it works.
        var relay = await pausedMacThatPlays(), phone = onlinePlaylistPhone()
        phone.adds = false
        var person = Person(.add(remember: false), .add(remember: false))
        person.meanwhile = { asked in if asked == 2 { phone.adds = true } }
        #expect(try await library(relay, phone, ask: person.asker).outcome == .sentBack)
        #expect(person.questions.map(\.addFailed) == [false, true])
        #expect(phone.added.count == 2)
        // The station instead.
        relay = await pausedMacThatPlays(); phone = onlinePlaylistPhone(); phone.adds = false
        person = Person(.add(remember: false), .station(remember: false))
        #expect(try await library(relay, phone, ask: person.asker).outcome == .sentBack)
        #expect(await relay.sent.map(\.command).first?.playlist == nil)
        // Cancel: nothing moves.
        relay = await pausedMacThatPlays(); phone = onlinePlaylistPhone(); phone.adds = false
        person = Person(.add(remember: false), .cancel)
        #expect(try await library(relay, phone, ask: person.asker).outcome == .cancelled)
        #expect(await relay.sent.isEmpty && phone.pauses == 0)
        // A saved Add to Library that fails asks too, when someone can be asked.
        relay = await pausedMacThatPlays(); phone = onlinePlaylistPhone(); phone.adds = false
        person = Person(.cancel)
        #expect(try await library(relay, phone, preference: .add, ask: person.asker).outcome == .cancelled)
        #expect(person.questions.map(\.addFailed) == [true])
    }

    /// Device test 9 (28 November 2026): played from Apple Music, a playlist
    /// the library already has looked like any other, and was asked about.
    @Test func aPlaylistTheLibraryHasIsSentWithNothingAskedOrAdded() async throws {
        for preference in LibraryPreference.allCases {
            let relay = await pausedMacThatPlays(), phone = onlinePlaylistPhone()
            phone.inLibrary = true
            let person = Person(.cancel)
            #expect(try await library(relay, phone, preference: preference, ask: person.asker).outcome == .sentBack, "\(preference)")
            #expect(person.questions.isEmpty && phone.added.isEmpty, "\(preference): nothing asked, nothing added")
            let sent = await relay.sent.map(\.command).first
            #expect(sent?.playlist == Self.online, "\(preference): the playlist, not marked as just added, so the Mac doesn't wait for it")
            #expect(phone.inLibraryChecks.map(\.1) == ["100000724"], "checked for this song")
        }
    }

    /// The check costs ordinary hand-overs nothing: it runs only for an
    /// Apple Music playlist or album the phone would otherwise ask about.
    @Test func ordinaryHandOversNeverCheckTheLibrary() async throws {
        let libraryPlaylist = phone("100000724", playlist: aaHere)
        _ = try await library(await pausedMacThatPlays(), libraryPlaylist)
        let station = phone("100000724", playlist: nil)
        station.appleMusicHere = .station(StationPlace(id: "ra.100004166", name: "Made-Up Radio"))
        let stationRelay = FakeRelay(mac(playingFromAA(state: .paused)))
        await stationRelay.setNext(macPlays("555", title: "Another Song"))
        _ = try await library(stationRelay, station)
        let plain = phone("100000724", playlist: nil)
        _ = try await library(await pausedMacThatPlays(), plain)
        #expect(libraryPlaylist.inLibraryChecks.isEmpty && station.inLibraryChecks.isEmpty && plain.inLibraryChecks.isEmpty)
    }

    /// Try Again isn't capped: each needs the person, who can always cancel,
    /// and nothing reaches the Mac until an add works.
    @Test func tryAgainIsNeverCutShort() async throws {
        let relay = await pausedMacThatPlays(), phone = onlinePlaylistPhone()
        phone.adds = false
        phone.addFailureReason = "not enabled for this device"
        let person = Person(.add(remember: false), .add(remember: false), .add(remember: false), .add(remember: false), .add(remember: false))
        person.meanwhile = { asked in if asked == 5 { phone.adds = true } }
        #expect(try await library(relay, phone, ask: person.asker).outcome == .sentBack)
        #expect(person.questions.map(\.addFailed) == [false, true, true, true, true])
        #expect(phone.added.count == 5)
        #expect(await relay.sent.first?.command.kind == .playStation, "the Mac heard nothing until the add worked")
    }

    /// Device test 3 (28 November 2026): a sheet swiped away must answer
    /// Cancel, and the next hand-over must work straight after.
    @Test func aQuestionClosedWithoutAChoiceCancelsAndTheNextHandOverWorks() async throws {
        let relay = await pausedMacThatPlays(), phone = onlinePlaylistPhone()
        var shown: LibraryPrompt?
        let swipedAway: LibraryAsker = { question in
            await LibraryPrompt.ask(question) { prompt in
                shown = prompt
                prompt.answer(.cancel)   // the sheet's onDisappear, after a swipe
            }
        }
        #expect(try await library(relay, phone, ask: swipedAway).outcome == .cancelled)
        #expect(shown?.isOpen == false, "nothing left waiting")
        #expect(await relay.sent.isEmpty && phone.pauses == 0 && phone.added.isEmpty)
        // Straight after, Continue on Mac again, answered this time.
        let answered: LibraryAsker = { question in
            await LibraryPrompt.ask(question) { prompt in
                prompt.answer(.station(remember: false))   // a button…
                prompt.answer(.cancel)                      // …then the sheet goes
            }
        }
        #expect(try await library(relay, phone, ask: answered).outcome == .sentBack, "the button's answer, not the Cancel after it")
        #expect(await relay.sent.map(\.command.kind) == [.playStation])
    }

    @Test func aPromptAnswersOnce() async {
        var prompt: LibraryPrompt?
        let answer = await LibraryPrompt.ask(LibraryQuestion(kind: .album, name: "Album")) {
            prompt = $0
            #expect($0.isOpen)
            $0.answer(.add(remember: true))
            $0.answer(.station(remember: false))
            $0.answer(.cancel)
        }
        #expect(answer == .add(remember: true))
        #expect(prompt?.isOpen == false && prompt?.question.name == "Album")
    }

    @Test func nobodyToAskPlaysTheStationAddsNothingAndSaysSo() async throws {
        let relay = await pausedMacThatPlays(), phone = onlinePlaylistPhone()
        let record = UserDefaults(suiteName: "record-\(UUID().uuidString)")!
        let (outcome, handover) = try await library(relay, phone, preference: .ask, from: .shortcuts, record: record)
        #expect(outcome == .sentBack && phone.added.isEmpty)
        #expect(await relay.sent.map(\.command).first?.playlist == nil)
        #expect(handover.playedStationInsteadOfAdding)
        // Shortcuts shows nothing in its own app: the record says why.
        let line = try #require(LockScreenRecord.entries(in: record).first?.message)
        #expect(line.hasPrefix("Continue on Mac from Shortcuts: sentBack in "))
        #expect(line.hasSuffix("the song’s station, as the playlist or album isn’t in the library and nobody could be asked (Ask Every Time)"))
        // A saved Add to Library still adds, unattended.
        let saved = onlinePlaylistPhone()
        let added = try await library(await pausedMacThatPlays(), saved, preference: .add, from: .shortcuts)
        #expect(added.outcome == .sentBack && saved.added.count == 1 && !added.handover.playedStationInsteadOfAdding)
        // …and when adding fails there, carrying on matters more, as before.
        let failing = onlinePlaylistPhone()
        failing.adds = false
        let fell = try await library(await pausedMacThatPlays(), failing, preference: .add, from: .shortcuts)
        #expect(fell.outcome == .sentBack && failing.added.count == 1)
        #expect(!fell.handover.playedStationInsteadOfAdding, "the setting is already Add to Library; nothing to suggest")
    }

    @Test func theMacsContinueFromIPhoneAsksAtTheMac() async throws {
        let request = { (library: HandBackLibraryChoice?, remember: Bool?) in
            HandBackRequest(requestID: UUID(), expiresAt: .distantFuture, library: library, remember: remember)
        }
        // The Mac can ask: nothing moves, the Mac asks.
        var relay = await pausedMacThatPlays(), phone = onlinePlaylistPhone()
        #expect(try await library(relay, phone, from: .macRequest, ask: request(.ask, nil).libraryAsker()).outcome == .needsLibraryChoice)
        #expect(await relay.sent.isEmpty && phone.pauses == 0 && phone.added.isEmpty)
        // The Mac's answer, remembered.
        relay = await pausedMacThatPlays(); phone = onlinePlaylistPhone()
        let setting = Setting(.ask)
        #expect(try await library(relay, phone, setting: setting, from: .macRequest, ask: request(.add, true).libraryAsker()).outcome == .sentBack)
        #expect(phone.added.count == 1 && setting.saved == [.add])
        // Adding fails: back to the Mac to ask what next.
        relay = await pausedMacThatPlays(); phone = onlinePlaylistPhone(); phone.adds = false
        #expect(try await library(relay, phone, from: .macRequest, ask: request(.add, false).libraryAsker()).outcome == .libraryAddFailed)
        #expect(await relay.sent.isEmpty && phone.pauses == 0)
        // An older Mac or relay, or the Mac's Shortcuts action: nobody to ask.
        #expect(request(nil, nil).libraryAsker() == nil)
        #expect(request("teleport", nil).libraryAsker() == nil)
        #expect(HandBackResponder.status(for: .needsLibraryChoice) == .needsLibraryChoice)
        #expect(HandBackResponder.status(for: .libraryAddFailed) == .libraryAddFailed)
        #expect(HandBackResponder.status(for: .cancelled) == .cancelled)
    }

    @Test func withTheSettingOffAnAppleMusicPlaylistIsTheSongsStation() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setNext(macPlays("100000724"))
        let phone = phone("100000724", playlist: nil)
        phone.appleMusicHere = .album(AlbumPlace(title: "Made-Up Album", count: 10, index: 2), id: "1440000000")
        #expect(try await handBack(relay, phone, addsToLibrary: false) == .sentBack)
        #expect(phone.added.isEmpty)
        let sent = await relay.sent.map(\.command)
        #expect(sent.first?.playlist == nil && sent.first?.album == nil && sent.first?.station == nil)
    }

    @Test func thePhonesStationGoesToTheMac() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setNext(macPlays("555", title: "Another Song"))   // the station starts on its own song
        let phone = phone("100000724", playlist: nil)
        let radio = StationPlace(id: "ra.100004166", name: "Made-Up Radio")
        phone.appleMusicHere = .station(radio)
        #expect(try await handBack(relay, phone, addsToLibrary: true) == .macRefused)
        #expect(await relay.sent.map(\.command).first?.station == radio)
        #expect(phone.added.isEmpty)
        #expect(phone.pauses == 0, "the station's own song isn't this one")
    }

    @Test func aShuffledLibrarySongGoesAsTheLibraryShuffled() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setNext(macPlays("100000724"))
        let phone = phone("100000724", playlist: nil)
        phone.shufflingLibrary = true
        #expect(try await handBack(relay, phone, addsToLibrary: true) == .sentBack)
        let sent = await relay.sent.map(\.command)
        #expect(sent.first?.shuffledLibrary == true)
        #expect(sent.first?.playlist == nil && sent.first?.album == nil)
    }

    /// The Mac played an Apple Music playlist, the phone took it: coming
    /// back a song on, the Mac skips ahead in its own queue; nothing is added.
    @Test func anAppleMusicRoundTripSkipsAheadAndAddsNothing() async throws {
        var onTheMac = playingFromAA(state: .paused)
        onTheMac.playlist = nil
        onTheMac.fromAppleMusic = true
        let relay = FakeRelay(mac(onTheMac))
        await relay.setNext(macPlays("1000000994", title: "Ticket Hall"))
        let phone = phone("1000000994", playlist: nil)
        phone.current?.title = "Ticket Hall"
        phone.appleMusicHere = .playlist(Self.online)
        #expect(try await handBack(relay, phone, addsToLibrary: true) == .sentBack)
        #expect(await relay.sent.map(\.command.kind) == [.next, .seek, .play])
        #expect(phone.added.isEmpty)
    }

    /// 17 November 2026: Apple Music's recently played is account-wide, and
    /// an old station there looked current for a song Continue on iPhone had
    /// queued from the Mac's Up Next.
    @Test func aSongQueuedFromTheMacsUpNextIsNeverTakenForAnOldStation() async throws {
        let relay = FakeRelay(mac(playingFromAA(state: .paused)))
        await relay.setNext(macPlays("555", title: "Song Five"))
        let phone = phone("555", playlist: aaHere)
        phone.current?.title = "Song Five"
        phone.appleMusicHere = .station(StationPlace(id: "ra.100004166", name: "Made-Up Radio"))
        phone.shufflingLibrary = true
        let clock = MutableClock()
        let memory = HandoverMemory(load: { nil }, save: { _ in }, loadQueued: { ["1000000418", "555"] })
        let remote = MacRemote(client: relay, gate: HandoverGate(), now: { clock.now }, sleep: { clock.advance($0) }, memory: memory)
        try await remote.read()
        #expect(await remote.handover().sendBackToMac(with: phone) == .sentBack)
        let sent = await relay.sent.map(\.command)
        #expect(sent.map(\.kind) == [.playStation])
        #expect(sent.first?.station == nil && sent.first?.playlist == nil && sent.first?.shuffledLibrary == nil, "the song's station")
        #expect(phone.remembered.isEmpty && phone.albumAsks == 0, "nothing looked up")
    }

    @Test func withoutAPlaylistItsTheStationOrSkipsAsBefore() async throws {
        let outside = FakeRelay(mac(playingFromAA(state: .paused)))
        await outside.setNext(macPlays("100000724"))
        #expect(try await handBack(outside, phone("100000724", playlist: nil)) == .sentBack)
        let sent = await outside.sent.map(\.command)
        #expect(sent.map(\.kind) == [.playStation])
        #expect(sent.first?.playlist == nil)

        let inside = FakeRelay(mac(playingFromAA(state: .paused)))
        await inside.setNext(macPlays("1000000444", title: "Fourth"))
        let far = phone("1000000444", playlist: nil)
        far.current?.title = "Fourth"
        #expect(try await handBack(inside, far) == .sentBack)
        #expect(await inside.sent.map(\.command.kind) == [.next, .next, .next, .next, .seek, .play])
    }
}
