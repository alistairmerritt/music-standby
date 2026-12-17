import StandByKit
import WidgetKit

/// The timeline both widgets draw from (13 December 2026). The app, the Now
/// Playing extension and the widget buttons reload it when the Mac's state
/// changes; between those, it carries an entry for each moment the picture
/// ages (a playing song that should have ended, a pause gone on a while, a
/// button's note clearing), so the widget never says "Playing" from
/// information that may be out of date. No schedule of its own.
///
/// When asked for a timeline while its picture is out of date, it reads
/// the relay once, at most every ten minutes, so a widget added or shown
/// after a quiet spell starts from the truth. Never more than that.
///
/// The large Mac Playback widget also needs the Mac's Up Next, which a push
/// doesn't carry (14 December 2026). So when its song is current and its
/// queue isn't known (the song has just changed), it reads the relay once
/// for that song, at most once a minute if the read fails, and fetches the
/// covers of the songs queued. That's one read per song change, and only
/// while a large one is on the Home Screen: no schedule of its own either.
struct MusicWidgetProvider: TimelineProvider {
    let kind: String

    static let relayReadInterval: TimeInterval = 600
    static let upNextRetryInterval: TimeInterval = 60
    /// A Mac connected to Music sends a song's state before a slow queue
    /// read; the queue follows at the same revision.
    static let upNextLateWait: TimeInterval = 1.5
    private static let lastReadKey = "widget.lastRelayRead"
    private static let upNextReadKey = "widget.upNextRead"

    func placeholder(in context: Context) -> MusicWidgetEntry { .placeholder }

    /// Continue Listening follows either session (14 December 2026); Mac
    /// Playback is always the Mac's.
    private var includesPhone: Bool { kind == WidgetSnapshot.kind }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (MusicWidgetEntry) -> Void) {
        let snapshot = WidgetSnapshot.load()
        let upNext = kind == WidgetSnapshot.playbackKind && context.family == .systemLarge
        let entry = MusicWidgetEntry(date: Date(), snapshot: snapshot, upNext: upNext, includesPhone: includesPhone)
        completion(context.isPreview && !entry.hasSong ? .placeholder : entry)
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<MusicWidgetEntry>) -> Void) {
        let kind = kind
        let includesPhone = includesPhone
        let upNext = kind == WidgetSnapshot.playbackKind && context.family == .systemLarge
        Task {
            let now = Date()
            var snapshot = WidgetSnapshot.load()
            if let current = snapshot, Self.shouldRead(current, at: now) {
                snapshot = await Self.readRelay(reloadingOtherThan: kind) ?? current
            } else if upNext, let current = snapshot, current.needsUpNext(at: now), Self.shouldReadUpNext(for: current, at: now) {
                snapshot = await Self.readRelay(reloadingOtherThan: kind, waitingForUpNext: true) ?? current
                // A song the push didn't bring: the other sizes of this kind
                // show it too. Not a loop: the queue is known now, or isn't
                // asked for again for a minute.
                if let fresh = snapshot, fresh.differsBeyondUpNext(from: current) {
                    WidgetCenter.shared.reloadTimelines(ofKind: kind)
                }
            }
            if upNext, let queue = snapshot?.upNext(at: now) {
                let ids = queue.songs.compactMap(\.catalogID)
                await QueueArtwork(container: .appGroup(), http: URLSessionHTTP(reuseConnections: false)).fetchMissing(ids)
            }
            completion(Self.timeline(for: snapshot, from: now, upNext: upNext, includesPhone: includesPhone))
        }
    }

    static func timeline(for snapshot: WidgetSnapshot?, from now: Date, upNext: Bool = false,
                         includesPhone: Bool = false) -> Timeline<MusicWidgetEntry> {
        // The covers are read once and shared by every entry.
        let first = MusicWidgetEntry(date: now, snapshot: snapshot, upNext: upNext, includesPhone: includesPhone)
        // Each moment either session's picture ages: the iPhone's too, which
        // no one else will reload the widget for.
        let dates = Set((snapshot?.changeDates(after: now) ?? []) + (first.phone?.changeDates(after: now) ?? []))
        let later = dates.sorted().prefix(4).map { first.at($0) }
        return Timeline(entries: [first] + later, policy: .never)
    }

    /// Once per song, or again after a minute if that read didn't bring it.
    private static func shouldReadUpNext(for snapshot: WidgetSnapshot, at now: Date) -> Bool {
        let defaults = WidgetSnapshot.defaults
        let song = "\(snapshot.title ?? "")|\(snapshot.artist ?? "")"
        if let last = defaults.dictionary(forKey: upNextReadKey), last["song"] as? String == song,
           let at = last["at"] as? Date, now.timeIntervalSince(at) < upNextRetryInterval {
            return false
        }
        defaults.set(["song": song, "at": now], forKey: upNextReadKey)
        return true
    }

    private static func shouldRead(_ snapshot: WidgetSnapshot, at now: Date) -> Bool {
        switch snapshot.phase(at: now) {
        case .lastKnown, .macAway: break
        default: return false
        }
        let defaults = WidgetSnapshot.defaults
        let last = defaults.object(forKey: lastReadKey) as? Date ?? .distantPast
        guard now.timeIntervalSince(last) >= relayReadInterval else { return false }
        defaults.set(now, forKey: lastReadKey)
        return true
    }

    /// The relay's state, saved for both widgets; the other is reloaded only
    /// if it would look different. Nil if it can't be read.
    private static func readRelay(reloadingOtherThan kind: String, waitingForUpNext: Bool = false) async -> WidgetSnapshot? {
        guard let control = try? WidgetMacControl.paired(credentials: KeychainCredentialStore()),
              var outcome = try? await control.perform(.refresh) else { return nil }
        if waitingForUpNext, outcome.state.macConnected, let playback = outcome.state.playback, playback.track != nil,
           WidgetUpNext(playback) == nil {
            try? await Task.sleep(for: .seconds(upNextLateWait))
            if let again = try? await control.perform(.refresh) { outcome = again }
        }
        await control.cacheArtwork(for: outcome.state, in: .appGroup())
        let defaults = WidgetSnapshot.defaults
        let fresh = WidgetSnapshot.from(outcome.state, previous: WidgetSnapshot.load(from: defaults))
        if WidgetSnapshot.publish(fresh, to: defaults, reload: false, confirmed: true) {
            for other in WidgetSnapshot.kinds where other != kind { WidgetCenter.shared.reloadTimelines(ofKind: other) }
        }
        return WidgetSnapshot.load(from: defaults)
    }
}
