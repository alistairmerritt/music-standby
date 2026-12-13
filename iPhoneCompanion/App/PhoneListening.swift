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

    @ObservationIgnored private var lastRead: PhoneNowPlaying?
    @ObservationIgnored private var steadyReads = 0
    @ObservationIgnored private var hasRead = false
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
        steadyReads = Self.sameMusic(fresh, lastRead) ? steadyReads + 1 : 0
        lastRead = fresh
        if !hasRead || steadyReads >= 2 || Self.sameMusic(fresh, nowPlaying) { accept(fresh, at: now) }
        hasRead = true
    }

    /// What a hand-over or a button left, at once.
    func set(_ fresh: PhoneNowPlaying?, at now: Date = Date()) {
        lastRead = fresh
        steadyReads = 0
        hasRead = true
        accept(fresh, at: now)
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
        if let fresh, let track = fresh.track {
            activity = DeviceActivity.phone(after: activity, playing: fresh.isPlaying, trackKey: track.key,
                                            position: fresh.position, now: now, lastPlayedDate: fresh.lastPlayedDate)
            #if DEBUG
            if let staged = ScreenshotMode.stagedPhoneActivity(playing: fresh.isPlaying, at: now) { activity = staged }
            #endif
        }
        if fresh?.track?.key != artworkKey { loadArtwork(for: fresh?.track) }
        if changed { publish(at: now) }
    }

    /// Same song, same playing or paused: only the position differs.
    static func sameMusic(_ a: PhoneNowPlaying?, _ b: PhoneNowPlaying?) -> Bool {
        a?.isPlaying == b?.isPlaying && a?.isStopped == b?.isStopped && a?.catalogID == b?.catalogID && a?.title == b?.title
    }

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
