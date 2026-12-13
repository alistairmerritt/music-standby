import AppIntents
import Foundation
import StandByKit

// The Mac Playback widget's buttons (13 December 2026).
//
// Unlike Continue Listening's, which play music on this iPhone and so run in
// the app as `AudioPlaybackIntent`s, these only send a word to the Mac. So
// they're plain App Intents pinned to the widget extension: it reads the
// pairing from the Keychain group it shares with the app, talks to the relay
// itself and writes what the Mac reports back. Nothing needs the app, which
// can be suspended or closed. Each tap is one read, one command and up to
// three short reads for the result, under two seconds; then WidgetKit redraws
// the widget, a reload that isn't counted against its budget.

/// Play or pause on the Mac, as the relay says it is when tapped.
struct MacPlayPauseIntent: AppIntent {
    static let title: LocalizedStringResource = "Play or Pause on Mac"
    static let description: IntentDescription? = IntentDescription("Pauses Music on your computer if it’s playing, and plays it if it isn’t.")
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .widgetKitExtension

    func perform() async throws -> some IntentResult {
        await MacWidgetCommand.run(.playPause)
        return .result()
    }
}

struct MacNextTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Song on Mac"
    static let description: IntentDescription? = IntentDescription("Skips to the next song in Music on your computer.")
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .widgetKitExtension

    func perform() async throws -> some IntentResult {
        await MacWidgetCommand.run(.next)
        return .result()
    }
}

struct MacPreviousTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Previous Song on Mac"
    static let description: IntentDescription? = IntentDescription("Goes back in Music on your computer: to the start of the song, or the one before.")
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .widgetKitExtension

    func perform() async throws -> some IntentResult {
        await MacWidgetCommand.run(.previous)
        return .result()
    }
}

/// Reads the relay again, for a Mac that was asleep or away.
struct MacCheckAgainIntent: AppIntent {
    static let title: LocalizedStringResource = "Check Mac Again"
    static let description: IntentDescription? = IntentDescription("Asks whether your computer is back, and what it’s playing.")
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .widgetKitExtension

    func perform() async throws -> some IntentResult {
        await MacWidgetCommand.run(.refresh)
        return .result()
    }
}

/// A row of the large size's Up Next (14 December 2026): plays that song on
/// the Mac. It carries the song as the widget showed it, so the Mac plays
/// that song or says it's gone, never another (`WidgetMacControl.playFromUpNext`).
struct MacPlayUpNextSongIntent: AppIntent {
    static let title: LocalizedStringResource = "Play from Up Next on Mac"
    static let description: IntentDescription? = IntentDescription("Plays a song from Up Next in Music on your computer.")
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background
    static let allowedExecutionTargets: IntentExecutionTargets = .widgetKitExtension

    @Parameter(title: "Place") var position: Int
    @Parameter(title: "Song") var songTitle: String
    @Parameter(title: "Artist") var artist: String
    @Parameter(title: "Catalogue ID") var catalogID: String?

    init() {}

    init(song: WidgetUpNext.Song) {
        position = song.position
        songTitle = song.title
        artist = song.artist
        catalogID = song.catalogID
    }

    func perform() async throws -> some IntentResult {
        let song = WidgetUpNext.Song(position: position, title: songTitle, artist: artist, catalogID: catalogID)
        await MacWidgetCommand.run { try await $0.playFromUpNext(song) }
        return .result()
    }
}

/// What every button does. Errors are recorded for the widget to show, not
/// thrown: a widget has nowhere to show a thrown error, and the reload that
/// follows draws the note.
enum MacWidgetCommand {
    static func run(_ command: WidgetMacControl.Command) async {
        await run { try await $0.perform(command) }
    }

    static func run(_ action: @Sendable (WidgetMacControl) async throws -> WidgetMacControl.Outcome) async {
        let defaults = WidgetSnapshot.defaults
        do {
            let control = try WidgetMacControl.paired(credentials: KeychainCredentialStore())
            let outcome = try await action(control)
            await control.cacheArtwork(for: outcome.state, in: .appGroup())
            var snapshot = WidgetSnapshot.from(outcome.state, previous: WidgetSnapshot.load(from: defaults))
            // The Mac took it but hasn't said what it did: the widget shows
            // the state it read, with a word, rather than a guess.
            if !outcome.confirmed { snapshot.note = WidgetNote(message: "Waiting for Mac", isError: false) }
            WidgetSnapshot.publish(snapshot, to: defaults, confirmed: true)
        } catch let away as WidgetMacControl.MacAway {
            // Nothing was sent. The relay's state says where the Mac is, and
            // the widget shows that (Mac asleep, Try Again), not a note over
            // the song it last had.
            WidgetSnapshot.publish(WidgetSnapshot.from(away.state, previous: WidgetSnapshot.load(from: defaults)), to: defaults, confirmed: true)
        } catch {
            WidgetSnapshot.markNote(WidgetMacControl.message(for: error), in: defaults)
        }
    }
}
