import Testing
@testable import StandByKit

/// Add to Library's library state (5 December 2026): never a guess.
@Suite struct SongLibraryStateTests {
    private func assess(mac: String? = "1", resolved: String? = "1", source: MacUpNext.Source? = nil,
                        has: Bool? = false) -> SongLibraryState {
        SongLibraryState.assess(macCatalogID: mac, resolvedCatalogID: resolved, source: source, phoneLibraryHas: { _ in has })
    }

    @Test func anAlbumOrTheLibraryMeansInTheLibrary() {
        #expect(assess(source: .album(title: "Lit Windows"), has: false) == .inLibrary)
        #expect(assess(mac: nil, source: .library, has: nil) == .inLibrary)
    }

    @Test func aPlaylistProvesNothing() {
        // An Apple Music playlist added to the library needn't bring its songs.
        #expect(assess(source: .playlist(name: "Evening"), has: nil) == .unknown)
        #expect(assess(source: .playlist(name: "Evening"), has: false) == .notInLibrary)
        #expect(assess(source: .playlist(name: "Evening"), has: true) == .inLibrary)
        #expect(assess(mac: nil, source: .playlist(name: "Evening"), has: false) == .unknown, "maybe the Mac's own file")
    }

    @Test func nothingWithoutTheAppleMusicSong() {
        #expect(assess(mac: nil, resolved: nil, source: .library) == .unknown)
        #expect(assess(resolved: nil, source: .album(title: "Lit Windows")) == .unknown)
    }

    @Test func thePhonesLibraryDecidesOtherwise() {
        #expect(assess(has: true) == .inLibrary)
        #expect(assess(has: false) == .notInLibrary)
        #expect(assess(source: .appleMusic, has: false) == .notInLibrary)
    }

    @Test func unknownWithoutAccessOrASong() {
        #expect(assess(has: nil) == .unknown, "the library can't be read here")
        #expect(assess(resolved: nil) == .unknown, "Apple Music doesn't have it")
    }

    @Test func aSongWithoutTheMacsIDMayBeItsOwnFile() {
        #expect(assess(mac: nil, source: nil, has: false) == .unknown)
        #expect(assess(mac: nil, source: .appleMusic, has: false) == .notInLibrary, "from Apple Music, outside the library")
        #expect(assess(mac: nil, source: nil, has: true) == .inLibrary)
    }
}
