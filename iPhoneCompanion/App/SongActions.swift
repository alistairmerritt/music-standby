import MediaPlayer
import MusicKit
import Observation
import os
import StandByKit

private let libraryLog = Logger(subsystem: "com.alistairmerritt.MusicStandBy", category: "library")

/// Add to Library for the Mac's song, the + beside it on Home (7 December
/// 2026; until then an item in the song's ••• menu). Since 14 December 2026
/// a second one serves this iPhone's song, in the same player, the same way. All on the phone,
/// through MusicKit: the library is the account's, so the Mac sees an added
/// song once Sync Library brings it there. Nothing is ever removed from the
/// library: a song already in it shows a checkmark that does nothing.
///
/// The + is always on Home, so it asks Apple Music as little as it can:
/// - When the Mac sends the song's Apple Music ID, which it does for library
///   songs and looks up for Apple Music ones, the phone's library is checked
///   with that ID, on the phone, and nothing is requested. The song itself
///   is fetched only when + is tapped.
/// - Without an ID, one catalogue search, by title, artist and length.
/// - Only while the app is open on screen (`HomeView`), once a song has
///   played a moment. Answers are kept in memory for the last 64 songs, so a
///   song played again isn't asked about twice, and a lookup for a song that
///   has since changed is cancelled.
/// Without Apple Music access, nothing is looked up and the + stays dimmed.
@MainActor
@Observable
final class SongActions {
    enum Adding: Equatable {
        case idle, adding, added
    }

    enum Failure: Equatable {
        /// Apple Music no longer has the song, or not in this country.
        case notInAppleMusic
        /// MusicKit's own description of why the add failed.
        case error(String)
    }

    /// The Mac's song this is about (`TrackMetadata.id`).
    private(set) var trackID: String?
    private(set) var library: SongLibraryState = .unknown
    /// Whether this song has been looked up: until then, `.unknown` means
    /// "checking", and after it, "can't be told".
    private(set) var checked = false
    /// Whether this phone can add to the library: Sync Library is on
    /// (`MusicSubscription.hasCloudLibraryEnabled`). Asked again with the
    /// library, so turning it on in Settings shows on coming back.
    private(set) var canAddToLibrary = false
    /// For this song. Once added, it stays In Library for as long as it
    /// plays: the phone's library can take a while to show the add.
    private(set) var adding: Adding = .idle
    /// Why the last Add to Library failed, for the alert. Kept if the song
    /// changes meanwhile, so a failure is never silent.
    private(set) var failure: Failure?
    /// The song an add failed for, when another one plays now.
    private(set) var failedSong: String?
    /// For an Add to Library that finished: shown briefly on Home.
    private(set) var confirmation: String?
    /// The Mac's title for the song: named if the song changes while adding.
    private(set) var trackTitle: String?

    /// What's known of a song in Apple Music.
    enum Found: Sendable {
        /// Fetched, ready to add.
        case song(Song)
        /// The Mac's Apple Music ID, not fetched: enough to check the
        /// library, and fetched only to add.
        case macID(String)
        /// Apple Music has no such song: nothing to add.
        case absent

        var catalogID: String? {
            switch self {
            case .song(let song): song.id.rawValue
            case .macID(let id): id
            case .absent: nil
            }
        }
    }

    @ObservationIgnored private var found: Found?
    /// The lookup for this song and the Mac's catalogue ID, shared by every
    /// follow of it, so an older follow can't leave another song behind. Its
    /// answer is nil when it couldn't be told (no access, offline,
    /// cancelled): asked again.
    @ObservationIgnored private var lookup: (key: String, task: Task<Found?, Never>)?
    /// Answers for recent songs, by `key`: fetched songs and absences only,
    /// since a Mac's ID costs nothing to know again. Memory only.
    @ObservationIgnored private var answers = RecentCache<String, Found>(limit: 64)
    /// Counts follows: only the newest one changes anything.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var confirmationTask: Task<Void, Never>?

    /// Whether what's here is about this song (the one Home shows).
    func isAbout(_ trackID: String?) -> Bool {
        trackID != nil && self.trackID == trackID
    }

    /// The catalogue song found for this song, if it's been fetched or
    /// searched for: `SongLinks` takes a search's answer (18 December 2026),
    /// so a song without a catalogue ID isn't searched for twice.
    func foundSong(for trackID: String?) -> Song? {
        guard isAbout(trackID), case .song(let song)? = found else { return nil }
        return song
    }

    /// The Mac's song changed: the last one's state goes at once, before the
    /// lookup, which waits until the song has played a moment. So the + never
    /// shows a song that has gone as the one playing now.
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
            let known = answers.value(for: key)
            lookup = (key, Task { () -> Found? in
                if let known { return known }
                return await Self.find(track)
            })
        }
        guard let task = lookup?.task else { return }
        let answer = await task.value
        guard current == generation else { return }
        if let answer {
            switch answer {
            case .song, .absent: answers.insert(answer, for: key)
            case .macID: break
            }
        }
        found = answer
        // An add under way, or done, decides this song's state.
        guard adding == .idle else { return }
        let resolved = answer?.catalogID
        // Off the main thread: the scan reads every song's details.
        let has: Bool? = if let resolved { await Task.detached { Self.phoneLibraryHas(resolved) }.value } else { nil }
        let canAdd = resolved != nil ? await Self.syncLibraryIsOn() : false
        guard current == generation, adding == .idle else { return }
        canAddToLibrary = canAdd
        library = SongLibraryState.assess(macCatalogID: track.catalogID, resolvedCatalogID: resolved, source: source,
                                          phoneLibraryHas: { _ in has })
        checked = answer != nil
    }

    /// Adds the song to the Apple Music library: the one Home showed
    /// (`expected`), or nothing if it has changed since. One at a time; a
    /// second tap while adding does nothing. A song known only by the Mac's
    /// ID is fetched first: the one request it needs.
    func addToLibrary(expecting expected: String) async {
        guard trackID == expected, let found, library == .notInLibrary, canAddToLibrary, adding == .idle else { return }
        let title = trackTitle ?? ""
        let key = lookup?.key
        adding = .adding
        let song: Song
        switch found {
        case .song(let known):
            song = known
        case .macID(let id):
            libraryLog.debug("Add to Library: fetching the song from Apple Music to add it")
            switch await Self.fetch(id) {
            case .song(let fetched)?:
                song = fetched
                if let key { answers.insert(.song(fetched), for: key) }
                if trackID == expected { self.found = .song(fetched) }
            case .absent?:
                if let key { answers.insert(.absent, for: key) }
                return failAdding(.notInAppleMusic, expected: expected, title: title, absent: true)
            case .macID?, nil:
                return failAdding(.error("The song couldn’t be fetched."), expected: expected, title: title, absent: false)
            }
        case .absent:
            return failAdding(.notInAppleMusic, expected: expected, title: title, absent: true)
        }
        do {
            try await MusicLibrary.shared.add(song)
            finishAdding(expected, added: true)
            confirm(trackID == expected ? "Added to Library" : "Added \u{201C}\(title)\u{201D} to Library")
        } catch MusicLibrary.Error.itemAlreadyAdded {
            // Added elsewhere since the library was checked: it's there, as asked.
            finishAdding(expected, added: true)
            confirm(trackID == expected ? "Already in Library" : "\u{201C}\(title)\u{201D} Already in Library")
        } catch {
            failAdding(.error(SystemMusicPhonePlayer.describe(addError: error)), expected: expected, title: title, absent: false)
        }
    }

    func dismissFailure() {
        failure = nil
        failedSong = nil
    }

    /// The song may have changed while adding: its state is left alone then.
    private func finishAdding(_ expected: String, added: Bool) {
        guard trackID == expected, adding == .adding else { return }
        adding = added ? .added : .idle
        if added { library = .inLibrary }
    }

    /// The + comes back, or dims for a song Apple Music doesn't have, and the
    /// alert says why: named if another song plays now, so it isn't read as
    /// about that one.
    private func failAdding(_ reason: Failure, expected: String, title: String, absent: Bool) {
        if trackID == expected, adding == .adding {
            adding = .idle
            if absent { library = .unknown }
        }
        failure = reason
        failedSong = trackID == expected ? nil : title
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
        found = nil
        library = .unknown
        checked = false
        canAddToLibrary = false
        adding = .idle
    }

    #if DEBUG
    /// `-screenshotLibrary STATE`: the + as it is for the demo's invented
    /// songs, for screenshots. `available` (the default), `checking`,
    /// `adding`, `added`, `inLibrary`, `unavailable` or `failed`. Tapping
    /// adds nothing: the demo's songs aren't in Apple Music.
    func showDemo(trackID: String, title: String, state: String) {
        clear()
        self.trackID = trackID
        trackTitle = title
        checked = state != "checking"
        switch state {
        case "checking":
            break
        case "adding":
            library = .notInLibrary
            canAddToLibrary = true
            adding = .adding
        case "added":
            library = .inLibrary
            adding = .added
            confirmation = "Added to Library"
        case "inLibrary":
            library = .inLibrary
        case "unavailable":
            library = .notInLibrary
        case "failed":
            library = .notInLibrary
            canAddToLibrary = true
            failure = .error("capabilities")
        default:
            library = .notInLibrary
            canAddToLibrary = true
        }
    }
    #endif

    // MARK: Apple Music

    private static func key(_ track: TrackMetadata) -> String {
        "\(track.id)|\(track.catalogID ?? "")"
    }

    /// What the library check needs. With the Mac's ID, nothing is
    /// requested. Otherwise the artist's own song of about the same length
    /// (`CatalogCandidate.best`, as Continue on iPhone finds one), from one
    /// search. `.absent` for a song Apple Music doesn't have; nil when it
    /// can't be told (no Apple Music access, offline, or cancelled), so it's
    /// asked again rather than remembered.
    static func find(_ track: TrackMetadata) async -> Found? {
        guard MusicAuthorization.currentStatus == .authorized, !Task.isCancelled else { return nil }
        if let id = track.catalogID { return .macID(id) }
        libraryLog.debug("Add to Library: searching Apple Music for the Mac's song, which has no Apple Music ID")
        var request = MusicCatalogSearchRequest(term: "\(track.title) \(track.artist)", types: [Song.self])
        request.limit = 15
        guard let songs = try? await request.response().songs, !Task.isCancelled else { return nil }
        let candidates = songs.map { CatalogCandidate(id: $0.id.rawValue, title: $0.title, artist: $0.artistName, duration: $0.duration) }
        guard let best = CatalogCandidate.best(title: track.title, artist: track.artist, duration: track.duration, in: candidates),
              let song = songs.first(where: { $0.id.rawValue == best.id }) else { return .absent }
        return .song(song)
    }

    /// The song with this Apple Music ID, to add it. `.absent` when Apple
    /// Music has none; nil when it can't be told.
    static func fetch(_ id: String) async -> Found? {
        guard MusicAuthorization.currentStatus == .authorized else { return nil }
        let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
        guard let songs = try? await request.response().items else { return nil }
        return songs.first.map(Found.song) ?? .absent
    }

    /// False when Sync Library is off, or it can't be told: Add to Library
    /// would only fail, so it isn't offered.
    static func syncLibraryIsOn() async -> Bool {
        (try? await MusicSubscription.current)?.hasCloudLibraryEnabled ?? false
    }

    /// Whether this phone's library has a song with this catalogue ID. Nil
    /// when the library can't be read. MediaPlayer can't filter by it, so the
    /// songs are scanned, as `SystemMusicPhonePlayer` does (milliseconds for
    /// thousands of songs).
    nonisolated static func phoneLibraryHas(_ catalogID: String) -> Bool? {
        guard MPMediaLibrary.authorizationStatus() == .authorized else { return nil }
        guard let items = MPMediaQuery.songs().items else { return nil }
        return items.contains { $0.playbackStoreID == catalogID }
    }
}

// MARK: What Home and the Queue show

extension SongActions {
    /// What the + shows for this song: only what can be told for sure. Home
    /// and the Queue's song playing show the same one (8 December 2026).
    func libraryControl(for trackID: String) -> LibraryControlState {
        guard isAbout(trackID) else { return .checking }
        switch (library, adding) {
        case (_, .adding): return .adding
        case (.inLibrary, _): return adding == .added ? .added : .inLibrary
        case (.notInLibrary, _): return canAddToLibrary ? .available : .unavailable
        // Unknown: not looked up yet, or it can't be told (no Apple Music
        // access, a song Apple Music doesn't have, or the Mac's own file).
        case (.unknown, _): return checked ? .unavailable : .checking
        }
    }

    /// Why the last add failed, in a person's words. The usual cause, seen on
    /// 28 November 2026, is Sync Library being off on this iPhone.
    var failureText: String {
        guard let failure else { return "" }
        // Named when another song plays now, so it isn't read as about that one.
        if let failedSong { return "\u{201C}\(failedSong)\u{201D} wasn’t added. " + Self.advice(failure) }
        return Self.advice(failure)
    }

    private static func advice(_ failure: Failure) -> String {
        switch failure {
        case .notInAppleMusic:
            // As Continue on iPhone says it (ContinueListeningArea).
            return "This song couldn’t be found in Apple Music."
        case .error(let reason):
            if reason.localizedCaseInsensitiveContains("capabilit") || reason.localizedCaseInsensitiveContains("not enabled") {
                return "Turn on Sync Library in Settings › Apps › Music, then try again."
            }
            return "Check your connection and try again."
        }
    }
}
