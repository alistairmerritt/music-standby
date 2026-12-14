import StandByKit
import SwiftUI
import UIKit
import WidgetKit

#if DEBUG
/// `-widgetPreview`: the real widget views, in each state, at the sizes and
/// margins measured on an iPhone 15 Pro's Home Screen (13 December 2026), for
/// review. `-widgetBoard NAME` picks the page (see `Board`).
///
/// `-widgetDemo STATE:COVER` also writes a snapshot for the real widgets on
/// the Home Screen, as the Now Playing extension would: STATE is playing,
/// paused, lastKnown, onIPhone, asleep, phonePlaying or phoneMacAsleep;
/// COVER a demo cover, low-sun say.
///
/// `-widgetCompare TITLE|ARTIST|FILE` puts a song of your own on the
/// `compare` board, with its cover from FILE in the App Group container, to
/// set beside a screenshot of Apple Music's widget. Nothing is committed.
struct WidgetPreviewPage: View {
    static var isOn: Bool { ProcessInfo.processInfo.arguments.contains("-widgetPreview") }

    fileprivate static func argument(after flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    enum Board: String {
        case continueSmall = "continue-small"
        case continueMedium = "continue-medium"
        /// Continue Listening following either session (14 December 2026).
        case continueAdaptive = "continue-adaptive"
        case continueStates = "continue-states"
        case playbackSmall = "playback-small"
        case playbackMedium = "playback-medium"
        case playbackMediumNotes = "playback-medium-notes"
        case playbackLarge = "playback-large"
        case playbackLargeStates = "playback-large-states"
        case playbackLargeMore = "playback-large-more"
        case coversBundled = "covers-bundled"
        case coversRange = "covers-range"
        case compare
        case none
    }

    private var board: Board { Self.argument(after: "-widgetBoard").flatMap(Board.init(rawValue:)) ?? .continueSmall }

    // Measured on the reference screenshot (iPhone 15 Pro, iOS 27).
    static let smallSide: CGFloat = 162.2
    static let mediumWidth: CGFloat = 343.6
    /// Music's large widget on the same Home Screen.
    static let largeHeight: CGFloat = 360
    static let gap: CGFloat = 19.2
    static let margin: CGFloat = 17.7
    static let cornerRadius: CGFloat = 24

    var body: some View {
        ZStack {
            Color(white: 0.07).ignoresSafeArea()
            VStack(spacing: 14) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in row }
            }
            .padding(.top, 20)
        }
        .task { Self.writeDemoSnapshotIfAsked() }
    }

    // MARK: Boards

    private var rows: [AnyView] {
        switch board {
        case .continueSmall:
            return pairs([
                (.continueListening, Sample.playing("low-sun"), "Playing"),
                (.continueListening, Sample.paused("small-hours"), "Paused"),
                (.continueListening, Sample.lastKnown("rooftop-season"), "Last played"),
                (.continueListening, Sample.onIPhone("ticket-hall"), "On iPhone"),
                (.continueListening, Sample.asleep("tidewater"), "Mac asleep"),
                (.continueListening, Sample.paused("allotment"), "Paused"),
                (.continueListening, Sample.nothing(), "Nothing playing"),
                (.continueListening, nil, "Not paired"),
            ], family: .systemSmall)
        case .continueMedium:
            return [
                tile(.continueListening, Sample.playing("low-sun"), .systemMedium, "Playing"),
                tile(.continueListening, Sample.paused("small-hours"), .systemMedium, "Paused"),
                tile(.continueListening, Sample.lastKnown("rooftop-season"), .systemMedium, "Last played"),
                tile(.continueListening, Sample.onIPhone("ticket-hall"), .systemMedium, "On iPhone"),
            ]
        case .continueAdaptive:
            return pairs([
                (.continueListening, Sample.macLeads("low-sun", phone: "ticket-hall"), "Mac playing, iPhone paused before"),
                (.continueListening, Sample.phoneLeads("ticket-hall", playing: true, mac: "low-sun"), "iPhone playing"),
                (.continueListening, Sample.phoneLeads("rooftop-season", playing: false, mac: "low-sun"), "iPhone paused last"),
                (.continueListening, Sample.phoneLeads("rooftop-season", playing: true, mac: "low-sun", seen: 900), "iPhone, last seen 15 min ago"),
            ], family: .systemSmall) + [
                tile(.continueListening, Sample.phoneLeads("ticket-hall", playing: true, mac: "low-sun"), .systemMedium, "iPhone playing"),
                tile(.continueListening, Sample.phoneLeads("rooftop-season", playing: true, mac: "low-sun", seen: 900), .systemMedium,
                     "iPhone, last seen 15 min ago: its song should have ended"),
            ]
        case .continueStates:
            // Review §10–11: freshness, an away Mac, and no song to name.
            return pairs([
                (.continueListening, Sample.phoneLeads("ticket-hall", playing: true, mac: "low-sun", seen: 150), "iPhone, seen 2½ min ago"),
                (.continueListening, Sample.phoneLeads("ticket-hall", playing: true, mac: "low-sun", macAway: .asleep), "Mac asleep just now"),
                (.continueListening, Sample.onIPhone("low-sun"), "No iPhone song to name"),
                (.continueListening, Sample.away("tidewater", .quit), "Mac closed"),
                (.continueListening, Sample.asleep("tidewater"), "Mac asleep: continues here"),
                (.continueListening, Sample.phoneLeads("ticket-hall", playing: true, mac: "low-sun", macAway: .asleep, awayFor: 1_200),
                 "Asleep 20 min ago: may be back"),
            ], family: .systemSmall) + [
                tile(.continueListening, Sample.phoneLeads("ticket-hall", playing: true, mac: "low-sun", macAway: .asleep), .systemMedium,
                     "Mac asleep just now"),
            ]
        case .playbackSmall:
            return pairs([
                (.macPlayback, Sample.playing("low-sun"), "Playing"),
                (.macPlayback, Sample.paused("small-hours"), "Paused"),
                (.macPlayback, Sample.lastKnown("rooftop-season"), "Last played"),
                (.macPlayback, Sample.asleep("tidewater"), "Mac asleep"),
                (.macPlayback, Sample.playing("ticket-hall", note: WidgetNote(message: "Waiting for Mac", isError: false)), "Sent, awaiting the Mac"),
                (.macPlayback, Sample.paused("allotment", note: WidgetNote(message: "Mac didn’t answer")), "Command failed"),
                (.macPlayback, Sample.nothing(), "Nothing playing"),
                (.macPlayback, nil, "Not paired"),
            ], family: .systemSmall)
        case .playbackMedium:
            return [
                tile(.macPlayback, Sample.playing("low-sun"), .systemMedium, "Playing"),
                tile(.macPlayback, Sample.paused("small-hours"), .systemMedium, "Paused"),
                tile(.macPlayback, Sample.lastKnown("rooftop-season"), .systemMedium, "Last played"),
                tile(.macPlayback, Sample.asleep("tidewater"), .systemMedium, "Mac asleep"),
            ]
        case .playbackMediumNotes:
            return [
                tile(.macPlayback, Sample.playing("ticket-hall", note: WidgetNote(message: "Waiting for Mac", isError: false)), .systemMedium, "Sent, awaiting the Mac"),
                tile(.macPlayback, Sample.paused("allotment", note: WidgetNote(message: "Mac didn’t answer")), .systemMedium, "Command failed"),
                tile(.macPlayback, Sample.nothing(), .systemMedium, "Nothing playing"),
                tile(.macPlayback, nil, .systemMedium, "Not paired"),
            ]
        case .playbackLarge:
            return [
                tile(.macPlayback, Sample.playing("low-sun"), .systemLarge, "Playing, with Up Next"),
                tile(.macPlayback, Sample.paused("small-hours"), .systemLarge, "Paused"),
            ]
        case .playbackLargeStates:
            return [
                tile(.macPlayback, Sample.asleep("tidewater"), .systemLarge, "Mac asleep: no queue shown"),
                tile(.macPlayback, Sample.playing("allotment", queue: .empty), .systemLarge, "Nothing queued"),
            ]
        case .playbackLargeMore:
            return [
                tile(.macPlayback, Sample.lastKnown("rooftop-season"), .systemLarge, "Last played: no queue shown"),
                tile(.macPlayback, Sample.playing("ticket-hall", queue: .unreadable, note: WidgetNote(message: "No longer in Up Next")),
                     .systemLarge, "Not connected to Music; a row's song gone"),
            ]
        case .coversBundled:
            let covers = ["low-sun", "small-hours", "rooftop-season", "ticket-hall", "tidewater", "allotment"]
            return pairs(covers.map { (.continueListening, Sample.paused($0), $0) }, family: .systemSmall)
                + [tile(.macPlayback, Sample.playing("low-sun"), .systemMedium, "low-sun")]
        case .coversRange:
            return pairs(SyntheticCover.allCases.map { cover in
                (.continueListening, Sample.paused(cover), cover.rawValue)
            }, family: .systemSmall)
                + [tile(.macPlayback, Sample.paused(SyntheticCover.acid), .systemMedium, SyntheticCover.acid.rawValue)]
        case .compare:
            guard let compare = Sample.compare() else { return [AnyView(Text("Pass -widgetCompare TITLE|ARTIST|FILE").foregroundStyle(.white))] }
            return [
                tile(.continueListening, compare, .systemMedium, "Continue Listening"),
                AnyView(HStack(alignment: .top, spacing: Self.gap) {
                    tile(.continueListening, compare, .systemSmall, "Continue Listening")
                    tile(.macPlayback, compare, .systemSmall, "Mac Playback")
                }),
                tile(.macPlayback, compare, .systemMedium, "Mac Playback"),
            ]
        case .none:
            return []
        }
    }

    enum Kind { case continueListening, macPlayback }

    private func pairs(_ items: [(Kind, MusicWidgetEntry?, String)], family: WidgetFamily) -> [AnyView] {
        stride(from: 0, to: items.count, by: 2).map { index in
            let pair = Array(items[index..<min(index + 2, items.count)])
            return AnyView(HStack(alignment: .top, spacing: Self.gap) {
                ForEach(Array(pair.enumerated()), id: \.offset) { _, item in
                    tile(item.0, item.1, family, item.2)
                }
            })
        }
    }

    /// One widget as the Home Screen draws it: the system's margins, the
    /// container background and corner, and a label beneath.
    private func tile(_ kind: Kind, _ entry: MusicWidgetEntry?, _ family: WidgetFamily, _ label: String) -> AnyView {
        let entry = entry ?? MusicWidgetEntry(date: Date(), snapshot: nil, artwork: nil, tint: nil)
        let width = family == .systemSmall ? Self.smallSide : Self.mediumWidth
        let height = family == .systemLarge ? Self.largeHeight : Self.smallSide
        return AnyView(VStack(spacing: 6) {
            Group {
                switch kind {
                case .continueListening: ContinueListeningView(entry: entry, familyOverride: family)
                case .macPlayback: MacPlaybackView(entry: entry, familyOverride: family)
                }
            }
            .padding(Self.margin)
            .frame(width: width, height: height)
            .background {
                switch kind {
                case .continueListening: WidgetTintBackground(tint: entry.shownTint)
                case .macPlayback: MacPlaybackBackground(tint: entry.tint, familyOverride: family)
                }
            }
            .clipShape(.rect(cornerRadius: Self.cornerRadius, style: .continuous))
            .environment(\.colorScheme, .dark)
            Text(label)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.75))
        })
    }

    // MARK: The real widgets

    /// `-widgetDemo STATE:COVER`: a snapshot for the Home Screen's widgets.
    static func writeDemoSnapshotIfAsked() {
        guard let value = argument(after: "-widgetDemo") else { return }
        let parts = value.split(separator: ":").map(String.init)
        let cover = parts.count > 1 ? parts[1] : "low-sun"
        let entry: MusicWidgetEntry? = switch parts.first {
        case "paused": Sample.paused(cover)
        case "lastKnown": Sample.lastKnown(cover)
        case "onIPhone": Sample.onIPhone(cover)
        case "asleep": Sample.asleep(cover)
        case "nothing": Sample.nothing()
        // This iPhone's song leading, the Mac's paused (14 December 2026).
        case "phonePlaying": Sample.phoneLeads(cover, playing: true, mac: "low-sun")
        case "phoneMacAsleep": Sample.phoneLeads(cover, playing: true, mac: "low-sun", macAway: .asleep)
        // Both playing, the Mac's song newer: its Continue opens Home to ask
        // before replacing this iPhone's (14 December 2026).
        case "bothMacLeads": Sample.bothPlaying(cover, phone: "rooftop-season")
        default: Sample.playing(cover)
        }
        guard let snapshot = entry?.snapshot, let data = try? JSONEncoder().encode(snapshot) else { return }
        WidgetSnapshot.defaults.set(data, forKey: "widget.snapshot")
        if let phone = entry?.phone {
            _ = PhoneSnapshot.publish(phone, reload: false)
        } else {
            PhoneSnapshot.clear(reload: false)
        }
        WidgetSnapshot.reloadWidgets()
    }
}

// MARK: - Samples

/// The demo's songs, invented, in each state the widgets can be in.
@MainActor
private enum Sample {
    static let songs: [String: (title: String, artist: String, album: String, duration: TimeInterval)] = [
        "low-sun": ("Low Sun", "Drift Hotel", "Breakwater", 214),
        "small-hours": ("Small Hours", "Fen Lights", "Small Hours", 251),
        "rooftop-season": ("Rooftop Season", "Remy Saint", "Rooftop Season", 198),
        "ticket-hall": ("Ticket Hall", "Polly Atlas", "Departures", 232),
        "tidewater": ("Tidewater", "Brennan & Hale", "Tidewater", 276),
        "allotment": ("Allotment", "The Small Holdings", "Allotment", 187),
    ]

    /// Up Next as the Mac might send it.
    enum Queue { case demo, empty, unreadable }

    private static func snapshot(_ cover: String, playing: Bool, updated: TimeInterval = 0, note: WidgetNote? = nil,
                                 queue: Queue = .demo) -> WidgetSnapshot {
        let song = songs[cover] ?? songs["low-sun"]!
        let at = Date().addingTimeInterval(-updated)
        var upNext = MusicWidgetEntry.demoUpNext(after: song.title, artist: song.artist)
        switch queue {
        case .demo: break
        case .empty: upNext.songs = []
        case .unreadable: upNext = WidgetUpNext(afterTitle: song.title, afterArtist: song.artist, songs: [], takesCommands: false, readable: false)
        }
        return WidgetSnapshot(macName: "Mac", title: song.title, artist: song.artist, album: song.album,
                              artworkID: "mock-art-\(cover)", macPlaying: playing, updatedAt: at, revision: 1,
                              elapsed: 42, capturedAt: at, duration: song.duration, canGoNext: true, canGoPrevious: true,
                              macConnected: true, note: note, upNext: upNext)
    }

    private static func entry(_ snapshot: WidgetSnapshot) -> MusicWidgetEntry {
        MusicWidgetEntry(date: Date(), snapshot: snapshot, upNext: true)
    }

    static func playing(_ cover: String, queue: Queue = .demo, note: WidgetNote? = nil) -> MusicWidgetEntry {
        entry(snapshot(cover, playing: true, note: note, queue: queue))
    }
    static func paused(_ cover: String, note: WidgetNote? = nil) -> MusicWidgetEntry { entry(snapshot(cover, playing: false, note: note)) }
    static func lastKnown(_ cover: String) -> MusicWidgetEntry { entry(snapshot(cover, playing: false, updated: 3_600)) }

    static func onIPhone(_ cover: String) -> MusicWidgetEntry {
        var value = snapshot(cover, playing: false)
        value.onIPhone = true
        return entry(value)
    }

    /// The Mac's song, with this iPhone's paused one older, as the widget
    /// sees them both (14 December 2026).
    static func macLeads(_ cover: String, phone: String) -> MusicWidgetEntry {
        var mac = snapshot(cover, playing: true)
        mac.activity = DeviceActivity(lastActiveAt: Date(), startedAt: Date().addingTimeInterval(-60), wasPlaying: true,
                                      trackKey: nil, position: 42, seenAt: Date())
        return with(phone: phoneSnapshot(phone, playing: false, seen: 1_800, active: 3_600), mac: mac)
    }

    /// Both playing, the Mac's started later, so it leads.
    static func bothPlaying(_ cover: String, phone: String) -> MusicWidgetEntry {
        var mac = snapshot(cover, playing: true)
        mac.activity = DeviceActivity(lastActiveAt: Date(), startedAt: Date().addingTimeInterval(-60), wasPlaying: true,
                                      trackKey: nil, position: 42, seenAt: Date())
        // Seen just now, playing since before the Mac's song started.
        var here = phoneSnapshot(phone, playing: true, seen: 5, active: 600)
        here.activity?.startedAt = Date().addingTimeInterval(-600)
        return with(phone: here, mac: mac)
    }

    /// This iPhone's song leading: playing, or paused after the Mac's.
    /// `seen`: seconds since Second Chair last saw it.
    static func phoneLeads(_ cover: String, playing: Bool, mac macCover: String, seen: TimeInterval = 30,
                           macAway: MacAway? = nil, awayFor: TimeInterval = 60) -> MusicWidgetEntry {
        var mac = snapshot(macCover, playing: false, updated: macAway == nil ? 0 : awayFor)
        if let macAway {
            mac.macConnected = false
            mac.macAway = macAway
        }
        mac.activity = DeviceActivity(lastActiveAt: Date().addingTimeInterval(-7_200), startedAt: nil, wasPlaying: false,
                                      trackKey: nil, position: 42, seenAt: Date())
        return with(phone: phoneSnapshot(cover, playing: playing, seen: seen, active: seen), mac: mac)
    }

    private static func phoneSnapshot(_ cover: String, playing: Bool, seen: TimeInterval, active: TimeInterval) -> PhoneSnapshot {
        let song = songs[cover] ?? songs["low-sun"]!
        let at = Date().addingTimeInterval(-seen)
        return PhoneSnapshot(track: ListeningTrack(title: song.title, artist: song.artist, album: song.album,
                                                   catalogID: "17999999\(cover.count)", duration: song.duration),
                             playback: playing ? .playing : .paused, position: 42, seenAt: at,
                             activity: DeviceActivity(lastActiveAt: Date().addingTimeInterval(-active), startedAt: playing ? at : nil,
                                                      wasPlaying: playing, trackKey: nil, position: 42, seenAt: at),
                             artworkID: "mock-art-\(cover)")
    }

    private static func with(phone: PhoneSnapshot, mac: WidgetSnapshot) -> MusicWidgetEntry {
        let base = entry(mac)
        let imagery = WidgetImagery.phone(phone)
        return MusicWidgetEntry(date: Date(), snapshot: mac, artwork: base.artwork, tint: base.tint, phone: phone,
                                phoneArtwork: imagery.image, phoneTint: imagery.tint, previousPrimary: nil)
    }

    static func asleep(_ cover: String) -> MusicWidgetEntry { away(cover, .asleep) }

    static func away(_ cover: String, _ reason: MacAway) -> MusicWidgetEntry {
        var value = snapshot(cover, playing: false)
        value.macConnected = false
        value.macAway = reason
        return entry(value)
    }

    static func nothing() -> MusicWidgetEntry {
        entry(WidgetSnapshot(macName: "Mac", updatedAt: Date(), macConnected: true))
    }

    static func paused(_ cover: SyntheticCover) -> MusicWidgetEntry {
        let image = cover.image
        let value = WidgetSnapshot(macName: "Mac", title: cover.title, artist: cover.artist, macPlaying: false, updatedAt: Date(),
                                   revision: 1, elapsed: 42, capturedAt: Date(), duration: 200, canGoNext: true, canGoPrevious: true,
                                   macConnected: true)
        return MusicWidgetEntry(date: Date(), snapshot: value, artwork: image, tint: image?.cgImage.map { ArtworkTint.from($0) })
    }

    /// `-widgetCompare TITLE|ARTIST|FILE`, FILE in the App Group container.
    static func compare() -> MusicWidgetEntry? {
        guard let value = WidgetPreviewPage.argument(after: "-widgetCompare") else { return nil }
        let parts = value.split(separator: "|").map(String.init)
        guard parts.count == 3,
              let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier),
              let image = UIImage(contentsOfFile: folder.appendingPathComponent(parts[2]).path) else { return nil }
        let song = WidgetSnapshot(macName: "Mac", title: parts[0], artist: parts[1], macPlaying: false, updatedAt: Date(),
                                  revision: 1, elapsed: 42, capturedAt: Date(), duration: 200, canGoNext: true, canGoPrevious: true,
                                  macConnected: true)
        return MusicWidgetEntry(date: Date(), snapshot: song, artwork: image, tint: image.cgImage.map { ArtworkTint.from($0) })
    }
}

// MARK: - Covers for the range of backgrounds

/// Covers drawn here to test the background against the kinds of artwork
/// the bundled covers don't have: mostly white, mostly black, monochrome,
/// warm, cool and saturated in opposing hues. Invented, like the demo's.
enum SyntheticCover: String, CaseIterable {
    case white = "mostly white"
    case black = "mostly black"
    case mono = "monochrome"
    case warm = "warm, saturated"
    case cool = "cool"
    case acid = "saturated, two hues"

    var title: String {
        switch self {
        case .white: "Salt Flats"
        case .black: "Last Northbound"
        case .mono: "Graphite"
        case .warm: "Heatwave Static"
        case .cool: "Blue Hour Ferry"
        case .acid: "Acid Garden"
        }
    }

    var artist: String {
        switch self {
        case .white: "Mira Okon"
        case .black: "The Late Service"
        case .mono: "Hollis Grey"
        case .warm: "Coral Drive"
        case .cool: "Lindqvist"
        case .acid: "Fernhouse"
        }
    }

    @MainActor var image: UIImage? {
        let renderer = ImageRenderer(content: art.frame(width: 240, height: 240))
        renderer.scale = 2.5
        return renderer.uiImage
    }

    @ViewBuilder private var art: some View {
        switch self {
        case .white:
            ZStack(alignment: .bottomLeading) {
                Color(red: 0.96, green: 0.95, blue: 0.92)
                Circle().fill(Color(white: 0.12)).frame(width: 34).offset(x: 170, y: -160)
                Rectangle().fill(Color(white: 0.75)).frame(height: 1).offset(y: -70)
                Text("SALT FLATS").font(.system(size: 13, weight: .semibold)).kerning(3).foregroundStyle(Color(white: 0.2)).padding(18)
            }
        case .black:
            ZStack(alignment: .topLeading) {
                Color(white: 0.04)
                Rectangle().fill(Color(red: 0.95, green: 0.62, blue: 0.2)).frame(width: 150, height: 2).offset(x: 20, y: 150)
                Circle().fill(Color(white: 0.9)).frame(width: 5).offset(x: 172, y: 148)
                Text("THE LATE SERVICE").font(.system(size: 10, weight: .medium)).kerning(2).foregroundStyle(Color(white: 0.55)).padding(18)
            }
        case .mono:
            ZStack {
                LinearGradient(colors: [Color(white: 0.62), Color(white: 0.18)], startPoint: .top, endPoint: .bottom)
                Circle().stroke(Color(white: 0.92), lineWidth: 10).frame(width: 120).offset(x: -30, y: -10)
                Rectangle().fill(Color(white: 0.08)).frame(width: 90, height: 150).offset(x: 60, y: 50)
            }
        case .warm:
            ZStack {
                LinearGradient(colors: [Color(red: 1, green: 0.55, blue: 0.1), Color(red: 0.86, green: 0.12, blue: 0.16)], startPoint: .top, endPoint: .bottom)
                Circle().fill(Color(red: 1, green: 0.88, blue: 0.3)).frame(width: 110).offset(y: 30)
                Text("Heatwave Static").font(.system(size: 22, weight: .heavy, design: .rounded)).foregroundStyle(.white).offset(y: -80)
            }
        case .cool:
            ZStack {
                LinearGradient(colors: [Color(red: 0.05, green: 0.12, blue: 0.38), Color(red: 0.1, green: 0.55, blue: 0.68)], startPoint: .top, endPoint: .bottom)
                Rectangle().fill(.white.opacity(0.85)).frame(height: 2).offset(y: 40)
                Capsule().fill(Color(white: 0.06)).frame(width: 70, height: 16).offset(x: -20, y: 32)
            }
        case .acid:
            HStack(spacing: 0) {
                Color(red: 0.92, green: 0.1, blue: 0.62)
                VStack(spacing: 0) {
                    Color(red: 0.55, green: 0.92, blue: 0.1)
                    Color(red: 0.98, green: 0.92, blue: 0.2)
                }
            }
        }
    }
}
#endif
