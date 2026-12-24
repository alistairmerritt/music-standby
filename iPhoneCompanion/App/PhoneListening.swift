import CoreGraphics
import Foundation
import MusicKit
import Observation
import StandByKit
import UIKit

/// Apple Music on this iPhone, as Home and the widgets see it (14 December
/// 2026, adaptive listening): the song, when its music last moved, and its
/// cover.
///
/// Read only while Second Chair is open on screen (Home's once-a-second
/// look) and after a hand-over. Nothing wakes the app when Apple Music
/// starts by itself, so the widgets are told what was seen last
/// (`PhoneSnapshot`), and say how old it is.
@MainActor
@Observable
final class PhoneListening {
    static let shared = PhoneListening()

    /// The one system player: made on first use, never here (see
    /// `SystemMusicPhonePlayer.player`).
    let player = SystemMusicPhonePlayer()
    /// Apple Music here, once a change has held for two seconds.
    private(set) var nowPlaying: PhoneNowPlaying?
    /// When the music here last moved; kept across launches.
    private(set) var activity: DeviceActivity?
    /// The song's cover, once found; nil while it's looked for.
    private(set) var artwork: CGImage?
    /// The song `artwork` is for (`ListeningTrack.key`).
    private(set) var artworkKey: String?
    /// When `nowPlaying` was read: its position is from then.
    private(set) var readAt: Date?
    /// When a reading last held steady (three alike, a second apart): what
    /// may overrule a hand-over's assumption (`HandoverAssumption`). Kept only
    /// while there is one.
    private(set) var steadyAt: Date?

    @ObservationIgnored private var readings = SteadyReadings()
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    /// The song whose cover is in the App Group for the widgets.
    @ObservationIgnored private var savedArtworkKey: String?

    /// Covers for Home are drawn at up to 3× 128 points; the widgets' copy is smaller.
    static let artworkSide: CGFloat = 600
    static let widgetArtworkSide: CGFloat = 300

    init() {
        let saved = PhoneSnapshot.load()
        activity = saved?.activity
        savedArtworkKey = saved?.artworkID
    }

    /// The iPhone's session as Home shows it: read now, so current.
    var session: DeviceSession? {
        guard let nowPlaying, let track = nowPlaying.track else { return nil }
        return DeviceSession(device: .iPhone, track: track, playback: nowPlaying.playback, freshness: .live, activity: activity)
    }

    /// One of Home's reads. A change counts once it has held for two
    /// seconds, so Apple Music settling during a hand-over doesn't flicker
    /// Home (23 November 2026); the first read counts at once.
    func observe(_ fresh: PhoneNowPlaying?, at now: Date = Date()) {
        let accepted = readings.observe(fresh, at: now)
        // Only a hand-over's assumption asks (five seconds at most). Kept up to
        // date all the time, it had Home drawn again every second, even with
        // nothing playing (24 December 2026).
        if HandoffMoment.shared.assumption != nil, readings.steadyAt != steadyAt { steadyAt = readings.steadyAt }
        if accepted { accept(fresh, at: now) }
    }

    /// What a hand-over or a button left, at once.
    func set(_ fresh: PhoneNowPlaying?, at now: Date = Date()) {
        readings.set(fresh)
        accept(fresh, at: now)
    }

    /// Home's iPhone player (14 December 2026): Apple Music's own buttons,
    /// then its new state as soon as it has settled.
    func control(_ kind: CommandKind) {
        player.control(kind)
        confirmSoon()
    }

    func seek(to seconds: TimeInterval) {
        player.seek(to: seconds)
        confirmSoon()
    }

    @ObservationIgnored private var confirmTask: Task<Void, Never>?

    /// After a button, a few quick reads over two seconds, rather than
    /// Home's two-second wait for each change. A reading counts once two in a row
    /// agree, so Music's moment between songs (no song, or paused) never
    /// shows, and never moves the lead to the Mac.
    private func confirmSoon() {
        #if DEBUG
        if ScreenshotMode.stagesPhone { return }
        #endif
        confirmTask?.cancel()
        confirmTask = Task { [weak self] in
            var readings = PhoneControlReadings()
            for _ in 0..<7 {
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, !Task.isCancelled else { return }
                if let settled = readings.observe(player.nowPlaying()) { set(settled) }
            }
        }
    }

    /// Continue on iPhone moved the music here: it was chosen, so it leads
    /// from now, whatever the reads say about when it started.
    func chose(at date: Date = Date()) {
        let base = activity ?? DeviceActivity(lastActiveAt: nil, startedAt: nil, wasPlaying: false,
                                              trackKey: nil, position: nil, seenAt: date)
        activity = base.chosen(at: date)
        publish(at: date)
    }

    /// Apple Music here now, or in development builds' screenshots the
    /// staged song (the simulator has no Apple Music).
    func readNow(macTrack: TrackMetadata?) -> PhoneNowPlaying? {
        #if DEBUG
        if ScreenshotMode.stagesPhone { return ScreenshotMode.stagedPhone(mac: macTrack) }
        #endif
        return player.nowPlaying()
    }

    /// Home is going off screen: the widgets get the latest look, so they
    /// vouch for it from now rather than from the last change.
    func publishLatest() { publish(at: Date()) }

    private func accept(_ fresh: PhoneNowPlaying?, at now: Date) {
        let changed = !Self.sameMusic(fresh, nowPlaying)
        nowPlaying = fresh
        readAt = now
        if let fresh, let track = fresh.track {
            activity = DeviceActivity.phone(after: activity, playing: fresh.isPlaying, trackKey: track.key,
                                            position: fresh.position, now: now, lastPlayedDate: fresh.lastPlayedDate,
                                            interrupted: fresh.isInterrupted)
            #if DEBUG
            if let staged = ScreenshotMode.stagedPhoneActivity(playing: fresh.isPlaying, at: now) { activity = staged }
            #endif
        }
        if fresh?.track?.key != artworkKey { loadArtwork(for: fresh?.track) }
        if changed { publish(at: now) }
    }

    static func sameMusic(_ a: PhoneNowPlaying?, _ b: PhoneNowPlaying?) -> Bool { SteadyReadings.sameMusic(a, b) }

    // MARK: The widgets

    private func publish(at now: Date) {
        #if DEBUG
        // Staged songs stay out of the App Group: it's the real widgets'.
        if ScreenshotMode.isOn || ScreenshotMode.stagesPhone { return }
        #endif
        guard let nowPlaying, let track = nowPlaying.track else {
            PhoneSnapshot.clear()
            return
        }
        PhoneSnapshot.publish(PhoneSnapshot(track: track, playback: nowPlaying.playback, position: nowPlaying.position,
                                            seenAt: now, activity: activity,
                                            artworkID: savedArtworkKey == track.key ? track.key : nil))
    }

    // MARK: The cover

    private func loadArtwork(for track: ListeningTrack?) {
        artworkTask?.cancel()
        artwork = nil
        artworkKey = track?.key
        guard let track else { return }
        artworkTask = Task { [player] in
            guard let image = await Self.findArtwork(for: track, player: player), !Task.isCancelled,
                  artworkKey == track.key else { return }
            artwork = image
            saveForWidgets(image, key: track.key)
        }
    }

    /// The library item's cover, else the catalogue's.
    private static func findArtwork(for track: ListeningTrack, player: SystemMusicPhonePlayer) async -> CGImage? {
        #if DEBUG
        if ScreenshotMode.stagesPhone || ScreenshotMode.isOn {
            return CatalogArtwork.demoCover(title: track.title, artist: track.artist)
        }
        #endif
        if let image = player.artwork(side: artworkSide) { return image }
        guard let id = track.catalogID, MusicAuthorization.currentStatus == .authorized else { return nil }
        let request = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(id))
        guard let song = try? await request.response().items.first,
              let url = song.artwork?.url(width: Int(artworkSide), height: Int(artworkSide)),
              let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return UIImage(data: data)?.cgImage
    }

    /// A smaller copy in the App Group, for the Now Playing and Continue
    /// Listening widgets. One at a time: a new song's replaces the last.
    private func saveForWidgets(_ image: CGImage, key: String) {
        #if DEBUG
        if ScreenshotMode.isOn || ScreenshotMode.stagesPhone { return }
        #endif
        let side = Self.widgetArtworkSide
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        guard let data = small.jpegData(compressionQuality: 0.85) else { return }
        do {
            try data.write(to: PhoneSnapshot.artworkFile(in: .appGroup()), options: .atomic)
            savedArtworkKey = key
            publish(at: Date())
        } catch {
            savedArtworkKey = nil
        }
    }
}
