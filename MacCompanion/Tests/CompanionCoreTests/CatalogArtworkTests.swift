import Foundation
import Testing
@testable import CompanionCore

/// A catalogue that answers the same way every time and remembers each query.
actor FakeCatalogue: CatalogArtworkLookup {
    enum Answer: Sendable {
        case image(Data)
        case noMatch
        case failure
    }

    struct Offline: Error {}

    private let answer: Answer
    private(set) var queries: [CatalogQuery] = []

    init(_ answer: Answer) { self.answer = answer }

    func artwork(for query: CatalogQuery) async throws -> Data? {
        queries.append(query)
        switch answer {
        case .image(let data): return data
        case .noMatch: return nil
        case .failure: throw Offline()
        }
    }
}

/// `ITunesCatalogArtwork`'s matching. A wrong cover is worse than none, so
/// most of these check what is refused.
@Suite struct CatalogArtworkTests {
    typealias Catalogue = ITunesCatalogArtwork

    private func song(_ title: String, by artist: String, on album: String, seconds: Double?,
                      art: String = "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/aa/bb/x.jpg/100x100bb.jpg") -> Catalogue.Song {
        Catalogue.Song(trackName: title, artistName: artist, collectionName: album,
                       trackTimeMillis: seconds.map { Int($0 * 1000) }, artworkUrl100: art)
    }

    private let query = CatalogQuery(title: "Was I Late (feat. CoLlege K)", artist: "Morrison .Teak",
                                     album: "Seabright", duration: 251)

    @Test func theSameSongOnTheSameAlbumMatches() {
        let match = Catalogue.bestMatch(for: query, in: [
            song("Was I Late (feat. CoLlege K)", by: "Morrison .Teak", on: "Seabright", seconds: 251.4),
        ])
        #expect(match?.collectionName == "Seabright")
    }

    @Test func featuredCreditsAndAccentsDoNotMatter() {
        let q = CatalogQuery(title: "Café (feat. Someone)", artist: "Renée Marlowe", album: "Album", duration: 200)
        #expect(Catalogue.bestMatch(for: q, in: [song("CAFE", by: "Renee Marlowe", on: "Album", seconds: nil)]) != nil)
    }

    @Test func aDifferentAlbumNeedsTheSameLength() {
        let single = song("Was I Late (feat. CoLlege K)", by: "Morrison .Teak", on: "Was I Late - Single", seconds: 252)
        let remix = song("Was I Late (feat. CoLlege K)", by: "Morrison .Teak", on: "Remixes", seconds: 330)
        #expect(Catalogue.bestMatch(for: query, in: [single])?.collectionName == "Was I Late - Single")
        #expect(Catalogue.bestMatch(for: query, in: [remix]) == nil, "77 s longer: another version, and maybe another cover")
    }

    @Test func theSingleSuffixCountsAsTheSameAlbum() {
        let q = CatalogQuery(title: "Tramline Hum (feat. Benny Calder)", artist: "Ollie Strand & Kemi Adair",
                             album: "Tramline Hum - Single", duration: 300)
        #expect(Catalogue.bestMatch(for: q, in: [song("Tramline Hum", by: "Ollie Strand & Kemi Adair", on: "Tramline Hum", seconds: nil)]) != nil)
    }

    @Test func theAlbumWinsOverACloserLength() {
        let match = Catalogue.bestMatch(for: query, in: [
            song("Was I Late (feat. CoLlege K)", by: "Morrison .Teak", on: "Best Of", seconds: 251),
            song("Was I Late (feat. CoLlege K)", by: "Morrison .Teak", on: "Seabright", seconds: 253),
        ])
        #expect(match?.collectionName == "Seabright")
    }

    @Test func anotherArtistsSongOfTheSameNameIsRefused() {
        let q = CatalogQuery(title: "Glad Fellow", artist: "Thicket", album: "Waltzing In Mono", duration: 200)
        #expect(Catalogue.bestMatch(for: q, in: [song("Glad Fellow", by: "Hearn & Coyle", on: "Waltzing In Mono", seconds: 200)]) == nil)
    }

    @Test func anotherSongByTheArtistIsRefused() {
        #expect(Catalogue.bestMatch(for: query, in: [song("Climb Down", by: "Morrison .Teak", on: "Seabright", seconds: 251)]) == nil)
    }

    @Test func aCreditListedDifferentlyStillMatchesOnTheFirstArtist() {
        let q = CatalogQuery(title: "four5six", artist: "Foreshore, Dean Rook & Sully Vance", album: "four5six", duration: 210)
        #expect(Catalogue.bestMatch(for: q, in: [song("four5six", by: "Foreshore & Dean Rook", on: "four5six", seconds: nil)]) != nil)
        #expect(Catalogue.bestMatch(for: q, in: [song("four5six", by: "Dean Rook", on: "four5six", seconds: nil)]) == nil)
    }

    @Test func videosAndOtherKindsAreIgnored() {
        var video = song("Was I Late (feat. CoLlege K)", by: "Morrison .Teak", on: "Seabright", seconds: 251)
        video.kind = "music-video"
        #expect(Catalogue.bestMatch(for: query, in: [video]) == nil)
    }

    @Test func theThumbnailIsAskedForAt600Pixels() {
        let url = Catalogue.artworkURL(from: "https://is1-ssl.mzstatic.com/image/thumb/Music126/v4/ab/cd/ef/0123.jpg/100x100bb.jpg")
        #expect(url?.absoluteString == "https://is1-ssl.mzstatic.com/image/thumb/Music126/v4/ab/cd/ef/0123.jpg/600x600bb.jpg")
    }

    @Test func artworkComesOnlyFromApplesImageHostOverHTTPS() {
        #expect(Catalogue.artworkURL(from: "http://is1-ssl.mzstatic.com/a/100x100bb.jpg") == nil)
        #expect(Catalogue.artworkURL(from: "https://mzstatic.com.example.net/a/100x100bb.jpg") == nil)
        #expect(Catalogue.artworkURL(from: "https://example.com/a/100x100bb.jpg") == nil)
    }

    @Test func theSearchCarriesOnlyArtistTitleAndStorefront() throws {
        let url = Catalogue.searchURL(for: CatalogQuery(title: "Tramline Hum (feat. Benny Calder)", artist: "Ollie Strand & Kemi Adair",
                                                        album: "Private album name", duration: 300), country: "AU")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        #expect(url.host() == "itunes.apple.com")
        #expect(values["term"] == "Ollie Strand Kemi Adair Tramline Hum")
        #expect(values["entity"] == "song")
        #expect(values["country"] == "AU")
        #expect(!url.absoluteString.contains("Private"), "the album isn't sent")
    }

    @Test func aPlusSignInATitleIsEncoded() {
        let url = Catalogue.searchURL(for: CatalogQuery(title: "3+3", artist: "Renée Marlowe", album: "Sums", duration: 270), country: "US")
        #expect(url.absoluteString.contains("3%2B3"))
    }
}
