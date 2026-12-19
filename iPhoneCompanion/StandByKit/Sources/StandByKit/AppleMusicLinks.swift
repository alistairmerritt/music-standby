import Foundation
import StandByProtocol

// Opening the song a player shows in Apple Music on this iPhone (18
// December 2026): its title, artist, album and artwork, for whichever
// device's session that player stands for. These are the rules, kept pure
// for tests; `SongLinks` in the app asks MusicKit and opens the links.
//
// What was found before building it (`Records/apple-music-links-18-dec/`):
// - MusicKit gives each catalogue song, album, artist and playlist a `url`,
//   Apple Music's own link for it. A song's is its album's page with the
//   song picked out (`?i=`): Apple Music has no page for a song on its own.
//   Opened on an iPhone on 6 December 2026 (the song menu, since removed),
//   the album and artist links opened those pages and nothing played.
// - A song by two or more artists has a `viewCollaboration` link for its
//   artist, which Apple Music on the iPhone receives and shows nothing for
//   (6 December 2026). Each artist's own page is used instead.
// - A library playlist has no link of its own that Apple Music on the
//   iPhone opens. One with a catalogue ID (`pl.…`, `pl.u-…`) that Apple
//   Music's catalogue answers for, such as a shared playlist or an Apple
//   Music playlist added to the library, has its catalogue page.

/// What a tap on the song opens in Apple Music.
public enum SongLinkTarget: String, CaseIterable, Hashable, Sendable {
    /// The title: the song's own link, its album with the song picked out.
    case song
    case artist
    case album
    /// The artwork: where the music plays from, when that's known for sure
    /// and Apple Music has a page for it; otherwise the album.
    case artwork
}

/// Apple Music's own pages, and nothing else: never a web search, another
/// site, or a link that could start playback.
public enum AppleMusicPage {
    public enum Kind: String, Sendable { case song, album, artist, playlist }

    public static let host = "music.apple.com"

    /// `url` when it's Apple Music's page for this kind of thing, with only
    /// the song's `i` kept of its query; nil for anything else.
    public static func validated(_ url: URL?, as kind: Kind) -> URL? {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.host?.lowercased() == host else { return nil }
        let path = parts.path.split(separator: "/").map(String.init)
        guard let last = path.last, path.count <= 4 else { return nil }
        let picked = parts.queryItems?.first { $0.name == "i" }?.value
        switch kind {
        case .song:
            // Apple's link for a song: its album's page, `?i=<song>`; or a `/song/` page.
            if path.contains("song") {
                guard isNumeric(last) else { return nil }
                parts.queryItems = nil
            } else {
                guard path.contains("album"), isNumeric(last), let picked, isNumeric(picked) else { return nil }
                parts.queryItems = [URLQueryItem(name: "i", value: picked)]
            }
        case .album:
            guard path.contains("album"), isNumeric(last) else { return nil }
            parts.queryItems = nil
        case .artist:
            guard path.contains("artist"), isNumeric(last) else { return nil }
            parts.queryItems = nil
        case .playlist:
            guard path.contains("playlist"), last.hasPrefix("pl."), last.count <= 64,
                  last.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }) else { return nil }
            parts.queryItems = nil
        }
        return parts.url
    }

    /// The album's page from a song's link (`…/album/<name>/<id>?i=<song>`):
    /// the album the song is on, which a song's catalogue ID names exactly.
    public static func album(fromSongLink url: URL?) -> URL? {
        guard let song = validated(url, as: .song), var parts = URLComponents(url: song, resolvingAgainstBaseURL: false),
              parts.path.split(separator: "/").contains("album") else { return nil }
        parts.queryItems = nil
        return validated(parts.url, as: .album)
    }

    /// The album ID in an album's or a song's link.
    public static func albumID(in url: URL?) -> String? {
        guard let url, url.pathComponents.contains("album"), let last = url.pathComponents.last, isNumeric(last) else { return nil }
        return last
    }

    private static func isNumeric(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 20 && text.allSatisfy { $0.isASCII && $0.isNumber }
    }
}

/// One of a song's artists, with Apple Music's page for them.
public struct LinkedArtist: Equatable, Hashable, Sendable, Identifiable {
    public var name: String
    public var url: URL
    public var id: URL { url }

    public init(name: String, url: URL) {
        self.name = name
        self.url = url
    }
}

/// What Apple Music's catalogue says about one song, for its links: fetched
/// once, when one is first tapped, and kept for the last songs.
public struct SongLinkDetails: Equatable, Sendable {
    /// The catalogue's title, to check a catalogue ID still names this song.
    public var title: String
    public var songURL: URL?
    public var albumURL: URL?
    /// In the catalogue's order. Several for a song by several artists.
    public var artists: [LinkedArtist]

    public init(title: String, songURL: URL?, albumURL: URL?, artists: [LinkedArtist]) {
        self.title = title
        self.songURL = songURL
        self.albumURL = albumURL
        self.artists = artists
    }

    public struct Album: Equatable, Sendable {
        public var id: String
        public var title: String
        public var url: URL?
        public init(id: String, title: String, url: URL?) {
            self.id = id
            self.title = title
            self.url = url
        }
    }

    /// From MusicKit's answer: the song's link, its albums and artists (with
    /// their links), and its `artistURL`.
    /// - The album is the one the song's own link names; else its only
    ///   album; else the one with the album's title; else the song link's
    ///   album page. None when they disagree, rather than a guess.
    /// - The artists are each one's page. Without them, `artistURL` when
    ///   it's an artist's page (a collaboration's link opens nothing).
    public static func make(title: String, songURL: URL?, albums: [Album], albumTitle: String?,
                            artists: [(name: String, url: URL?)], artistURL: URL?) -> SongLinkDetails {
        let song = AppleMusicPage.validated(songURL, as: .song)
        let albumPages = albums.compactMap { album in AppleMusicPage.validated(album.url, as: .album).map { (album, $0) } }
        var albumURL: URL?
        if let id = AppleMusicPage.albumID(in: song) {
            albumURL = albumPages.first { $0.0.id == id }?.1 ?? AppleMusicPage.album(fromSongLink: song)
        } else if albumPages.count == 1 {
            albumURL = albumPages[0].1
        } else if let albumTitle {
            let titled = albumPages.filter { SongIdentity.fold($0.0.title) == SongIdentity.fold(albumTitle) }
            if titled.count == 1 { albumURL = titled[0].1 }
        }
        var linked: [LinkedArtist] = []
        for artist in artists {
            guard let url = AppleMusicPage.validated(artist.url, as: .artist), !artist.name.isEmpty,
                  !linked.contains(where: { $0.url == url }) else { continue }
            linked.append(LinkedArtist(name: artist.name, url: url))
        }
        if linked.isEmpty, let url = AppleMusicPage.validated(artistURL, as: .artist) {
            linked = [LinkedArtist(name: "", url: url)]
        }
        return SongLinkDetails(title: title, songURL: song, albumURL: albumURL, artists: linked)
    }

    /// The link for a tap on the title or the album.
    public func url(for target: SongLinkTarget) -> URL? {
        switch target {
        case .song: songURL
        case .album, .artwork: albumURL
        case .artist: artists.count == 1 ? artists[0].url : nil
        }
    }
}

/// Telling whether a catalogue song is the song a player shows.
public enum SongIdentity {
    public static func fold(_ text: String) -> String {
        CatalogCandidate.fold(text)
    }

    /// A title without what versions add to it: "Song (Live)", "Song [2011
    /// Remaster]" and "Song - Remastered" are all "song".
    ///
    /// A title that's all in brackets, as "(Song)" or "[Untitled] (Live)",
    /// keeps the words of its first bracketed part: "song", "untitled".
    /// Set aside like the rest, nothing was left of it, so a song called that
    /// never matched itself and its links said "Not Available" (19 December
    /// 2026). A title of only brackets and spaces is compared whole.
    public static func core(_ title: String) -> String {
        let folded = fold(title)
        var text = folded
        for (open, close) in [("(", ")"), ("[", "]")] {
            while let start = text.range(of: open), let end = text.range(of: close, range: start.upperBound..<text.endIndex) {
                text.removeSubrange(start.lowerBound..<end.upperBound)
            }
        }
        if let dash = text.range(of: " - ") { text = String(text[..<dash.lowerBound]) }
        let stripped = words(text)
        if !stripped.isEmpty { return stripped }
        let first = firstBracketedPart(of: folded)
        return first.isEmpty ? words(folded) : first
    }

    private static func words(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The words inside a title's first "(…)" or "[…]".
    private static func firstBracketedPart(of text: String) -> String {
        guard let start = text.firstIndex(where: { $0 == "(" || $0 == "[" }) else { return "" }
        let close: Character = text[start] == "(" ? ")" : "]"
        let inside = text[text.index(after: start)...]
        guard let end = inside.firstIndex(of: close) else { return "" }
        return words(String(inside[..<end]))
    }

    /// Whether a catalogue ID still names the song shown: the titles match,
    /// once what versions add is set aside. A stale ID, as after Music on
    /// the Mac renumbers its songs, tends to name the album's neighbours or
    /// the artist's other songs (1 December 2026), so the artist alone
    /// isn't enough.
    public static func plausiblySame(shownTitle: String, catalogTitle: String) -> Bool {
        let shown = core(shownTitle), catalog = core(catalogTitle)
        return !shown.isEmpty && shown == catalog
    }

    /// Whether two album titles name the same album, set aside as titles are.
    public static func sameAlbum(_ a: String, _ b: String) -> Bool {
        let x = core(a), y = core(b)
        return !x.isEmpty && x == y
    }
}

/// How the song a player shows was matched with Apple Music's catalogue.
public enum SongCatalogMatch: Equatable, Sendable {
    /// By its catalogue ID: the Mac's (Music's own, for a library song) or
    /// this iPhone's (what Apple Music plays). Names the song and its album.
    case identified(String)
    /// Found by a search (`CatalogCandidate.best`: the title, the lead
    /// artist and the length), for a song with no catalogue ID. Its album
    /// counts only when its title is the album the player shows.
    case searched(id: String, albumTitle: String)

    public var id: String {
        switch self {
        case .identified(let id): id
        case .searched(let id, _): id
        }
    }
}

/// A playlist the music is known to play from, with Apple Music's page for it.
public struct VerifiedPlaylist: Equatable, Hashable, Sendable {
    public var name: String
    public var url: URL

    public init(name: String, url: URL) {
        self.name = name
        self.url = url
    }
}

/// What a player offers to open for its song.
public struct SongLinkOffer: Equatable, Sendable {
    public var targets: Set<SongLinkTarget>
    /// Where the artwork goes when it's a playlist; otherwise the album.
    public var playlist: VerifiedPlaylist?

    public init(targets: Set<SongLinkTarget> = [], playlist: VerifiedPlaylist? = nil) {
        self.targets = targets
        self.playlist = playlist
    }

    public static let none = SongLinkOffer()

    public func offers(_ target: SongLinkTarget) -> Bool { targets.contains(target) }

    /// - With the song's catalogue ID: the title, the artist, the album and
    ///   the artwork.
    /// - Found by a search: the artist; the title, the album and the
    ///   artwork only when the match is on the album shown, so a single or
    ///   a compilation with the same song isn't opened for it.
    /// - A known playlist with a page: the artwork, even for a song Apple
    ///   Music doesn't have.
    /// - Never the album without an album line, nor what a tap has since
    ///   found unavailable.
    public static func make(match: SongCatalogMatch?, shownAlbum: String, playlist: VerifiedPlaylist?,
                            unavailable: Set<SongLinkTarget> = []) -> SongLinkOffer {
        var targets: Set<SongLinkTarget> = []
        switch match {
        case .identified?:
            targets = [.song, .artist, .album, .artwork]
        case .searched(_, let albumTitle)?:
            targets = [.artist]
            if SongIdentity.sameAlbum(albumTitle, shownAlbum) { targets.formUnion([.song, .album, .artwork]) }
        case nil:
            break
        }
        if shownAlbum.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { targets.remove(.album) }
        targets.subtract(unavailable)
        if playlist != nil { targets.insert(.artwork) }
        return SongLinkOffer(targets: targets, playlist: playlist)
    }
}

// MARK: Where the music plays from

/// A library playlist on this iPhone, as `PlaylistOrigin` needs it.
public struct LibraryPlaylist: Equatable, Sendable {
    public var name: String
    /// Apple Music's ID (`MPMediaPlaylist.cloudGlobalID`): `pl.u-…` or
    /// `pl.…`. Nil when it has none, as a playlist only in the library.
    public var globalID: String?
    /// Its songs' catalogue IDs, in order; nil for a song with none.
    public var catalogIDs: [String?]
    /// Its songs' library IDs, in order, for Music's queue on this iPhone.
    public var persistentIDs: [UInt64]

    public init(name: String, globalID: String?, catalogIDs: [String?], persistentIDs: [UInt64] = []) {
        self.name = name
        self.globalID = globalID.flatMap { $0.isEmpty ? nil : $0 }
        self.catalogIDs = catalogIDs
        self.persistentIDs = persistentIDs
    }
}

/// Which library playlist the music plays from, only when that's known: a
/// playlist that merely has the song never counts.
public enum PlaylistOrigin {
    /// The Mac's playlist (`PlaybackMessage.playlist`) among this iPhone's.
    /// The Mac tells it from Music's queue (each song in Up Next says which
    /// playlist it came from), so it's where the music plays from, not one
    /// of the playlists that have the song. Library playlists sync between
    /// the two, so here it's the one with its name (exactly, else ignoring
    /// case and accents) that has the song. Two or more such: the one with
    /// the Mac's count and the song at the Mac's place, or none.
    public static func match(_ place: PlaylistPlace, song catalogID: String, in library: [LibraryPlaylist]) -> LibraryPlaylist? {
        guard place.isValid else { return nil }
        var named = library.filter { $0.name == place.name }
        if named.isEmpty {
            named = library.filter { $0.name.compare(place.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        }
        let having = named.filter { $0.catalogIDs.contains(catalogID) }
        if having.count == 1 { return having[0] }
        let placed = having.filter {
            $0.catalogIDs.count == place.count && $0.catalogIDs.indices.contains(place.index) && $0.catalogIDs[place.index] == catalogID
        }
        return placed.count == 1 ? placed[0] : nil
    }

    /// The playlist Continue on iPhone last started here (`HandoverMemory`),
    /// while Music's queue here is still it: not shuffled, and the song
    /// playing is the playlist's song at the queue's place. Music's queue
    /// counts songs Apple Music no longer has, which the list leaves out
    /// (`PlaylistQueue`), so past one of those it can't be told, and it's nil.
    public static func confirm(remembered: PlaylistPlace, playing persistentID: UInt64, queueIndex: Int, shuffled: Bool,
                               in library: [LibraryPlaylist]) -> LibraryPlaylist? {
        guard remembered.isValid, !shuffled, persistentID != 0, queueIndex >= 0 else { return nil }
        let byID = remembered.knownCloudID.map { id in library.filter { $0.globalID == id } } ?? []
        let candidates = byID.isEmpty ? library.filter { $0.name == remembered.name } : byID
        let confirmed = candidates.filter {
            $0.persistentIDs.indices.contains(queueIndex) && $0.persistentIDs[queueIndex] == persistentID
        }
        return confirmed.count == 1 ? confirmed[0] : nil
    }

    /// Whether Apple Music's catalogue answer is this playlist: its page,
    /// and its name.
    public static func verified(_ playlist: LibraryPlaylist, catalogName: String?, catalogURL: URL?) -> VerifiedPlaylist? {
        guard playlist.globalID != nil, let url = AppleMusicPage.validated(catalogURL, as: .playlist),
              let catalogName, SongIdentity.fold(catalogName) == SongIdentity.fold(playlist.name),
              url.lastPathComponent == playlist.globalID else { return nil }
        return VerifiedPlaylist(name: playlist.name, url: url)
    }
}

// MARK: Words

/// What the links are called, in VoiceOver's actions and the artwork's menu.
/// "View … in Apple Music", as the song menu said them (6 December 2026),
/// with Apple Music's symbols.
public enum SongLinkWords {
    public static func action(_ target: SongLinkTarget, playlist: Bool) -> String {
        switch target {
        case .song: "View Song in Apple Music"
        case .artist: "View Artist in Apple Music"
        case .album: "View Album in Apple Music"
        case .artwork: playlist ? "View Playlist in Apple Music" : "View Album in Apple Music"
        }
    }

    public static func symbol(_ target: SongLinkTarget, playlist: Bool) -> String {
        switch target {
        case .song: "music.note"
        case .artist: "music.microphone"
        case .album: "square.stack"
        case .artwork: playlist ? "music.note.list" : "square.stack"
        }
    }

    /// The choice of artists, for a song by several.
    public static let chooseArtist = "View Artist in Apple Music"

    /// When a tap opens nothing: Apple Music doesn't have it in this
    /// country or region, or no longer does.
    public static let notAvailable = "Not Available in Apple Music"
    /// When Apple Music couldn't be asked: offline, or its servers didn't answer.
    public static let notReached = "Couldn’t Reach Apple Music"
}
