import MediaPlayer
import MusicKit
import Observation
import StandByKit

/// What the song menu on Home can do with the Mac's song (5 December 2026):
/// open it, or its artist, in Apple Music here, and add it to the library.
/// All on the phone, through MusicKit: the library is the account's, so the
/// Mac sees an added song once Sync Library brings it there. Nothing here is
/// ever removed from the library.
///
/// The song is looked up once it has played a moment while Home shows: by
/// the Mac's catalogue ID (one request), or by title, artist and length when
/// the Mac has none (a search, then that request). Answers are kept in
/// memory for the last 64 songs, so a song played again isn't asked about
/// twice, and a lookup for a song that has since changed is cancelled.
/// Without Apple Music access, nothing is looked up and the menu offers
/// only Up Next.
///
/// Why not look up only when the menu opens (review, 5 December 2026):
/// SwiftUI says nothing when a `Menu` opens. Its items' `onAppear` ran once
/// across two openings in the Simulator, so the menu would open without
/// the song's items and gain them while open.
@MainActor
@Observable
final class SongActions {
    enum Adding: Equatable {
        case idle, adding, added
    }

    /// The Mac's song this is about (`TrackMetadata.id`).
    private(set) var trackID: String?
    /// Apple Music's page for the song, which is its album's, with the song picked out.
    private(set) var songURL: URL?
    private(set) var artistURL: URL?
    private(set) var library: SongLibraryState = .unknown
    /// Whether this phone can add to the library: Sync Library is on
    /// (`MusicSubscription.hasCloudLibraryEnabled`). Asked again with the
    /// library, so turning it on in Settings shows on coming back.
    private(set) var canAddToLibrary = false
    /// For this song. Once added, it stays In Library for as long as it
    /// plays: the phone's library can take a while to show the add.
    private(set) var adding: Adding = .idle
    /// Why the last Add to Library failed, for the alert. Kept if the song
    /// changes meanwhile, so a failure is never silent.
    private(set) var failure: String?
    /// For an Add to Library that finished: shown briefly on Home.
    private(set) var confirmation: String?

    /// What Apple Music said about a song.
    enum Found: Sendable {
        case song(Song)
        /// Apple Music has no such song: nothing to offer.
        case absent
    }

    @ObservationIgnored private var song: Song?
    /// The Mac's title for the song: the menu's heading, and named if the
    /// song changes while adding.
    private(set) var trackTitle: String?
    /// The lookup for this song and the Mac's catalogue ID, shared by every
    /// follow of it, so an older follow can't leave another song behind. Nil
    /// when it couldn't be told (no access, offline, cancelled): asked again.
    @ObservationIgnored private var lookup: (key: String, task: Task<Found?, Never>)?
    /// Answers for recent songs, by `key`. Memory only.
    @ObservationIgnored private var found = RecentCache<String, Found>(limit: 64)
    /// Counts follows: only the newest one changes anything.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var confirmationTask: Task<Void, Never>?

    /// Whether what's here is about this song (the one Home shows).
    func isAbout(_ trackID: String?) -> Bool {
        trackID != nil && self.trackID == trackID
    }

    /// The Mac's song changed: the last one's items go at once, before the
    /// lookup, which waits until the song has played a moment. So the menu
    /// never offers a song that has gone for the one playing now.
    func songChanged(to track: TrackMetadata?) {
        guard lookup?.key != track.map(Self.key) || trackID != track?.id else { return }
        generation += 1
        lookup?.task.cancel()
        clear()
        trackID = track?.id
        trackTitle = track?.title
    }

    /// Looks the song up afresh when it's another song, or the Mac has
    /// since found its catalogue ID; checks the library again either way,
    /// so an add made in Apple Music shows.
    func follow(_ track: TrackMetadata?, source: MacUpNext.Source?) async {
        generation += 1
        let current = generation
        guard let track else { return clear() }
        let key = Self.key(track)
        if lookup?.key != key {
            // A song no longer playing isn't looked up any further.
            lookup?.task.cancel()
            clear()
            trackID = track.id
            trackTitle = track.title
            let known = found.value(for: key)
            lookup = (key, Task { () -> Found? in
                if let known { return known }
                return await Self.find(track)
            })
        }
        guard let task = lookup?.task else { return }
        let answer = await task.value
        guard current == generation else { return }
        if let answer { found.insert(answer, for: key) }
        let resolvedSong: Song? = if case .song(let match)? = answer { match } else { nil }
        song = resolvedSong
        songURL = resolvedSong?.url
        artistURL = ArtistLink.page(resolvedSong?.artistURL)
        // An add under way, or done, decides this song's state.
        guard adding == .idle else { return }
        let resolved = resolvedSong?.id.rawValue
        // Off the main thread: the scan reads every song's details.
        let has: Bool? = if let resolved { await Task.detached { Self.phoneLibraryHas(resolved) }.value } else { nil }
        let canAdd = resolved != nil ? await Self.syncLibraryIsOn() : false
        guard current == generation, adding == .idle else { return }
        canAddToLibrary = canAdd
        library = SongLibraryState.assess(macCatalogID: track.catalogID, resolvedCatalogID: resolved, source: source,
                                          phoneLibraryHas: { _ in has })
    }

    /// Adds the song to the Apple Music library: the one the menu showed
    /// (`expected`), or nothing if it has changed since. One at a time; a
    /// second tap while adding does nothing.
    func addToLibrary(expecting expected: String) async {
        guard trackID == expected, let song, library == .notInLibrary, canAddToLibrary, adding == .idle else { return }
        let title = trackTitle ?? song.title
        adding = .adding
        do {
            try await MusicLibrary.shared.add(song)
            finishAdding(song, added: true)
            confirm(trackID == expected ? "Added to Library" : "Added \u{201C}\(title)\u{201D} to Library")
        } catch MusicLibrary.Error.itemAlreadyAdded {
            // Added elsewhere since the library was checked: it's there, as asked.
            finishAdding(song, added: true)
            confirm(trackID == expected ? "Already in Library" : "\u{201C}\(title)\u{201D} Already in Library")
        } catch {
            finishAdding(song, added: false)
            failure = SystemMusicPhonePlayer.describe(addError: error)
            // Named if another song plays now, so the alert isn't read as about that one.
            failedSong = trackID == expected ? nil : title
        }
    }

    /// The song an add failed for, when another one plays now.
    private(set) var failedSong: String?

    func dismissFailure() {
        failure = nil
        failedSong = nil
    }

    /// The song may have changed while adding: its state is left alone then.
    private func finishAdding(_ target: Song, added: Bool) {
        guard song?.id == target.id, adding == .adding else { return }
        adding = added ? .added : .idle
        if added { library = .inLibrary }
    }

    private func confirm(_ text: String) {
        confirmation = text
        confirmationTask?.cancel()
        confirmationTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.confirmation = nil
        }
    }

    private func clear() {
        trackID = nil
        trackTitle = nil
        lookup = nil
        song = nil
        songURL = nil
        artistURL = nil
        library = .unknown
        canAddToLibrary = false
        adding = .idle
    }

    #if DEBUG
    /// `-screenshotSongMenu`: the menu as it is for a song Apple Music has
    /// and the library hasn't, for the demo's invented songs. Its items open
    /// Apple Music's front page; Add to Library does nothing (no song).
    func showDemo(trackID: String, title: String) {
        clear()
        self.trackID = trackID
        trackTitle = title
        songURL = URL(string: "https://music.apple.com/")
        artistURL = songURL
        library = .notInLibrary
        canAddToLibrary = true
    }
    #endif

    // MARK: Apple Music

    private static func key(_ track: TrackMetadata) -> String {
        "\(track.id)|\(track.catalogID ?? "")"
    }

    /// The catalogue's song: by the Mac's ID, else the artist's own song of
    /// about the same length (`CatalogCandidate.best`, as Continue on iPhone
    /// finds one). `.absent` for a song Apple Music doesn't have; nil when it
    /// can't be told (no Apple Music access, offline, or cancelled), so it's
    /// asked again rather than remembered.
    private static func find(_ track: TrackMetadata) async -> Found? {
        guard MusicAuthorization.currentStatus == .authorized, !Task.isCancelled else { return nil }
        var id = track.catalogID
        if id == nil {
            var request = MusicCatalogSearchRequest(term: "\(track.title) \(track.artist)", types: [Song.self])
            request.limit = 15
            guard let songs = try? await request.response().songs else { return nil }
            let candidates = songs.map { CatalogCandidate(id: $0.id.rawValue, title: $0.title, artist: $0.artistName, duration: $0.duration) }
            id = CatalogCandidate.best(title: track.title, artist: track.artist, duration: track.duration, in: candidates)?.id
            guard id != nil else { return .absent }
        }
        // Not for a song that has changed while searching.
        guard let id, !Task.isCancelled else { return nil }
        var request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
        // The artist's link is an extended attribute: nil unless asked for.
        request.properties = [.artistURL]
        guard let songs = try? await request.response().items, !Task.isCancelled else { return nil }
        return songs.first.map(Found.song) ?? .absent
    }

    /// False when Sync Library is off, or it can't be told: Add to Library
    /// would only fail, so it isn't offered.
    private static func syncLibraryIsOn() async -> Bool {
        (try? await MusicSubscription.current)?.hasCloudLibraryEnabled ?? false
    }

    /// Whether this phone's library has a song with this catalogue ID. Nil
    /// when the library can't be read. MediaPlayer can't filter by it, so the
    /// songs are scanned, as `SystemMusicPhonePlayer` does (milliseconds for
    /// thousands of songs).
    private nonisolated static func phoneLibraryHas(_ catalogID: String) -> Bool? {
        guard MPMediaLibrary.authorizationStatus() == .authorized else { return nil }
        guard let items = MPMediaQuery.songs().items else { return nil }
        return items.contains { $0.playbackStoreID == catalogID }
    }
}
