import Foundation
import StandByProtocol
import Testing
@testable import StandByKit

/// The song's links into Apple Music (18 December 2026). Invented records
/// and IDs throughout.
@Suite struct AppleMusicPageTests {
    private func url(_ text: String) -> URL { URL(string: text)! }

    @Test func aSongsLinkIsItsAlbumWithTheSongPickedOut() {
        let link = url("https://music.apple.com/au/album/low-sun/1000000100?i=1000000101")
        #expect(AppleMusicPage.validated(link, as: .song) == link)
        #expect(AppleMusicPage.validated(url("https://music.apple.com/us/song/low-sun/1000000101"), as: .song) != nil)
        #expect(AppleMusicPage.validated(url("https://music.apple.com/au/album/low-sun/1000000100"), as: .song) == nil,
                "an album's page isn't the song's")
    }

    @Test func onlyTheSongIsKeptOfTheQuery() {
        let link = url("https://music.apple.com/au/album/low-sun/1000000100?i=1000000101&l=en-GB&app=music&play=true")
        #expect(AppleMusicPage.validated(link, as: .song) == url("https://music.apple.com/au/album/low-sun/1000000100?i=1000000101"))
        #expect(AppleMusicPage.validated(url("https://music.apple.com/au/album/low-sun/1000000100?play=true"), as: .album)
                == url("https://music.apple.com/au/album/low-sun/1000000100"), "nothing that might play")
    }

    @Test func eachKindHasItsOwnPage() {
        #expect(AppleMusicPage.validated(url("https://music.apple.com/au/artist/drift-hotel/1000000200"), as: .artist) != nil)
        #expect(AppleMusicPage.validated(url("https://music.apple.com/artist/drift-hotel/1000000200"), as: .artist) != nil)
        #expect(AppleMusicPage.validated(url("https://music.apple.com/au/playlist/sunday-drive/pl.u-AbC123xYz"), as: .playlist) != nil)
        #expect(AppleMusicPage.validated(url("https://music.apple.com/au/playlist/sunday-drive/pl.0123456789abcdef"), as: .playlist) != nil)
        #expect(AppleMusicPage.validated(url("https://music.apple.com/au/artist/drift-hotel/1000000200"), as: .album) == nil)
        #expect(AppleMusicPage.validated(url("https://music.apple.com/au/album/low-sun/1000000100"), as: .playlist) == nil)
    }

    @Test func nothingButApplesMusicPages() {
        #expect(AppleMusicPage.validated(url("http://music.apple.com/au/album/low-sun/1000000100"), as: .album) == nil, "not https")
        #expect(AppleMusicPage.validated(url("music://music.apple.com/au/album/low-sun/1000000100"), as: .album) == nil)
        #expect(AppleMusicPage.validated(url("https://www.google.com/search?q=low+sun"), as: .album) == nil)
        #expect(AppleMusicPage.validated(url("https://music.apple.com.example.net/au/album/x/1"), as: .album) == nil)
        #expect(AppleMusicPage.validated(url("https://music.apple.com/au/search?term=low"), as: .album) == nil)
        #expect(AppleMusicPage.validated(url("https://music.apple.com/library/playlist/p.AbC123"), as: .playlist) == nil,
                "a library playlist's page, which Apple Music on the iPhone doesn't open")
        #expect(AppleMusicPage.validated(nil, as: .song) == nil)
    }

    @Test func aCollaborationsArtistLinkIsNoArtistsPage() {
        // Apple Music on the iPhone shows nothing for it (6 December 2026).
        let link = url("https://music.apple.com/WebObjects/MZStore.woa/wa/viewCollaboration?cc=au&ids=1000000200-1000000201")
        #expect(AppleMusicPage.validated(link, as: .artist) == nil)
    }

    @Test func theAlbumFromASongsLink() {
        let link = url("https://music.apple.com/au/album/low-sun/1000000100?i=1000000101")
        #expect(AppleMusicPage.album(fromSongLink: link) == url("https://music.apple.com/au/album/low-sun/1000000100"))
        #expect(AppleMusicPage.albumID(in: link) == "1000000100")
        #expect(AppleMusicPage.album(fromSongLink: url("https://music.apple.com/us/song/low-sun/1000000101")) == nil)
    }
}

@Suite struct SongLinkDetailsTests {
    private func url(_ text: String) -> URL { URL(string: text)! }
    private let songLink = URL(string: "https://music.apple.com/au/album/low-sun/1000000100?i=1000000101")!

    @Test func theAlbumIsTheOneTheSongsLinkNames() {
        let details = SongLinkDetails.make(
            title: "Low Sun", songURL: songLink,
            albums: [.init(id: "1000000999", title: "Best Of", url: url("https://music.apple.com/au/album/best-of/1000000999")),
                     .init(id: "1000000100", title: "Low Sun", url: url("https://music.apple.com/au/album/low-sun/1000000100"))],
            albumTitle: "Low Sun", artists: [], artistURL: nil)
        #expect(details.albumURL == url("https://music.apple.com/au/album/low-sun/1000000100"))
        #expect(details.url(for: .artwork) == details.albumURL)
        #expect(details.url(for: .song) == songLink)
    }

    @Test func withoutAlbumsTheSongsLinkStillNamesIt() {
        let details = SongLinkDetails.make(title: "Low Sun", songURL: songLink, albums: [], albumTitle: nil, artists: [], artistURL: nil)
        #expect(details.albumURL == url("https://music.apple.com/au/album/low-sun/1000000100"))
    }

    @Test func noGuessAmongAlbums() {
        let albums: [SongLinkDetails.Album] = [
            .init(id: "1", title: "Small Hours", url: url("https://music.apple.com/au/album/small-hours/1")),
            .init(id: "2", title: "Small Hours (Deluxe)", url: url("https://music.apple.com/au/album/small-hours-deluxe/2")),
        ]
        let titled = SongLinkDetails.make(title: "Fen", songURL: nil, albums: albums, albumTitle: "Small Hours [Deluxe]", artists: [], artistURL: nil)
        #expect(titled.albumURL == nil, "both are \u{201C}small hours\u{201D} once versions are set aside")
        let one = SongLinkDetails.make(title: "Fen", songURL: nil, albums: [albums[0]], albumTitle: nil, artists: [], artistURL: nil)
        #expect(one.albumURL == url("https://music.apple.com/au/album/small-hours/1"))
    }

    @Test func eachArtistsOwnPage() {
        let details = SongLinkDetails.make(
            title: "Tidewater", songURL: songLink, albums: [], albumTitle: nil,
            artists: [(name: "Brennan", url: url("https://music.apple.com/au/artist/brennan/1000000201")),
                      (name: "Hale", url: url("https://music.apple.com/au/artist/hale/1000000202")),
                      (name: "Hale", url: url("https://music.apple.com/au/artist/hale/1000000202")),
                      (name: "Nobody", url: nil)],
            artistURL: url("https://music.apple.com/WebObjects/MZStore.woa/wa/viewCollaboration?cc=au&ids=1000000201-1000000202"))
        #expect(details.artists.map(\.name) == ["Brennan", "Hale"])
        #expect(details.url(for: .artist) == nil, "two artists: a choice, not one link")
    }

    @Test func theArtistURLWhenTheArtistsAreMissing() {
        let page = url("https://music.apple.com/au/artist/drift-hotel/1000000200")
        let details = SongLinkDetails.make(title: "Low Sun", songURL: songLink, albums: [], albumTitle: nil, artists: [], artistURL: page)
        #expect(details.url(for: .artist) == page)
        let collaboration = SongLinkDetails.make(
            title: "Low Sun", songURL: songLink, albums: [], albumTitle: nil, artists: [],
            artistURL: url("https://music.apple.com/WebObjects/MZStore.woa/wa/viewCollaboration?cc=au&ids=1-2"))
        #expect(collaboration.artists.isEmpty)
    }
}

@Suite struct SongIdentityTests {
    @Test func versionsAreTheSameSong() {
        #expect(SongIdentity.plausiblySame(shownTitle: "Low Sun", catalogTitle: "Low Sun"))
        #expect(SongIdentity.plausiblySame(shownTitle: "low sun", catalogTitle: "Low Sun (2026 Remaster)"))
        #expect(SongIdentity.plausiblySame(shownTitle: "Low Sun - Remastered", catalogTitle: "Low Sun [Live]"))
        #expect(SongIdentity.plausiblySame(shownTitle: "Café Lights", catalogTitle: "Cafe Lights"))
    }

    @Test func aStaleIDNamesAnotherSong() {
        // The album's neighbour, by the same artist.
        #expect(!SongIdentity.plausiblySame(shownTitle: "Low Sun", catalogTitle: "High Tide"))
        #expect(!SongIdentity.plausiblySame(shownTitle: "", catalogTitle: ""))
        #expect(!SongIdentity.plausiblySame(shownTitle: "   ", catalogTitle: "   "))
    }

    /// A title that's all in brackets is still its own song (19 December
    /// 2026: nothing was left of it once brackets were set aside, so it
    /// never matched itself and its links said "Not Available").
    @Test func aTitleAllInBracketsMatchesItself() {
        #expect(SongIdentity.plausiblySame(shownTitle: "(Low Sun)", catalogTitle: "(Low Sun)"))
        #expect(SongIdentity.plausiblySame(shownTitle: "[Untitled]", catalogTitle: "[untitled]"))
        #expect(SongIdentity.plausiblySame(shownTitle: "(Low Sun)", catalogTitle: "(Low Sun) - Remastered"))
        #expect(SongIdentity.plausiblySame(shownTitle: "[Untitled]", catalogTitle: "[Untitled] (2026 Remaster)"))
        #expect(SongIdentity.plausiblySame(shownTitle: "( )", catalogTitle: "( )"))
        #expect(!SongIdentity.plausiblySame(shownTitle: "(Low Sun)", catalogTitle: "(High Tide)"))
        #expect(!SongIdentity.plausiblySame(shownTitle: "(Low Sun)", catalogTitle: "High Tide"))
        // Words outside the brackets still lead, as before.
        #expect(SongIdentity.plausiblySame(shownTitle: "(Out Past) the Harbour Wall", catalogTitle: "The Harbour Wall"))
        #expect(SongIdentity.core("(Low Sun)") == "low sun")
        #expect(SongIdentity.core("[Untitled] (Live)") == "untitled")
    }

    @Test func albums() {
        #expect(SongIdentity.sameAlbum("Small Hours", "Small Hours (Deluxe Edition)"))
        #expect(!SongIdentity.sameAlbum("Small Hours", "Small Hours: Live"))
        #expect(!SongIdentity.sameAlbum("Small Hours", "Ticket Hall"))
        #expect(SongIdentity.sameAlbum("( )", "( )"))
        #expect(SongIdentity.sameAlbum("(Small Hours)", "(Small Hours) [Deluxe Edition]"))
    }
}

@Suite struct SongLinkOfferTests {
    private let playlist = VerifiedPlaylist(name: "Sunday Drive", url: URL(string: "https://music.apple.com/au/playlist/sunday-drive/pl.u-AbC123")!)

    @Test func aCatalogueIDOffersEverything() {
        let offer = SongLinkOffer.make(match: .identified("1000000101"), shownAlbum: "Low Sun", playlist: nil)
        #expect(offer.targets == [.song, .artist, .album, .artwork])
        #expect(offer.playlist == nil)
    }

    @Test func aSearchCountsForTheAlbumOnlyWhenItsTheAlbumShown() {
        let same = SongLinkOffer.make(match: .searched(id: "1", albumTitle: "Low Sun (Deluxe)"), shownAlbum: "Low Sun", playlist: nil)
        #expect(same.targets == [.song, .artist, .album, .artwork])
        let single = SongLinkOffer.make(match: .searched(id: "1", albumTitle: "Low Sun - Single"), shownAlbum: "Small Hours", playlist: nil)
        #expect(single.targets == [.artist], "another album with the same song: only its artist")
    }

    @Test func nothingWithoutAMatch() {
        #expect(SongLinkOffer.make(match: nil, shownAlbum: "Low Sun", playlist: nil) == .none)
    }

    @Test func aPlaylistTakesTheArtworkEvenForASongAppleMusicLacks() {
        let offer = SongLinkOffer.make(match: nil, shownAlbum: "", playlist: playlist)
        #expect(offer.targets == [.artwork])
        #expect(offer.playlist == playlist)
    }

    @Test func noAlbumLineNoAlbumLink() {
        let offer = SongLinkOffer.make(match: .identified("1"), shownAlbum: "  ", playlist: nil)
        #expect(!offer.offers(.album))
        #expect(offer.offers(.artwork))
    }

    @Test func whatATapFoundUnavailableGoes() {
        let offer = SongLinkOffer.make(match: .identified("1"), shownAlbum: "Low Sun", playlist: nil, unavailable: [.artist])
        #expect(offer.targets == [.song, .album, .artwork])
        let none = SongLinkOffer.make(match: .identified("1"), shownAlbum: "Low Sun", playlist: playlist,
                                      unavailable: [.song, .artist, .album, .artwork])
        #expect(none.targets == [.artwork], "the playlist's own page still opens")
    }
}

@Suite struct PlaylistOriginTests {
    private func place(_ name: String, count: Int, index: Int, shuffled: Bool? = nil) -> PlaylistPlace {
        PlaylistPlace(name: name, count: count, index: index, shuffled: shuffled)
    }

    private let sunday = LibraryPlaylist(name: "Sunday Drive", globalID: "pl.u-AbC123", catalogIDs: ["1", "2", "3", "4"],
                                         persistentIDs: [11, 12, 13, 14])

    @Test func theMacsPlaylistByNameWithTheSong() {
        let other = LibraryPlaylist(name: "Late", globalID: nil, catalogIDs: ["3"])
        #expect(PlaylistOrigin.match(place("Sunday Drive", count: 4, index: 2), song: "3", in: [other, sunday]) == sunday)
        #expect(PlaylistOrigin.match(place("sunday drive", count: 4, index: 2), song: "3", in: [other, sunday]) == sunday,
                "case doesn't matter when nothing has the exact name")
    }

    @Test func neverAPlaylistThatMerelyHasTheSong() {
        let other = LibraryPlaylist(name: "Late", globalID: "pl.u-Late", catalogIDs: ["3"])
        #expect(PlaylistOrigin.match(place("Sunday Drive", count: 4, index: 2), song: "3", in: [other]) == nil)
        #expect(PlaylistOrigin.match(place("Sunday Drive", count: 4, index: 2), song: "9", in: [sunday]) == nil,
                "the Mac's playlist here doesn't have the song")
    }

    @Test func twoOfTheSameNameNeedTheMacsCountAndPlace() {
        let copy = LibraryPlaylist(name: "Sunday Drive", globalID: "pl.u-Copy", catalogIDs: ["3", "1"])
        #expect(PlaylistOrigin.match(place("Sunday Drive", count: 4, index: 2), song: "3", in: [copy, sunday]) == sunday)
        let twin = LibraryPlaylist(name: "Sunday Drive", globalID: "pl.u-Twin", catalogIDs: ["1", "2", "3", "4"])
        #expect(PlaylistOrigin.match(place("Sunday Drive", count: 4, index: 2), song: "3", in: [twin, sunday]) == nil,
                "indistinguishable: none rather than a guess")
    }

    @Test func anInvalidPlaceIsIgnored() {
        #expect(PlaylistOrigin.match(place("Sunday Drive", count: 4, index: 9), song: "3", in: [sunday]) == nil)
    }

    @Test func thePlaylistContinueOnIPhoneStartedWhileTheQueueIsStillIt() {
        let remembered = PlaylistPlace(name: "Sunday Drive", cloudID: "pl.u-AbC123", count: 4, index: 0)
        #expect(PlaylistOrigin.confirm(remembered: remembered, playing: 13, queueIndex: 2, shuffled: false, in: [sunday]) == sunday)
        #expect(PlaylistOrigin.confirm(remembered: remembered, playing: 13, queueIndex: 1, shuffled: false, in: [sunday]) == nil,
                "another song at the queue's place: something else plays now")
        #expect(PlaylistOrigin.confirm(remembered: remembered, playing: 13, queueIndex: 2, shuffled: true, in: [sunday]) == nil,
                "shuffled, the queue's place says nothing")
        #expect(PlaylistOrigin.confirm(remembered: remembered, playing: 99, queueIndex: 2, shuffled: false, in: [sunday]) == nil)
    }

    @Test func theRememberedPlaylistByNameWithoutAnID() {
        let remembered = PlaylistPlace(name: "Sunday Drive", count: 4, index: 0)
        #expect(PlaylistOrigin.confirm(remembered: remembered, playing: 12, queueIndex: 1, shuffled: false, in: [sunday]) == sunday)
    }

    @Test func onlyApplesOwnAnswerVerifiesAPage() {
        let page = URL(string: "https://music.apple.com/au/playlist/sunday-drive/pl.u-AbC123")!
        #expect(PlaylistOrigin.verified(sunday, catalogName: "Sunday Drive", catalogURL: page) == VerifiedPlaylist(name: "Sunday Drive", url: page))
        #expect(PlaylistOrigin.verified(sunday, catalogName: "Another", catalogURL: page) == nil)
        #expect(PlaylistOrigin.verified(sunday, catalogName: "Sunday Drive",
                                        catalogURL: URL(string: "https://music.apple.com/au/playlist/x/pl.u-Other")!) == nil)
        let private_ = LibraryPlaylist(name: "Sunday Drive", globalID: nil, catalogIDs: ["1"])
        #expect(PlaylistOrigin.verified(private_, catalogName: "Sunday Drive", catalogURL: page) == nil)
    }
}

@Suite struct SongLinkWordsTests {
    @Test func theArtworkSaysWhereItGoes() {
        #expect(SongLinkWords.action(.artwork, playlist: true) == "View Playlist in Apple Music")
        #expect(SongLinkWords.action(.artwork, playlist: false) == "View Album in Apple Music")
        #expect(SongLinkWords.symbol(.artwork, playlist: false) == SongLinkWords.symbol(.album, playlist: false))
        #expect(SongLinkWords.notReached.contains("\u{2019}"), "curly apostrophes")
    }
}

@Suite struct MacUpNextPlaylistPlaceTests {
    @Test func thePlaylistItselfComesWithItsName() throws {
        let track = TrackMetadata(id: "t1", title: "Low Sun", artist: "Drift Hotel", album: "Low Sun", duration: 200, catalogID: "3")
        var message = PlaybackMessage(revision: 1, state: .playing, elapsedTime: 0, capturedAt: Date(), track: track,
                                      canGoNext: true, canGoPrevious: true)
        message.upNext = []
        message.playlist = PlaylistPlace(name: "Sunday Drive", count: 4, index: 2)
        let upNext = try #require(MacUpNext(message))
        #expect(upNext.source == .playlist(name: "Sunday Drive"))
        #expect(upNext.playlistPlace == PlaylistPlace(name: "Sunday Drive", count: 4, index: 2))
        message.playlist = nil
        message.album = AlbumPlace(title: "Low Sun", count: 10, index: 0)
        #expect(try #require(MacUpNext(message)).playlistPlace == nil)
    }
}
