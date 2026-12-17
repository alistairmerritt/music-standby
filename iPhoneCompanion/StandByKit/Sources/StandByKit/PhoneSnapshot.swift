import Foundation
import WidgetKit

/// Apple Music on this iPhone, as Second Chair last saw it (14 December
/// 2026), in the App Group for the widgets. Only the app can read Apple
/// Music here: a widget can't, and nothing wakes Second Chair when Apple
/// Music starts by itself. So this is written whenever the app sees it (on
/// screen, after a hand-over, or running a widget's or Shortcut's action),
/// and a widget trusts it only as long as `phase(at:)` says.
public struct PhoneSnapshot: Codable, Equatable, Sendable {
    public var track: ListeningTrack
    public var playback: DevicePlayback
    /// Seconds into the song at `seenAt`.
    public var position: TimeInterval
    public var seenAt: Date
    public var activity: DeviceActivity?
    /// The cover in the shared container (`PhoneSnapshot.artworkFile`), when saved.
    public var artworkID: String?

    public init(track: ListeningTrack, playback: DevicePlayback, position: TimeInterval, seenAt: Date,
                activity: DeviceActivity? = nil, artworkID: String? = nil) {
        self.track = track
        self.playback = playback
        self.position = position
        self.seenAt = seenAt
        self.activity = activity
        self.artworkID = artworkID
    }

    static let key = "phone.snapshot"

    public static func load(from defaults: UserDefaults = WidgetSnapshot.defaults) -> PhoneSnapshot? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PhoneSnapshot.self, from: $0) }
    }

    /// Nothing playing here any more, or Apple Music not readable.
    public static func clear(in defaults: UserDefaults = WidgetSnapshot.defaults, reload: Bool = true) {
        guard defaults.data(forKey: key) != nil else { return }
        defaults.removeObject(forKey: key)
        if reload { WidgetSnapshot.reloadWidgets() }
    }

    /// Saves, and reloads the widgets only when one would look different:
    /// another song, playing or not, or a change in which session leads.
    /// - Returns: whether a widget was asked to reload.
    @discardableResult
    public static func publish(_ snapshot: PhoneSnapshot, to defaults: UserDefaults = WidgetSnapshot.defaults, reload: Bool = true) -> Bool {
        let previous = load(from: defaults)
        guard let data = try? JSONEncoder().encode(snapshot) else { return false }
        defaults.set(data, forKey: key)
        guard reload, snapshot.looksDifferent(from: previous) else { return false }
        WidgetSnapshot.reloadWidgets()
        return true
    }

    /// The clock and the position alone aren't worth one of iOS's rationed
    /// reloads, unless the song now ends somewhere else (a seek).
    func looksDifferent(from other: PhoneSnapshot?) -> Bool {
        guard let other else { return true }
        if track != other.track || playback != other.playback || artworkID != other.artworkID { return true }
        if activity?.settled() != other.activity?.settled() { return true }
        // Seen again much later (Second Chair open a while): the widget's
        // "Last played" would otherwise come at the old time.
        if let mine = trustedUntil, let theirs = other.trustedUntil, mine.timeIntervalSince(theirs) > Self.revouchedAfter { return true }
        guard playback == .playing, let mine = expectedEnd, let theirs = other.expectedEnd else { return false }
        return abs(mine.timeIntervalSince(theirs)) > 30
    }

    /// A look this much later than the last one is worth a reload.
    static let revouchedAfter: TimeInterval = 5 * 60

    // MARK: What a widget can say

    /// When the playing song should end, from the position last seen.
    public var expectedEnd: Date? {
        guard let duration = track.duration, duration > 0 else { return nil }
        return seenAt.addingTimeInterval(max(duration - position, 0))
    }

    /// How long the iPhone's state is vouched for without Second Chair
    /// seeing it again. Unlike the Mac's, nothing tells Second Chair when
    /// it changes, so it's held to a short window (14 December 2026,
    /// review §10): a playing song until it should have ended and a
    /// little after, a paused one for 20 minutes, and never more than
    /// `trustedFor` either way. After that it's "Last played on iPhone".
    public var trustedUntil: Date? {
        let most = seenAt.addingTimeInterval(Self.trustedFor)
        switch playback {
        case .stopped: return seenAt
        case .paused: return min(most, seenAt.addingTimeInterval(WidgetSnapshot.pausedTrustedFor))
        case .playing:
            if let end = expectedEnd { return min(most, end.addingTimeInterval(WidgetSnapshot.songEndGrace)) }
            return min(most, seenAt.addingTimeInterval(WidgetSnapshot.playingTrustedFor))
        }
    }

    /// The most an iPhone snapshot is trusted, whatever the song.
    public static let trustedFor: TimeInterval = 10 * 60
    /// "Playing on iPhone" or "Paused on iPhone" only this soon after it
    /// was seen; then "On iPhone" while it's trusted, as the Mac's state is
    /// "On Mac" while unconfirmed (direction R).
    public static let confirmedFor: TimeInterval = 2 * 60

    /// The session as a widget can show it at `date`: seen just now, seen a
    /// while ago and probably still so, or the last that was seen.
    public func session(at date: Date) -> DeviceSession {
        let freshness: DeviceFreshness
        if playback == .stopped || trustedUntil.map({ date >= $0 }) ?? true {
            freshness = .stale
        } else if date < seenAt.addingTimeInterval(Self.confirmedFor) {
            freshness = .live
        } else {
            freshness = .unconfirmed
        }
        return DeviceSession(device: .iPhone, track: track, playback: playback, freshness: freshness, activity: activity)
    }

    /// When a widget showing this should look different with nothing new written.
    public func changeDates(after date: Date) -> [Date] {
        guard let trustedUntil, trustedUntil > date else { return [] }
        let confirmedUntil = seenAt.addingTimeInterval(Self.confirmedFor)
        return ([confirmedUntil, trustedUntil].filter { $0 > date && $0 <= trustedUntil }).sorted()
    }

    // MARK: The cover

    /// The cover's file in the shared container. One at a time: a new song's
    /// replaces the last.
    public static func artworkFile(in container: SharedContainer) -> URL { container.file("phone-art") }
}

extension WidgetSnapshot {
    /// The Mac's session as a widget can show it at `date`; nil without a song.
    public func macSession(at date: Date) -> DeviceSession? {
        guard let title else { return nil }
        let track = ListeningTrack(title: title, artist: artist ?? "", album: album ?? "", duration: duration)
        let freshness: DeviceFreshness = switch phase(at: date) {
        case .macAway(let away): .unavailable(away)
        case .lastKnown: .stale
        default: .live
        }
        return DeviceSession(device: .mac, track: track, playback: macPlaying ? .playing : .paused,
                             freshness: freshness, activity: activity)
    }
}

/// Which session leads, as the app last worked it out: the widgets keep to
/// it when their own times can't decide (`ListeningState.resolve`).
public enum ListeningPrimary {
    static let key = "listening.primary"

    public static func load(from defaults: UserDefaults = WidgetSnapshot.defaults) -> ListeningDevice? {
        defaults.string(forKey: key).flatMap(ListeningDevice.init(rawValue:))
    }

    public static func save(_ device: ListeningDevice?, to defaults: UserDefaults = WidgetSnapshot.defaults) {
        guard load(from: defaults) != device else { return }
        if let device { defaults.set(device.rawValue, forKey: key) } else { defaults.removeObject(forKey: key) }
    }

    /// The state the widgets show at `date`, from what's saved.
    public static func widgetState(mac: WidgetSnapshot?, phone: PhoneSnapshot?, at date: Date,
                                   previous: ListeningDevice?) -> ListeningState {
        ListeningState.resolve(mac: mac?.macSession(at: date), iPhone: phone?.session(at: date), previous: previous)
    }
}
