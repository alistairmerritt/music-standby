import Foundation
import Testing
import StandByProtocol
@testable import CompanionCore

@MainActor
@Suite struct MusicControllerTests {
    @Test func closedMusicGetsNoAppleEvents() async {
        let music = FakeMusic()
        music.running = false
        let controller = MusicController(runner: music, isRunning: music.processCheck)
        #expect(await controller.snapshot().state == .notRunning)
        #expect(await controller.artwork() == .notRunning)
        #expect(await controller.perform(.play) == .notRunning)
        #expect(music.scripts.isEmpty)
        #expect(await controller.scriptsRun == 0)
        #expect(await controller.skippedWhileClosed == 3)
    }

    @Test func inScriptGuardCatchesAQuitAfterTheProcessCheck() async {
        let music = FakeMusic()
        music.running = false
        // The process check still says running; the script's own guard says not.
        let controller = MusicController(runner: music, isRunning: { true })
        #expect(await controller.snapshot().state == .notRunning)
        #expect(await controller.perform(.next) == .notRunning)
    }

    @Test func refusedPermissionIsNeverReportedAsClosed() async {
        let music = FakeMusic()
        music.denied = true
        let controller = MusicController(runner: music, isRunning: music.processCheck)
        let snapshot = await controller.snapshot()
        #expect(snapshot.state == .automationDenied)
        #expect(snapshot.detail?.contains("-1743") == true)
        guard case .automationDenied = await controller.perform(.play) else { Issue.record("expected automationDenied"); return }
        guard case .failed(.automationDenied, _) = await controller.artwork() else { Issue.record("expected failed(.automationDenied)"); return }
    }

    @Test func procNotFoundCountsAsClosedOnlyIfTheProcessIsGone() async {
        let music = FakeMusic()
        let controller = MusicController(runner: music, isRunning: music.processCheck)
        music.failNext(code: -600, message: "Application isn’t running.")
        #expect(await controller.snapshot().state == .error)
        music.quitDuringNextScript()
        #expect(await controller.snapshot().state == .notRunning)
    }

    @Test func timeoutIsAnError() async {
        let music = FakeMusic()
        let controller = MusicController(runner: music, isRunning: music.processCheck)
        music.failNext(code: -1712, message: "AppleEvent timed out.")
        let snapshot = await controller.snapshot()
        #expect(snapshot.state == .error)
        #expect(snapshot.detail?.contains("-1712") == true)
    }

    @Test func readsTheCurrentTrack() async throws {
        let music = FakeMusic(state: "playing")
        let controller = MusicController(runner: music, isRunning: music.processCheck)
        let snapshot = await controller.snapshot()
        #expect(snapshot.state == .playing)
        #expect(snapshot.position == 10)
        let track = try #require(snapshot.track)
        #expect(track.title == "Glasshouse Avenue")
        #expect(track.duration == 473.114)
        #expect(track.trackID.hasPrefix("pid:542CEB17C137B39E-"))
        #expect(track.trackClass == "URL track")
        #expect(track.artworkCount == 1)
    }

    @Test func artworkComesBackWithItsTrack() async {
        let music = FakeMusic()
        let controller = MusicController(runner: music, isRunning: music.processCheck)
        #expect(await controller.artwork() == .image(music.current.artwork!, persistentID: "542CEB17C137B39E", descriptorType: "PNGf"))
        _ = await controller.perform(.next)
        #expect(await controller.artwork() == .noArtwork(persistentID: "542CEB17C137B3A5"))
        music.state = "stopped"
        #expect(await controller.artwork() == .noTrack)
    }
}

@Suite struct SnapshotParserTests {
    private let sep = SnapshotParser.separator
    private let date = Date(timeIntervalSince1970: 1000)

    @Test func parsesAFullRecord() {
        let raw = ["playing", "251.04", "Glasshouse Avenue", "The Marram Grass", "The Marram Grass", "", "473.114", "542CEB17C137B39E", "86657", "URL track", "1"].joined(separator: sep)
        let s = SnapshotParser.parse(raw, capturedAt: date)
        #expect(s.state == .playing)
        #expect(s.position == 251.04)
        #expect(s.track?.albumArtist == nil)
        #expect(s.track?.databaseID == 86657)
        #expect(s.capturedAt == date)
    }

    @Test func stoppedHasNoTrack() {
        let s = SnapshotParser.parse(["stopped", "0", "", "", "", "", "0", "", "0", "", "0"].joined(separator: sep), capturedAt: date)
        #expect(s.state == .stopped)
        #expect(s.track == nil)
    }

    @Test func acceptsCommaDecimals() {
        let s = SnapshotParser.parse(["paused", "12,5", "T", "A", "B", "", "205,307", "X", "1", "file track", "0"].joined(separator: sep), capturedAt: date)
        #expect(s.position == 12.5)
        #expect(s.track?.duration == 205.307)
    }

    @Test func fastForwardingIsPlaying() {
        #expect(SnapshotParser.state("fast forwarding") == .playing)
        #expect(SnapshotParser.state("rewinding") == .playing)
        #expect(SnapshotParser.state("something new") == .stopped)
    }

    @Test func toleratesShortRecords() {
        let s = SnapshotParser.parse(["paused", "3", "Only a title"].joined(separator: sep), capturedAt: date)
        #expect(s.track?.title == "Only a title")
        #expect(s.track?.duration == 0)
        #expect(s.track?.trackID.hasPrefix("key:") == true)
    }
}

@Suite struct ArtworkProcessorTests {
    @Test func idIsTheHashOfTheSourceAndTheServedCopyIsSmaller() throws {
        let source = FakeMusic.png(side: 800)
        let processed = try #require(ArtworkProcessor.process(source))
        #expect(processed.artworkID == ArtworkID.make(sourceBytes: source))
        #expect(processed.sourceFormat == "png")
        #expect(processed.descriptor.contentType == "image/jpeg")
        #expect(processed.descriptor.width == 600)
        #expect(processed.descriptor.height == 600)
        #expect(processed.descriptor.byteCount == processed.image.count)
        #expect(ArtworkProcessor.format(of: processed.image) == "jpeg")
    }

    @Test func smallArtworkIsNotUpscaled() throws {
        let processed = try #require(ArtworkProcessor.process(FakeMusic.png(side: 300)))
        #expect(processed.descriptor.width == 300)
    }

    @Test func undecodableBytesGiveNil() {
        #expect(ArtworkProcessor.process(Data("not an image".utf8)) == nil)
    }
}

@Suite struct SnapshotNumberTests {
    @Test func roundsToMilliseconds() {
        #expect(SnapshotParser.number("205.307006835938") == 205.307)
        #expect(SnapshotParser.number("nan") == nil)
    }

    @Test func anAlbumLinkIsBuiltOnlyFromADigitsOnlyID() {
        #expect(CatalogStart.albumURL(id: "900", region: "AU") == "music://music.apple.com/au/album/900")
        #expect(CatalogStart.albumURL(id: "900", region: nil) == "music://music.apple.com/us/album/900")
        #expect(CatalogStart.albumURL(id: "900", region: "419") == "music://music.apple.com/us/album/900")
        for bad in ["", "1/../2", "12\" & quit", String(repeating: "1", count: 21)] { #expect(CatalogStart.albumURL(id: bad, region: "AU") == nil, "\(bad)") }
    }

    /// Discs in order, videos and songs that can't be streamed left out.
    @Test func theCataloguesAlbumIsReadInPlayingOrder() async {
        let lookup = ITunesCatalogAlbums(country: "AU") { url in
            Data((url.query()!.contains("entity=song") ? """
            {"results":[{"wrapperType":"collection","collectionId":900},
            {"wrapperType":"track","kind":"song","trackId":3,"collectionId":900,"trackName":"C","trackTimeMillis":1000,"discNumber":2,"trackNumber":1},
            {"wrapperType":"track","kind":"song","trackId":2,"collectionId":900,"trackName":"B","trackTimeMillis":2500,"discNumber":1,"trackNumber":2},
            {"wrapperType":"track","kind":"music-video","trackId":9,"collectionId":900,"trackName":"V","discNumber":1,"trackNumber":3},
            {"wrapperType":"track","kind":"song","trackId":8,"collectionId":900,"trackName":"X","discNumber":1,"trackNumber":4,"isStreamable":false},
            {"wrapperType":"track","kind":"song","trackId":1,"collectionId":900,"trackName":"A","discNumber":1,"trackNumber":1}]}
            """ : #"{"results":[{"wrapperType":"track","kind":"song","trackId":3,"collectionId":900,"trackName":"C"}]}"#).utf8)
        }
        let album = await lookup.album(withSong: "3")
        #expect(album?.id == "900" && album?.songs.map(\.title) == ["A", "B", "C"] && album?.songs[1].duration == 2.5)
        #expect(await lookup.album(withSong: "4") == nil, "a song that isn't there")
        #expect(await lookup.album(withSong: "3&x=1") == nil)
        #expect(await ITunesCatalogAlbums { _ in throw URLError(.notConnectedToInternet) }.album(withSong: "3") == nil)
    }

    /// Apple's lookup lists some albums without their songs.
    @Test func anAlbumListedWithoutSongsIsKnownByTheSongItself() async {
        func lookup(_ more: String, listed: String = "") -> ITunesCatalogAlbums {
            ITunesCatalogAlbums(country: "AU") { url in
                Data((url.query()!.contains("entity=song") ? #"{"results":[{"wrapperType":"collection","collectionId":900}\#(listed)]}"#
                    : #"{"results":[{"wrapperType":"track","kind":"song","trackId":3,"collectionId":900,"collectionName":"Night Works","trackName":"C","trackTimeMillis":1000\#(more)}]}"#).utf8)
            }
        }
        let album = await lookup(#","discNumber":1,"trackNumber":3"#).album(withSong: "3")
        #expect(album?.id == "900" && album?.title == "Night Works" && album?.songs.count == 3)
        #expect(album?.songs.last == .init(catalogID: "3", title: "C", duration: 1))
        #expect(await lookup(#","discNumber":2,"trackNumber":3"#).album(withSong: "3") == nil, "no telling how long disc 1 is")
        #expect(await lookup("").album(withSong: "3") == nil)
        #expect(await lookup(#","trackNumber":3"#, listed: #",{"wrapperType":"track","kind":"song","trackId":4,"trackName":"D"}"#).album(withSong: "3") == nil,
                "listed without this song: it can't be played there")
    }

    /// Never later than the phone: both would play.
    @Test func theMacGivesUpBeforeThePhoneDoes() {
        #expect(CatalogStart.allowance(phoneWaits: nil) == 13)
        #expect(CatalogStart.allowance(phoneWaits: 25) == 23)
        #expect(CatalogStart.allowance(phoneWaits: 3) == 13 && CatalogStart.allowance(phoneWaits: .nan) == 13)
        #expect(CatalogStart.allowance(phoneWaits: 9_999) == 28)
    }

    @Test func aStationsLinkIsItsOwnID() {
        #expect(CatalogStart.stationURL(StationPlace(id: "ra.100004166", name: "Made-Up Radio"), region: "AU") == "music://music.apple.com/au/station/ra.100004166")
        #expect(CatalogStart.stationURL(StationPlace(id: "ra.1/../x", name: "x"), region: "AU") == nil)
    }
}
