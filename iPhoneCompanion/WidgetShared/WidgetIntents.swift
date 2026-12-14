import AppIntents
import Foundation
import StandByKit

// The actions behind the widget and the controls (22 November 2026). This
// folder is compiled into the app and the widget extension. The two that
// play music are `AudioPlaybackIntent`s, so iOS runs them in the app's own
// process, where the work is done; the app fills in `WidgetActions` at
// launch. The extension only needs the types, to put them on buttons.

/// What the actions do, set by the app. Empty in the widget extension, which
/// never runs them.
@MainActor
final class WidgetActions {
    static let shared = WidgetActions()
    /// With the song the widget showed, when it showed one (14 December
    /// 2026): that song moves, or nothing does. The control has none.
    var continueOnIPhone: ((ListeningTrack?) async throws -> Void)?
    var continueOnMac: ((ListeningTrack?) async throws -> Void)?
    var showOnLockScreen: (() async -> Void)?
    /// Reads Apple Music here and the Mac again, for the widgets.
    var refreshListening: (() async -> Void)?
    /// Home, asking before a hand-over to `destination` replaces a
    /// different song playing there (14 December 2026).
    var reviewHandover: ((ListeningDevice, ListeningTrack?) async -> Void)?
    /// The Live Activity card's buttons (experiment, 23 November 2026).
    var playOrPauseOnMac: (() async throws -> Void)?
    var nextOnMac: (() async throws -> Void)?
}

/// Where a widget tap takes Second Chair (14 December 2026): the session the
/// widget shows. Delivered to the app itself (`widgetURL`), never to another.
enum SessionLink {
    static let mac = URL(string: "secondchair://session/mac")!
    static let iPhone = URL(string: "secondchair://session/iphone")!

    static func device(for url: URL) -> ListeningDevice? {
        guard url.scheme == "secondchair", url.host() == "session" else { return nil }
        return switch url.lastPathComponent {
        case "mac": .mac
        case "iphone": .iPhone
        default: nil
        }
    }
}

/// The song a widget showed, as an intent carries it (14 December 2026):
/// everything that tells it apart, so the check before acting uses the
/// strongest identity there is (`ListeningTrack.isSameSong`).
struct ExpectedSong {
    static func track(title: String?, artist: String?, album: String?, catalogID: String?, duration: Double?) -> ListeningTrack? {
        title.map { ListeningTrack(title: $0, artist: artist ?? "", album: album ?? "", catalogID: catalogID,
                                   duration: duration.flatMap { $0 > 0 ? $0 : nil }) }
    }
}

/// A message for Shortcuts, Siri or the system to show when an action fails.
struct WidgetActionError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
    static let notReady = WidgetActionError(message: "Open Second Chair once, then try again.")
}

/// Continue on iPhone from the widget or a control: in the background, without
/// opening Music.
///
/// The widget passes the song it shows (14 December 2026): if the Mac has
/// moved on to another, nothing moves and the widget catches up, so the
/// song that moves is always the song that was shown. The control shows no
/// song, and continues whatever the Mac has.
struct WidgetContinueOnIPhoneIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Continue on iPhone"
    static let description: IntentDescription? = IntentDescription("Plays the song from your computer on this phone, from the same point, and pauses your computer.")
    static let isDiscoverable = false

    @Parameter(title: "Song") var expectedTitle: String?
    @Parameter(title: "Artist") var expectedArtist: String?
    @Parameter(title: "Album") var expectedAlbum: String?
    @Parameter(title: "Catalogue ID") var expectedCatalogID: String?
    @Parameter(title: "Length") var expectedDuration: Double?

    init() {}

    init(expecting track: ListeningTrack?) {
        expectedTitle = track?.title
        expectedArtist = track?.artist
        expectedAlbum = track?.album
        expectedCatalogID = track?.catalogID
        expectedDuration = track?.duration
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let action = WidgetActions.shared.continueOnIPhone else { throw WidgetActionError.notReady }
        try await action(ExpectedSong.track(title: expectedTitle, artist: expectedArtist, album: expectedAlbum,
                                            catalogID: expectedCatalogID, duration: expectedDuration))
        return .result()
    }
}

/// Continue on Mac from the widget: this iPhone's song, as the widget shows
/// it, checked against Apple Music here before anything moves.
struct WidgetContinueOnMacIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Continue on Mac"
    static let description: IntentDescription? = IntentDescription("Plays the song from this phone on your computer from the same point, then pauses it here.")
    static let isDiscoverable = false

    @Parameter(title: "Song") var expectedTitle: String?
    @Parameter(title: "Artist") var expectedArtist: String?
    @Parameter(title: "Album") var expectedAlbum: String?
    @Parameter(title: "Catalogue ID") var expectedCatalogID: String?
    @Parameter(title: "Length") var expectedDuration: Double?

    init() {}

    init(expecting track: ListeningTrack?) {
        expectedTitle = track?.title
        expectedArtist = track?.artist
        expectedAlbum = track?.album
        expectedCatalogID = track?.catalogID
        expectedDuration = track?.duration
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let action = WidgetActions.shared.continueOnMac else { throw WidgetActionError.notReady }
        try await action(ExpectedSong.track(title: expectedTitle, artist: expectedArtist, album: expectedAlbum,
                                            catalogID: expectedCatalogID, duration: expectedDuration))
        return .result()
    }
}

/// Opens Second Chair from a widget (14 December 2026, review §10): where
/// no song can be named, or the Mac is known to be away, instead of a
/// Continue that can't work. Opening it reads Apple Music here and the Mac
/// again, and the widgets catch up. It moves nothing.
struct WidgetOpenAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Second Chair"
    static let description: IntentDescription? = IntentDescription("Opens Second Chair to check what’s playing on your computer and this phone.")
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult {
        await WidgetActions.shared.refreshListening?()
        return .result()
    }
}

/// A widget's Continue toward a device playing a different song (14
/// December 2026): it opens Home, which asks before replacing that song,
/// as it does for its own Continue. A widget can't ask, and never
/// replaces unasked. It moves nothing by itself.
struct WidgetReviewContinueIntent: AppIntent {
    static let title: LocalizedStringResource = "Review Continue"
    static let description: IntentDescription? = IntentDescription("Opens Second Chair to confirm replacing what’s playing on your computer or this phone.")
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .foreground(.immediate)

    /// "mac" or "iphone": where the music would go.
    @Parameter(title: "Destination") var destination: String
    @Parameter(title: "Song") var expectedTitle: String?
    @Parameter(title: "Artist") var expectedArtist: String?
    @Parameter(title: "Album") var expectedAlbum: String?
    @Parameter(title: "Catalogue ID") var expectedCatalogID: String?
    @Parameter(title: "Length") var expectedDuration: Double?

    init() {}

    init(to device: ListeningDevice, expecting track: ListeningTrack?) {
        destination = device == .mac ? "mac" : "iphone"
        expectedTitle = track?.title
        expectedArtist = track?.artist
        expectedAlbum = track?.album
        expectedCatalogID = track?.catalogID
        expectedDuration = track?.duration
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        await WidgetActions.shared.reviewHandover?(destination == "mac" ? .mac : .iPhone,
                                                   ExpectedSong.track(title: expectedTitle, artist: expectedArtist, album: expectedAlbum,
                                                                      catalogID: expectedCatalogID, duration: expectedDuration))
        return .result()
    }
}

/// Show on Lock Screen from a control. It opens the app, because iOS gives
/// the Lock Screen player only to an app on screen (seen on 21 November
/// 2026: from the background it's refused every time).
struct WidgetShowOnLockScreenIntent: AppIntent {
    static let title: LocalizedStringResource = "Show on Lock Screen"
    static let description: IntentDescription? = IntentDescription("Opens Second Chair to put your computer’s music back on the Lock Screen and in StandBy.")
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .foreground(.immediate)

    @MainActor
    func perform() async throws -> some IntentResult {
        await WidgetActions.shared.showOnLockScreen?()
        return .result()
    }
}
