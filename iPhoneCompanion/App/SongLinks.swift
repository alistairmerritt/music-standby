import MediaPlayer
import MusicKit
import Observation
import os
import StandByKit
import SwiftUI

private let linksLog = Logger(subsystem: "com.alistairmerritt.MusicStandBy", category: "links")

/// Opens the song a player shows in Apple Music on this iPhone (18 December
/// 2026): its title, artist, album and artwork. One per session, as
/// `SongActions` is: Home's Mac player and the Mac's sheet use the Mac's;
/// this iPhone's player and its sheet use this iPhone's. So a tap always
/// opens the song of the player tapped, whichever device leads. Opening
/// Apple Music plays, pauses and moves nothing, and nothing is sent to the
/// Mac.
///
/// It asks Apple Music as little as it can:
/// - Which taps open something is known without asking: the song's
///   catalogue ID, or what Add to Library's search already found.
/// - The song's links are fetched when one is first tapped (one catalogue
///   request), and kept for the last 64 songs.
/// - A playlist the music plays from is looked up in this iPhone's library
///   (milliseconds, nothing sent), then once in Apple Music's catalogue to
///   see it has a page; that answer is kept for the app's run.
/// - Only while Second Chair is open on screen, as `SongActions`.
/// The rules are `SongLinkOffer`, `SongLinkDetails` and `PlaylistOrigin`.
@MainActor
@Observable
final class SongLinks {
    /// Where the music plays from, as far as is known for this session.
    enum Context: Equatable {
        /// The Mac's library playlist (`PlaybackMessage.playlist`).
        case macPlaylist(PlaylistPlace)
        /// The playlist Continue on iPhone last started here, if Music's
        /// queue is still it.
        case phoneRemembered(PlaylistPlace)
    }

    /// The song this is about (`TrackMetadata.id`).
    private(set) var trackID: String?
    private(set) var offer = SongLinkOffer.none
    /// The song's title, for the artwork menu's heading.
    private(set) var trackTitle: String?
    /// A song by several artists: their choice, after a tap on the artist.
    var artistChoice: ArtistChoice?
    /// A tap that opened nothing, said briefly at the foot of the screen.
    private(set) var notice: String?

    struct ArtistChoice: Identifiable, Equatable {
        let id = UUID()
        let songTitle: String
        let artists: [LinkedArtist]
        /// Where the artist was tapped, so the choice opens there.
        let surface: Surface
    }

    /// Where a song's lines are shown (`songLinkSurface`).
    enum Surface: Equatable {
        case home, sheet
    }

    @ObservationIgnored private var track: TrackMetadata?
    @ObservationIgnored private var match: SongCatalogMatch?
    @ObservationIgnored private var unavailable: Set<SongLinkTarget> = []
    @ObservationIgnored private var playlist: VerifiedPlaylist?
    /// Catalogue answers by catalogue ID: the song's links, or nil when
    /// Apple Music has no such song. Memory only.
    @ObservationIgnored private var details = RecentCache<String, SongLinkDetails?>(limit: 64)
    /// Playlist pages by Apple Music ID, or nil when its catalogue has none.
    @ObservationIgnored private var pages = RecentCache<String, VerifiedPlaylist?>(limit: 32)
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    #if DEBUG
    /// `-screenshotLinks`: the demo's invented songs have invented links.
    @ObservationIgnored private var demo = false
    #endif

    /// Whether this tap opens something for the song shown.
    func offers(_ target: SongLinkTarget, for trackID: String?) -> Bool {
        trackID != nil && self.trackID == trackID && offer.offers(target)
    }

    /// The song changed: the last one's links go at once, so a tap never
    /// opens a song that has gone for the one shown now.
    func songChanged(to track: TrackMetadata?) {
        guard track?.id != trackID || track?.catalogID != self.track?.catalogID else { return }
        generation += 1
        trackID = track?.id
        trackTitle = track?.title
        self.track = track
        match = nil
        unavailable = []
        playlist = nil
        offer = .none
    }

    /// What can be opened for the song, from what's known: its catalogue
    /// ID, or Add to Library's search (`searched`); then where it plays
    /// from. Checked again on each call, so a playlist that has since
    /// started or ended shows.
    func follow(_ track: TrackMetadata?, searched: Song?, context: Context?, phone: SystemMusicPhonePlayer?) async {
        #if DEBUG
        if demo { return }
        #endif
        songChanged(to: track)
        guard let track, MusicAuthorization.currentStatus == .authorized else { return offer = .none }
        generation += 1
        let current = generation
        if let id = track.catalogID {
            match = .identified(id)
        } else if let searched {
            match = .searched(id: searched.id.rawValue, albumTitle: searched.albumTitle ?? "")
        } else {
            match = nil
        }
        update()
        let found = await origin(of: track, in: context, phone: phone)
        guard current == generation else { return }
        playlist = found
        update()
    }

    private func update() {
        offer = SongLinkOffer.make(match: match, shownAlbum: track?.album ?? "", playlist: playlist, unavailable: unavailable)
    }

    /// Opens what was tapped, for the song it was tapped on: if the song
    /// changes while its links are fetched, they still open, as that's the
    /// song tapped.
    func open(_ target: SongLinkTarget, expecting trackID: String, from surface: Surface = .home,
              with openURL: OpenURLAction) async {
        guard self.trackID == trackID, offer.offers(target), let track else { return }
        if target == .artwork, let playlist = offer.playlist {
            linksLog.debug("opening the playlist the music plays from")
            return go(playlist.url, with: openURL)
        }
        guard let match else { return }
        switch await page(target, of: track, match: match) {
        case .page(let url):
            linksLog.debug("opening the song's \(target.rawValue, privacy: .public) page")
            go(url, with: openURL)
        case .artists(let artists):
            artistChoice = ArtistChoice(songTitle: track.title, artists: artists, surface: surface)
        case .notReached:
            say(SongLinkWords.notReached)
        case .notAvailable(let targets):
            markUnavailable(targets, for: trackID)
            say(SongLinkWords.notAvailable)
        }
    }

    /// Open in Apple Music, under the player (19 December 2026):
    /// the song, as a tap on its title opens it. When the song can't be
    /// opened (nothing identifies it, Apple Music doesn't have it, or
    /// Apple Music couldn't be asked), Apple Music itself opens instead,
    /// with no notice: the button says it opens Apple Music, so it never
    /// does nothing.
    ///
    /// In the moment after the song changes, before `follow` has run, the
    /// song's catalogue ID is enough, as it is for `follow`.
    func openInAppleMusic(with openURL: OpenURLAction) async {
        if let trackID, let track {
            if match == nil, let id = track.catalogID, MusicAuthorization.currentStatus == .authorized {
                match = .identified(id)
                update()
            }
            if offer.offers(.song), let match {
                switch await page(.song, of: track, match: match) {
                case .page(let url):
                    linksLog.debug("opening the song's page")
                    return go(url, with: openURL)
                case .notAvailable(let targets):
                    markUnavailable(targets, for: trackID)
                case .artists, .notReached:
                    break
                }
            }
        }
        linksLog.debug("opening Apple Music: the song couldn't be opened")
        #if DEBUG
        if demo { return say("Opens Apple Music", for: 6) }
        #endif
        openURL(SystemMusicPhonePlayer.appURL)
    }

    /// What a tap on `target` finds in Apple Music for the song.
    private enum Found {
        case page(URL)
        /// A song by several artists, for their choice.
        case artists([LinkedArtist])
        /// Apple Music couldn't be asked.
        case notReached
        /// Apple Music doesn't have these for the song.
        case notAvailable(Set<SongLinkTarget>)
    }

    private func page(_ target: SongLinkTarget, of track: TrackMetadata, match: SongCatalogMatch) async -> Found {
        let fetched: SongLinkDetails??
        #if DEBUG
        fetched = demo ? Self.demoDetails(for: track) : await self.fetched(match.id)
        #else
        fetched = await self.fetched(match.id)
        #endif
        guard case .some(let answer) = fetched else { return .notReached }
        // Apple Music has no such song now, or the ID names another song
        // (a stale ID): nothing of it opens.
        guard let found = answer, SongIdentity.plausiblySame(shownTitle: track.title, catalogTitle: found.title) || match.isSearched else {
            return .notAvailable([.song, .album, .artwork, .artist])
        }
        if target == .artist, found.artists.count > 1 { return .artists(found.artists) }
        guard let url = found.url(for: target) else {
            return .notAvailable(target == .album || target == .artwork ? [.album, .artwork] : [target])
        }
        return .page(url)
    }

    func open(_ artist: LinkedArtist, with openURL: OpenURLAction) {
        artistChoice = nil
        go(artist.url, with: openURL)
    }

    /// Apple Music's page, through the system: the Music app opens it.
    private func go(_ url: URL, with openURL: OpenURLAction) {
        #if DEBUG
        // The demo stays in Second Chair, and says what would open.
        if demo { return say("Opens " + url.path + (url.query.map { "?" + $0 } ?? ""), for: 6) }
        #endif
        openURL(url)
    }

    private func markUnavailable(_ targets: Set<SongLinkTarget>, for trackID: String) {
        guard self.trackID == trackID else { return }
        unavailable.formUnion(targets)
        update()
    }

    private func say(_ text: String, for seconds: Double = 2) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }

    // MARK: Apple Music

    /// The song's links: kept, or fetched now. `.some(nil)` when Apple
    /// Music has no such song; nil when it couldn't be asked.
    private func fetched(_ id: String) async -> SongLinkDetails?? {
        if let kept = details.value(for: id) { return .some(kept) }
        guard let answer = await Self.fetchDetails(id) else { return nil }
        details.insert(answer, for: id)
        return .some(answer)
    }

    /// One catalogue request: the song with its albums and artists.
    private static func fetchDetails(_ id: String) async -> SongLinkDetails?? {
        guard MusicAuthorization.currentStatus == .authorized else { return nil }
        var request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
        request.properties = [.albums, .artists, .artistURL]
        do {
            guard let song = try await request.response().items.first else { return .some(nil) }
            let albums = (song.albums.map(Array.init) ?? []).map { SongLinkDetails.Album(id: $0.id.rawValue, title: $0.title, url: $0.url) }
            let artists = (song.artists.map(Array.init) ?? []).map { (name: $0.name, url: $0.url) }
            return .some(SongLinkDetails.make(title: song.title, songURL: song.url, albums: albums, albumTitle: song.albumTitle,
                                              artists: artists, artistURL: song.artistURL))
        } catch {
            linksLog.debug("the song's links couldn't be fetched: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The playlist the music plays from, when it's known and Apple Music
    /// has a page for it; nil otherwise, and the artwork opens the album.
    private func origin(of track: TrackMetadata, in context: Context?, phone: SystemMusicPhonePlayer?) async -> VerifiedPlaylist? {
        guard let context else { return nil }
        let found: LibraryPlaylist?
        switch context {
        case .macPlaylist(let place):
            guard let song = track.catalogID else { return nil }
            let library = await Self.libraryPlaylists(named: [place.name])
            found = PlaylistOrigin.match(place, song: song, in: library)
        case .phoneRemembered(let remembered):
            // Only while Music here plays this session's song.
            guard let phone, let queue = phone.queuePosition(), queue.catalogID == track.catalogID || track.catalogID == nil else { return nil }
            let library = await Self.libraryPlaylists(named: [remembered.name], cloudID: remembered.knownCloudID)
            found = PlaylistOrigin.confirm(remembered: remembered, playing: queue.persistentID, queueIndex: queue.index,
                                           shuffled: queue.shuffled, in: library)
        }
        guard let found, let globalID = found.globalID else { return nil }
        if let kept = pages.value(for: globalID) { return kept }
        guard let page = await Self.page(for: found) else { return nil }
        pages.insert(page, for: globalID)
        return page
    }

    /// Apple Music's catalogue page for a library playlist: one request.
    /// `.some(nil)` when the catalogue has none, as for a playlist only in
    /// the library; nil when it couldn't be asked.
    private static func page(for playlist: LibraryPlaylist) async -> VerifiedPlaylist?? {
        guard let globalID = playlist.globalID, MusicAuthorization.currentStatus == .authorized else { return nil }
        let request = MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: MusicItemID(globalID))
        do {
            let found = try await request.response().items.first
            let page = PlaylistOrigin.verified(playlist, catalogName: found?.name, catalogURL: found?.url)
            linksLog.debug("the playlist \(page == nil ? "has no page" : "has a page", privacy: .public) in Apple Music")
            return .some(page)
        } catch {
            return nil
        }
    }

    /// This iPhone's library playlists with these names (or this Apple
    /// Music ID), with their songs. Off the main thread: it reads every
    /// one of their songs.
    private nonisolated static func libraryPlaylists(named names: Set<String>, cloudID: String? = nil) async -> [LibraryPlaylist] {
        await Task.detached(priority: .userInitiated) {
            guard MPMediaLibrary.authorizationStatus() == .authorized else { return [] }
            let all = (MPMediaQuery.playlists().collections ?? []).compactMap { $0 as? MPMediaPlaylist }
            let folded = Set(names.map(SongIdentity.fold))
            return all.filter { playlist in
                if let cloudID, playlist.cloudGlobalID == cloudID { return true }
                return playlist.name.map { folded.contains(SongIdentity.fold($0)) } ?? false
            }.map { playlist in
                let items = playlist.items
                return LibraryPlaylist(name: playlist.name ?? "", globalID: playlist.cloudGlobalID,
                                       catalogIDs: items.map { $0.playbackStoreID.isEmpty || $0.playbackStoreID == "0" ? nil : $0.playbackStoreID },
                                       persistentIDs: items.map(\.persistentID))
            }
        }.value
    }
}

private extension SongCatalogMatch {
    var isSearched: Bool {
        if case .searched = self { return true }
        return false
    }
}

// MARK: Demo

#if DEBUG
extension SongLinks {
    /// `-screenshotLinks [playlist|album|search|elsewhere|none]`: the demo's
    /// songs as if Apple Music had them, with invented links that name the
    /// song. A tap shows the link instead of opening it, so a screenshot
    /// shows which session's song it would open.
    func showDemo(_ track: TrackMetadata?, mode: String) {
        songChanged(to: track)
        guard let track else { return }
        demo = true
        let id = track.catalogID ?? "1000000101"
        match = switch mode {
        case "none": nil
        case "search": .searched(id: id, albumTitle: track.album + " - Single")
        case "elsewhere": .searched(id: id, albumTitle: "Collected Songs")
        default: .identified(id)
        }
        playlist = mode == "playlist"
            ? VerifiedPlaylist(name: "Sunday Drive", url: URL(string: "https://music.apple.com/us/playlist/sunday-drive/pl.u-Demo\(id)")!)
            : nil
        update()
    }

    private static func slug(_ text: String) -> String {
        SongIdentity.fold(text).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "-")
    }

    static func demoDetails(for track: TrackMetadata) -> SongLinkDetails?? {
        let id = track.catalogID ?? "1000000101"
        let album = "https://music.apple.com/us/album/\(slug(track.album))/\(id)0"
        let names = track.artist.components(separatedBy: " & ")
        let artists = names.enumerated().map { n, name in
            (name: name, url: URL(string: "https://music.apple.com/us/artist/\(slug(name))/\(id)\(n + 1)"))
        }
        return .some(SongLinkDetails.make(title: track.title, songURL: URL(string: "\(album)?i=\(id)"), albums: [], albumTitle: track.album,
                                          artists: artists, artistURL: nil))
    }
}
#endif
