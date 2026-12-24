import AppIntents
import MusicKit
import StandByKit

/// Add Mac's Song to Library (14 December 2026): Home's + as an action, for
/// "add this song to my library" without opening Second Chair. The same
/// steps as the + (`SongActions`): the Mac's Apple Music ID when it sends
/// one, otherwise one catalogue search by title, artist and length; the
/// phone's library checked first; then MusicKit's add.
///
/// The song is the one the Mac is playing when the action reads it, and only
/// a connected Mac's: with the Mac asleep or away the song "playing now"
/// can't be known, so nothing is added rather than the last-known one. If
/// the Mac moves on while the action runs, it still adds the song it read,
/// and its answer names that song.
///
/// Not yet run on a device: MusicKit's add from the background (Siri, a
/// locked phone) is the open question. It isn't in the ready-made shortcuts
/// until it has been.
struct AddMacSongToLibraryIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Mac’s Song to Library"
    static let description: IntentDescription? = IntentDescription(
        "Adds the song playing on your computer now to your music library, as Second Chair’s + does. Nothing is added when your computer isn’t connected, since the song playing there then can’t be known.",
        resultValueName: "Library Result")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<LibraryResultValue> & ProvidesDialog {
        let state = try await ShortcutRemote.run { try await $0.read() }
        let report = MacNowPlayingReport.from(state)
        guard report.isCurrent else { throw ShortcutError("\(Self.awayReason(report)) Nothing was added.") }
        guard let track = state.playback?.track, report.state == .playing || report.state == .paused, let song = report.songPhrase else {
            throw ShortcutError("Nothing is playing on your Mac, so there’s no song to add.")
        }
        let outcome = try await Self.add(track, named: song)
        shortcutLog.log("Add Mac’s Song to Library: \(outcome.rawValue, privacy: .public)")
        return .result(value: outcome, dialog: IntentDialog(stringLiteral: outcome == .added
            ? "Added \(song) to your library."
            : "\(song) is already in your library."))
    }

    /// The +’s steps for one song, named `song` in what it says.
    @MainActor
    private static func add(_ track: TrackMetadata, named song: String) async throws -> LibraryResultValue {
        guard MusicAuthorization.currentStatus == .authorized else {
            throw ShortcutError("Allow access to Apple Music in Settings to add songs to your library.")
        }
        guard await SongActions.syncLibraryIsOn() else {
            throw ShortcutError("Turn on Sync Library in Settings, under Apps and then Music, to add songs to your library.")
        }
        guard let found = await SongActions.find(track) else {
            throw ShortcutError("Apple Music couldn’t be reached to find \(song). Check this \(ThisDevice.name) is online and try again.")
        }
        let catalogSong: Song
        switch found {
        case .absent:
            throw ShortcutError("\(song) isn’t in Apple Music, so it can’t be added to your library.")
        case .song(let known):
            if SongActions.phoneLibraryHas(known.id.rawValue) == true { return .alreadyInLibrary }
            catalogSong = known
        case .macID(let id):
            if SongActions.phoneLibraryHas(id) == true { return .alreadyInLibrary }
            switch await SongActions.fetch(id) {
            case .song(let fetched)?: catalogSong = fetched
            case .absent?: throw ShortcutError("\(song) isn’t in Apple Music, so it can’t be added to your library.")
            case .macID?, nil: throw ShortcutError("Apple Music couldn’t be reached to add \(song). Check this \(ThisDevice.name) is online and try again.")
            }
        }
        do {
            try await MusicLibrary.shared.add(catalogSong)
            return .added
        } catch MusicLibrary.Error.itemAlreadyAdded {
            return .alreadyInLibrary
        } catch {
            throw ShortcutError("Couldn’t add \(song) to your library. \(SystemMusicPhonePlayer.describe(addError: error))")
        }
    }

    /// Why the song playing now can't be known: the Mac's state, in words.
    private static func awayReason(_ report: MacNowPlayingReport) -> String {
        switch report.macStatus {
        case .asleep: "Your Mac is asleep, so the song playing there can’t be known."
        case .closed: "Second Chair isn’t open on your Mac, so the song playing there can’t be known."
        case .offline: "Your Mac isn’t connected, so the song playing there can’t be known."
        case .connected: "Second Chair couldn’t read Music on your Mac just now."
        }
    }
}
