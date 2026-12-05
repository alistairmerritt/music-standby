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
/// The song is looked up once per song while Home shows: by the Mac's
/// catalogue ID, or by title, artist and length when the Mac has none.
/// Without Apple Music access, nothing is looked up and the menu offers
/// only Up Next.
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

    @ObservationIgnored private var song: Song?
    /// The lookup for this song and the Mac's catalogue ID, shared by every
    /// follow of it, so an older follow can't leave another song behind.
    @ObservationIgnored private var lookup: (key: String, task: Task<Song?, Never>)?
    /// Counts follows: only the newest one changes anything.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var confirmationTask: Task<Void, Never>?

    /// Looks the song up afresh when it's another song, or the Mac has
    /// since found its catalogue ID; checks the library again either way,
    /// so an add made in Apple Music shows.
    func follow(_ track: TrackMetadata?, source: MacUpNext.Source?) async {
        generation += 1
        let current = generation
        guard let track else { return clear() }
        let key = "\(track.id)|\(track.catalogID ?? "")"
        if lookup?.key != key {
            clear()
            trackID = track.id
            lookup = (key, Task { await Self.find(track) })
        }
        guard let task = lookup?.task else { return }
        let found = await task.value
        guard current == generation else { return }
        song = found
        songURL = found?.url
        artistURL = found?.artistURL
        // An add under way, or done, decides this song's state.
        guard adding == .idle else { return }
        let resolved = found?.id.rawValue
        // Off the main thread: the scan reads every song's details.
        let has: Bool? = if let resolved { await Task.detached { Self.phoneLibraryHas(resolved) }.value } else { nil }
        let canAdd = resolved != nil ? await Self.syncLibraryIsOn() : false
        guard current == generation, adding == .idle else { return }
        canAddToLibrary = canAdd
        library = SongLibraryState.assess(macCatalogID: track.catalogID, resolvedCatalogID: resolved, source: source,
                                          phoneLibraryHas: { _ in has })
    }

    /// Adds the song to the Apple Music library. One at a time; a second tap
    /// while adding does nothing.
    func addToLibrary() async {
        guard let song, library == .notInLibrary, canAddToLibrary, adding == .idle else { return }
        adding = .adding
        do {
            try await MusicLibrary.shared.add(song)
            finishAdding(song, added: true)
            confirm("Added to Library")
        } catch MusicLibrary.Error.itemAlreadyAdded {
            // Added elsewhere since the library was checked: it's there, as asked.
            finishAdding(song, added: true)
            confirm("Already in Library")
        } catch {
            finishAdding(song, added: false)
            failure = SystemMusicPhonePlayer.describe(addError: error)
        }
    }

    func dismissFailure() {
        failure = nil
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
        lookup = nil
        song = nil
        songURL = nil
        artistURL = nil
        library = .unknown
        canAddToLibrary = false
        adding = .idle
    }

    // MARK: Apple Music

    /// The catalogue's song: by the Mac's ID, else the artist's own song of
    /// about the same length (`CatalogCandidate.best`, as Continue on iPhone
    /// finds one). Nil without Apple Music access, offline, or for a song
    /// Apple Music doesn't have.
    private static func find(_ track: TrackMetadata) async -> Song? {
        guard MusicAuthorization.currentStatus == .authorized else { return nil }
        var id = track.catalogID
        if id == nil {
            var request = MusicCatalogSearchRequest(term: "\(track.title) \(track.artist)", types: [Song.self])
            request.limit = 15
            let songs = (try? await request.response().songs) ?? []
            let candidates = songs.map { CatalogCandidate(id: $0.id.rawValue, title: $0.title, artist: $0.artistName, duration: $0.duration) }
            id = CatalogCandidate.best(title: track.title, artist: track.artist, duration: track.duration, in: candidates)?.id
        }
        guard let id else { return nil }
        let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
        return try? await request.response().items.first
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
