import AppIntents
import StandByKit
import UIKit
import UniformTypeIdentifiers

// Get Now Playing on Mac (14 December 2026): the one action that asks the
// Mac what it's doing, rather than telling it what to do. It gives back one
// result, Mac Now Playing, whose properties a shortcut can use one by one:
// the song, the state, where it is, Music's volume, a link, the cover, and
// whether the Mac is connected and the information current. It reads the
// relay once and sends nothing to the Mac, so it's safe to run unattended.
//
// It fails only when there's nothing to report: not paired, or the relay
// can't be reached. A Mac that's asleep, closed or offline is a result, with
// the last song it knew marked as not current (`MacNowPlayingReport`), so a
// shortcut can check and carry on.
//
// Descriptions say "computer" for Mac: App Store Connect refuses Apple
// product names in them (ITMS-90626; see MacActions.swift).

/// Mac Now Playing's Playback State. Raw values are a saved-shortcut contract:
/// append only.
enum MacPlaybackStateValue: String, AppEnum {
    case playing = "playing"
    case paused = "paused"
    case stopped = "stopped"
    case musicNotOpen = "musicNotOpen"
    case needsPermission = "needsPermission"
    case unavailable = "unavailable"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playback State"
    static let caseDisplayRepresentations: [MacPlaybackStateValue: DisplayRepresentation] = [
        .playing: "Playing",
        .paused: "Paused",
        .stopped: "Stopped",
        .musicNotOpen: "Music Not Open",
        .needsPermission: "Needs Permission",
        .unavailable: "Unavailable",
    ]

    init(_ state: MacNowPlayingReport.State) {
        self = MacPlaybackStateValue(rawValue: state.rawValue) ?? .unavailable
    }
}

/// Mac Now Playing's Mac Status. Raw values are a saved-shortcut contract.
enum MacStatusValue: String, AppEnum {
    case connected = "connected"
    case asleep = "asleep"
    case closed = "closed"
    case offline = "offline"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mac Status"
    static let caseDisplayRepresentations: [MacStatusValue: DisplayRepresentation] = [
        .connected: "Connected",
        .asleep: "Asleep",
        .closed: "Second Chair Closed",
        .offline: "Offline",
    ]

    init(_ status: MacNowPlayingReport.MacStatus) {
        self = MacStatusValue(rawValue: status.rawValue) ?? .offline
    }
}

/// What the Mac is playing, or last played, as of a known time. Transient:
/// made by the action, never looked up. No identifiers: no Mac name, no
/// session, no relay address.
struct MacNowPlayingEntity: TransientAppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mac Now Playing"

    @Property(title: "Song Title") var title: String?
    @Property(title: "Artist") var artist: String?
    @Property(title: "Album") var album: String?
    @Property(title: "Playback State") var playbackState: MacPlaybackStateValue
    @Property(title: "Playback Position") var position: Measurement<UnitDuration>?
    @Property(title: "Duration") var duration: Measurement<UnitDuration>?
    /// 0 to 100.
    @Property(title: "Playback Progress") var progress: Int?
    /// Music's own volume on the Mac, 0 to 100.
    @Property(title: "Volume") var volume: Int?
    @Property(title: "Apple Music URL") var appleMusicURL: URL?
    @Property(title: "Artwork") var artwork: IntentFile?
    @Property(title: "Mac Status") var macStatus: MacStatusValue
    @Property(title: "Last Updated") var lastUpdated: Date?
    @Property(title: "Is Current") var isCurrent: Bool

    init() {
        playbackState = .unavailable
        macStatus = .offline
        isCurrent = false
    }

    init(_ report: MacNowPlayingReport, artwork: IntentFile?) {
        self.init()
        title = report.title
        artist = report.artist
        album = report.album
        playbackState = MacPlaybackStateValue(report.state)
        position = report.position.map { Measurement(value: $0.rounded(), unit: .seconds) }
        duration = report.duration.map { Measurement(value: $0.rounded(), unit: .seconds) }
        progress = report.progress
        volume = report.volume
        appleMusicURL = report.appleMusicURL
        self.artwork = artwork
        macStatus = MacStatusValue(report.macStatus)
        lastUpdated = report.lastUpdated
        isCurrent = report.isCurrent
    }

    var displayRepresentation: DisplayRepresentation {
        guard let title else { return DisplayRepresentation(title: "Nothing Playing") }
        return DisplayRepresentation(title: "\(title)", subtitle: "\(artist ?? "")")
    }
}

struct GetNowPlayingOnMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Now Playing on Mac"
    static let description: IntentDescription? = IntentDescription(
        "Gives back the song on your computer: its title, artist and album, whether it’s playing, where it is in the song, Music’s volume, a link to the song and its cover. It also says whether your computer is connected. When your computer is asleep or closed, it gives the last song it knew and says that it isn’t current. It never changes what’s playing.",
        // Not "Mac Now Playing": the checker in scripts/archive.sh refuses an
        // Apple product name anywhere in a description, this included.
        resultValueName: "Now Playing")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<MacNowPlayingEntity> & ProvidesDialog {
        let state = try await ShortcutRemote.run { try await $0.read() }
        let report = MacNowPlayingReport.from(state)
        shortcutLog.log("Get Now Playing on Mac: \(report.state.rawValue, privacy: .public), Mac \(report.macStatus.rawValue, privacy: .public), current \(report.isCurrent, privacy: .public)")
        let entity = MacNowPlayingEntity(report, artwork: Self.cachedArtwork(report.artworkID))
        return .result(value: entity, dialog: IntentDialog(stringLiteral: report.summary))
    }

    /// The cover, only from this phone's cache (which the Now Playing
    /// extension fills as the Mac's songs change): no request, so the action
    /// is never slowed by it. Empty when it isn't cached. Made smaller than
    /// the cache's copy, so the result stays light.
    static func cachedArtwork(_ artworkID: String?) -> IntentFile? {
        guard let artworkID,
              let data = ArtworkStore(container: SharedContainer.appGroup()).load(id: artworkID),
              let image = UIImage(data: data)?.preparingThumbnail(of: CGSize(width: 600, height: 600)),
              let jpeg = image.jpegData(compressionQuality: 0.85) else { return nil }
        return IntentFile(data: jpeg, filename: "Artwork.jpg", type: .jpeg)
    }
}
