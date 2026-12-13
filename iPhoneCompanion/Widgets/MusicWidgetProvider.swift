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
struct MusicWidgetProvider: TimelineProvider {
    let kind: String

    static let relayReadInterval: TimeInterval = 600
    private static let lastReadKey = "widget.lastRelayRead"

    func placeholder(in context: Context) -> MusicWidgetEntry { .placeholder }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (MusicWidgetEntry) -> Void) {
        let snapshot = WidgetSnapshot.load()
        completion(context.isPreview && snapshot?.title == nil ? .placeholder : MusicWidgetEntry(date: Date(), snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<MusicWidgetEntry>) -> Void) {
        let kind = kind
        Task {
            let now = Date()
            var snapshot = WidgetSnapshot.load()
            if let current = snapshot, Self.shouldRead(current, at: now) {
                snapshot = await Self.readRelay(reloadingOtherThan: kind) ?? current
            }
            completion(Self.timeline(for: snapshot, from: now))
        }
    }

    static func timeline(for snapshot: WidgetSnapshot?, from now: Date) -> Timeline<MusicWidgetEntry> {
        // The cover is read once and shared by every entry.
        let first = MusicWidgetEntry(date: now, snapshot: snapshot)
        let later = (snapshot?.changeDates(after: now) ?? []).prefix(4).map {
            MusicWidgetEntry(date: $0, snapshot: snapshot, artwork: first.artwork, tint: first.tint)
        }
        return Timeline(entries: [first] + later, policy: .never)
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
    private static func readRelay(reloadingOtherThan kind: String) async -> WidgetSnapshot? {
        guard let control = try? WidgetMacControl.paired(credentials: KeychainCredentialStore()),
              let outcome = try? await control.perform(.refresh) else { return nil }
        await control.cacheArtwork(for: outcome.state, in: .appGroup())
        let defaults = WidgetSnapshot.defaults
        let fresh = WidgetSnapshot.from(outcome.state, previous: WidgetSnapshot.load(from: defaults))
        if WidgetSnapshot.publish(fresh, to: defaults, reload: false, confirmed: true) {
            for other in WidgetSnapshot.kinds where other != kind { WidgetCenter.shared.reloadTimelines(ofKind: other) }
        }
        return WidgetSnapshot.load(from: defaults)
    }
}
