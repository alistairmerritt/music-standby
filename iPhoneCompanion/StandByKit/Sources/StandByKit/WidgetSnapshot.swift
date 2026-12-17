import Foundation
import WidgetKit

/// What the widgets show: the Mac's song as last heard, in the App Group,
/// written by the app, the Now Playing extension and the widgets' own buttons
/// (22 November 2026; 13 December 2026 for the playback widget). A widget
/// isn't live; this is its picture, and `phase(at:)` says how far to trust it.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public var macName: String
    public var title: String?
    public var artist: String?
    public var album: String?
    /// For `ArtworkStore` / `MockArtwork`; nil without artwork.
    public var artworkID: String?
    public var macPlaying: Bool
    /// Continue on iPhone took this song, and the Mac hasn't played since.
    public var onIPhone: Bool
    /// When this was last known to be true.
    public var updatedAt: Date

    // Added 13 December 2026, for the Mac playback widget. All optional, so a
    // snapshot written by an earlier build still reads.

    /// The Mac's revision for this state, so an older write can't replace a newer one.
    public var revision: UInt64?
    /// Seconds into the song at `capturedAt`, and the song's length: when a
    /// playing song should end, after which the picture is out of date.
    public var elapsed: TimeInterval?
    public var capturedAt: Date?
    public var duration: TimeInterval?
    public var canGoNext: Bool?
    public var canGoPrevious: Bool?
    /// Whether the Mac is connected, when something that knows has said:
    /// the app, or a widget button that has just asked the relay. Nil when
    /// unknown, as after a push, which the relay can send for a Mac that
    /// has just gone away.
    public var macConnected: Bool?
    public var macAway: MacAway?
    /// A word from a widget button, shown for a moment: a command that
    /// didn't go through, or one the Mac took but hasn't reported back on.
    public var note: WidgetNote?
    /// The first songs of the Mac's Up Next, with the song they follow
    /// (14 December 2026, for the large size). See `WidgetUpNext`.
    public var upNext: WidgetUpNext?
    /// When the Mac's music last moved (14 December 2026, adaptive
    /// listening): for which session leads, the Mac's or this iPhone's.
    public var activity: DeviceActivity?

    public init(macName: String, title: String? = nil, artist: String? = nil, album: String? = nil, artworkID: String? = nil,
                macPlaying: Bool = false, onIPhone: Bool = false, updatedAt: Date = Date(), revision: UInt64? = nil,
                elapsed: TimeInterval? = nil, capturedAt: Date? = nil, duration: TimeInterval? = nil,
                canGoNext: Bool? = nil, canGoPrevious: Bool? = nil, macConnected: Bool? = nil, macAway: MacAway? = nil,
                note: WidgetNote? = nil, upNext: WidgetUpNext? = nil, activity: DeviceActivity? = nil) {
        self.macName = macName
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkID = artworkID
        self.macPlaying = macPlaying
        self.onIPhone = onIPhone
        self.updatedAt = updatedAt
        self.revision = revision
        self.elapsed = elapsed
        self.capturedAt = capturedAt
        self.duration = duration
        self.canGoNext = canGoNext
        self.canGoPrevious = canGoPrevious
        self.macConnected = macConnected
        self.macAway = macAway
        self.note = note
        self.upNext = upNext
        self.activity = activity
    }

    /// The Mac's song, as `DeviceActivity` tells songs apart.
    public static func activityKey(title: String?, artist: String?) -> String? {
        title.map { "\($0)\u{1F}\(artist ?? "")" }
    }

    /// The Mac's activity after a state read at `capturedAt`.
    static func macActivity(after previous: WidgetSnapshot?, playing: Bool, title: String?, artist: String?,
                            elapsed: TimeInterval, capturedAt: Date) -> DeviceActivity {
        DeviceActivity.mac(after: previous?.activity, playing: playing, trackKey: activityKey(title: title, artist: artist),
                           position: elapsed, capturedAt: capturedAt)
    }

    /// The Continue Listening widget's kind, for reloads. Unchanged since 22
    /// November: renaming it would remove the widget from Home Screens.
    public static let kind = "ContinueListening"
    /// The Mac playback widget's kind (13 December 2026).
    public static let playbackKind = "MacPlayback"
    public static let kinds = [kind, playbackKind]
    static let key = "widget.snapshot"

    public static var defaults: UserDefaults { UserDefaults(suiteName: AppGroup.identifier) ?? .standard }

    public static func load(from defaults: UserDefaults = WidgetSnapshot.defaults) -> WidgetSnapshot? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(WidgetSnapshot.self, from: $0) }
    }

    /// The Mac's state as a snapshot. "On iPhone" carries over from `previous`
    /// while the Mac stays paused on the same song. The connection isn't in
    /// the attributes, so it's unknown.
    public static func from(_ attributes: MacPlaybackAttributes, previous: WidgetSnapshot?, now: Date = Date()) -> WidgetSnapshot {
        let track = attributes.track
        let sameSong = previous?.title == track?.title && previous?.artist == track?.artist
        return WidgetSnapshot(macName: attributes.macName, title: track?.title, artist: track?.artist, album: track?.album,
                              artworkID: track?.artworkReference, macPlaying: attributes.isPlaying,
                              onIPhone: !attributes.isPlaying && sameSong && (previous?.onIPhone ?? false), updatedAt: now,
                              revision: attributes.revision, elapsed: attributes.elapsedTime, capturedAt: attributes.timestamp,
                              duration: track.map(\.duration), canGoNext: attributes.canGoNext, canGoPrevious: attributes.canGoPrevious,
                              activity: macActivity(after: previous, playing: attributes.isPlaying, title: track?.title, artist: track?.artist,
                                                    elapsed: attributes.elapsedTime, capturedAt: attributes.timestamp))
            .carryingUpNext(from: previous)
    }

    /// The relay's state as a widget button read it, with the connection.
    public static func from(_ state: SessionState, previous: WidgetSnapshot?, now: Date = Date()) -> WidgetSnapshot {
        var snapshot: WidgetSnapshot
        if let attributes = state.attributes {
            snapshot = from(MacPlaybackAttributes(attributes), previous: previous, now: now)
        } else if let playback = state.playback, let track = playback.track {
            let sameSong = previous?.title == track.title && previous?.artist == track.artist
            snapshot = WidgetSnapshot(macName: state.mac.name, title: track.title, artist: track.artist, album: track.album,
                                      artworkID: track.artworkID.flatMap { $0.isEmpty ? nil : $0 },
                                      macPlaying: playback.state == .playing,
                                      onIPhone: playback.state != .playing && sameSong && (previous?.onIPhone ?? false),
                                      updatedAt: now, revision: playback.revision, elapsed: playback.elapsedTime,
                                      capturedAt: playback.capturedAt, duration: track.duration,
                                      canGoNext: playback.canGoNext, canGoPrevious: playback.canGoPrevious,
                                      activity: macActivity(after: previous, playing: playback.state == .playing, title: track.title,
                                                            artist: track.artist, elapsed: playback.elapsedTime, capturedAt: playback.capturedAt))
        } else {
            snapshot = WidgetSnapshot(macName: state.mac.name, updatedAt: now, activity: previous?.activity)
        }
        if let playback = state.playback, let queue = WidgetUpNext(playback), queue.follows(title: snapshot.title, artist: snapshot.artist) {
            snapshot.upNext = queue
        }
        snapshot = snapshot.carryingUpNext(from: previous)
        snapshot.macConnected = state.macConnected
        snapshot.macAway = state.macConnected ? nil : (state.macAway ?? .lost)
        if !state.macConnected { snapshot.macPlaying = false }
        return snapshot
    }

    /// Whether a widget would draw anything different: the clock alone isn't
    /// worth one of iOS's rationed reloads, and nor is the position, unless
    /// it moves when the song should end by more than half a minute (a seek).
    func looksDifferent(from other: WidgetSnapshot?) -> Bool {
        guard let other else { return true }
        var a = self, b = other
        a.updatedAt = .distantPast; b.updatedAt = .distantPast
        a.elapsed = nil; b.elapsed = nil
        a.capturedAt = nil; b.capturedAt = nil
        a.revision = nil; b.revision = nil
        a.activity = activity?.settled(); b.activity = other.activity?.settled()
        if a != b { return true }
        guard macPlaying, let mine = expectedEnd, let theirs = other.expectedEnd else { return false }
        return abs(mine.timeIntervalSince(theirs)) > 30
    }

    /// Whether `incoming` should replace this one: a lower revision is an
    /// older state arriving late, unless it's clearly newer in time (a
    /// restarted Mac counts again from the start).
    func isSuperseded(by incoming: WidgetSnapshot) -> Bool {
        guard let mine = revision, let theirs = incoming.revision, theirs < mine else { return true }
        guard let myTime = capturedAt, let theirTime = incoming.capturedAt else { return false }
        return theirTime > myTime.addingTimeInterval(5)
    }

    /// Saves, and reloads the widgets only if they'd look different. An older
    /// state arriving late is dropped. Returns whether anything was saved.
    /// `confirmed` for a state just read from the relay: saved even when it
    /// looks the same, because it's now known to be current.
    @discardableResult
    public static func publish(_ snapshot: WidgetSnapshot, to defaults: UserDefaults = WidgetSnapshot.defaults, reload: Bool = true,
                               confirmed: Bool = false) -> Bool {
        let previous = load(from: defaults)
        if let previous, !previous.isSuperseded(by: snapshot) { return false }
        guard confirmed || snapshot.looksDifferent(from: previous), let data = try? JSONEncoder().encode(snapshot) else { return false }
        defaults.set(data, forKey: key)
        if reload { reloadWidgets() }
        return true
    }

    public static func reloadWidgets() {
        for kind in kinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
    }

    /// From the Mac's latest attributes. `connected` when the caller knows
    /// (the app does). Otherwise what was known stays while the song and
    /// its playing or paused do; a change unknown before stays unknown.
    /// `message`, when the caller has the Mac's state, brings its Up Next.
    public static func publish(_ attributes: MacPlaybackAttributes, connected: Bool? = nil, message: PlaybackMessage? = nil,
                               to defaults: UserDefaults = WidgetSnapshot.defaults) {
        let previous = load(from: defaults)
        var snapshot = from(attributes, previous: previous)
        if let message, let queue = WidgetUpNext(message), queue.follows(title: snapshot.title, artist: snapshot.artist) {
            snapshot.upNext = queue
        }
        if let connected {
            snapshot.macConnected = connected
        } else if let previous, previous.title == snapshot.title, previous.artist == snapshot.artist,
                  previous.macPlaying == snapshot.macPlaying {
            snapshot.macConnected = previous.macConnected
            snapshot.macAway = previous.macAway
        }
        if snapshot.macConnected == true { snapshot.macAway = nil }
        // A note stays for its moment, unless the music has moved on.
        if let note = previous?.note, previous?.title == snapshot.title { snapshot.note = note }
        publish(snapshot, to: defaults)
    }

    /// A fresher Up Next for the same song, as the app reads it: the Mac sends
    /// an edited queue at the same revision, without a push. Saved, and the
    /// playback widget reloaded, only when its rows would change.
    public static func publishUpNext(from message: PlaybackMessage, to defaults: UserDefaults = WidgetSnapshot.defaults, reload: Bool = true) {
        guard var snapshot = load(from: defaults), let queue = WidgetUpNext(message),
              queue.follows(title: snapshot.title, artist: snapshot.artist), queue != snapshot.upNext else { return }
        snapshot.upNext = queue
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: key)
        if reload { WidgetCenter.shared.reloadTimelines(ofKind: playbackKind) }
    }

    /// After a hand-over: the iPhone has the music (true) or the Mac has it back (false).
    public static func markOnIPhone(_ onIPhone: Bool, in defaults: UserDefaults = WidgetSnapshot.defaults) {
        guard var snapshot = load(from: defaults) else { return }
        snapshot.onIPhone = onIPhone
        let now = Date()
        if onIPhone {
            snapshot.macPlaying = false
            // The Mac paused for the hand-over, now.
            if var activity = snapshot.activity, activity.wasPlaying {
                activity.wasPlaying = false
                activity.startedAt = nil
                activity.lastActiveAt = now
                snapshot.activity = activity
            }
        }
        snapshot.updatedAt = now
        publish(snapshot, to: defaults)
    }

    /// The app's connection to the Mac, as it changes. "Connecting" and
    /// "reconnecting" say nothing about the Mac, so they change nothing.
    public static func markConnection(_ connection: ConnectionState, in defaults: UserDefaults = WidgetSnapshot.defaults) {
        guard let previous = load(from: defaults) else { return }
        var snapshot = previous
        switch connection {
        case .connected:
            snapshot.macConnected = true
            snapshot.macAway = nil
        case .macOffline(_, let away):
            snapshot.macConnected = false
            snapshot.macAway = away ?? .lost
            snapshot.macPlaying = false
        default:
            return
        }
        guard snapshot.looksDifferent(from: previous) else { return }
        snapshot.updatedAt = Date()
        publish(snapshot, to: defaults)
    }

    /// Records a note from a widget button, for the widget to show a moment.
    public static func markNote(_ message: String, isError: Bool = true, at date: Date = Date(),
                                in defaults: UserDefaults = WidgetSnapshot.defaults, reload: Bool = true) {
        var snapshot = load(from: defaults) ?? WidgetSnapshot(macName: "Mac")
        snapshot.note = WidgetNote(message: message, isError: isError, at: date)
        // Not through `publish`: a note is news even at the same revision.
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: key)
        if reload { reloadWidgets() }
    }
}

/// A word from a widget button (13 December 2026): its command didn't go
/// through (an error), or the Mac took it and hasn't said what it did yet.
public struct WidgetNote: Codable, Equatable, Sendable {
    public var message: String
    public var isError: Bool
    public var at: Date

    public init(message: String, isError: Bool = true, at: Date = Date()) {
        self.message = message
        self.isError = isError
        self.at = at
    }

    /// How long a widget shows it before going back to the song.
    public static let shownFor: TimeInterval = 30
}
