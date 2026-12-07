import AppKit
import CompanionCore
import SwiftUI

/// For review only: `MSB_RENDER_LISTENING=<folder>` draws the Listening
/// windows in each state, light and dark, to PNGs and quits (6 December
/// 2026), as `MenuRender` does for the panel. It runs before the companion
/// exists: no Keychain, no files kept, no network. Nothing here runs normally.
@MainActor
enum ListeningRender {
    static var folder: URL? {
        ProcessInfo.processInfo.environment["MSB_RENDER_LISTENING"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static func run(into folder: URL) -> Never {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, view, size) in fixtures {
            for dark in [false, true] {
                draw(view, size: size, dark: dark, to: folder.appendingPathComponent("\(name)\(dark ? "-dark" : "").png"))
            }
        }
        exit(0)
    }

    private static func draw(_ view: AnyView, size: NSSize?, dark: Bool, to file: URL) {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let fitting = size ?? host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: fitting), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.frame = NSRect(origin: .zero, size: fitting)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
    }

    // MARK: Fixtures (the invented demo records only)

    private static let now = Date()

    private static func settings(history: Bool = false, user: String? = nil, nowPlaying: Bool = false,
                                 retention: ListeningHistory.Retention = .year) -> ListeningController.Settings {
        var settings = ListeningController.Settings()
        settings.historyOn = history
        settings.listenBrainzUser = user
        settings.sendsNowPlaying = nowPlaying
        settings.retention = retention
        return settings
    }

    private static func settingsView(_ settings: ListeningController.Settings, _ service: ListeningController.Service,
                                     waiting: Int = 0, problem: ListeningController.ConnectResult = .connected,
                                     token: String = "", connecting: Bool = false) -> AnyView {
        AnyView(ListeningSettingsView(model: ListeningSettingsModel(settings: settings, service: service, waiting: waiting),
                                      actions: ListeningSettingsActions(), problem: ListeningSettingsView.problem(for: problem),
                                      token: token, connecting: connecting))
    }

    private struct Song {
        var title: String
        var artist: String
        var album: String
        var catalogID: String?
        var hue: Double
    }

    private static let songs = [
        Song(title: "Low Sun", artist: "Drift Hotel", album: "Breakwater", catalogID: "1000000001", hue: 0.06),
        Song(title: "Small Hours", artist: "Fen Lights", album: "Lit Windows", catalogID: nil, hue: 0.6),
        Song(title: "Rooftop Season", artist: "Remy Saint", album: "Daylight Savings", catalogID: "1000000003", hue: 0.12),
        Song(title: "Ticket Hall", artist: "Polly Atlas", album: "Concourse", catalogID: "1000000004", hue: 0.85),
        Song(title: "Tidewater", artist: "Brennan & Hale", album: "Estuary", catalogID: "1000000005", hue: 0.5),
        Song(title: "Allotment", artist: "The Small Holdings", album: "Seed Catalogue", catalogID: "1000000006", hue: 0.3),
    ]

    private static func entry(_ song: Song, minutesAgo: Double) -> ListeningHistory.Entry {
        let track = ListenTrack(trackID: song.title, title: song.title, artist: song.artist, album: song.album,
                                duration: 210, catalogID: song.catalogID)
        return ListeningHistory.Entry(Listen(track: track, startedAt: now.addingTimeInterval(-minutesAgo * 60), heard: 210),
                                      artworkID: song.catalogID == nil ? nil : song.album)
    }

    /// Oldest first, as the store gives them: today, yesterday and last week,
    /// with one song played three times in a row.
    private static var entries: [ListeningHistory.Entry] {
        let plays: [(Int, Double)] = [
            (5, 60 * 24 * 6 + 30), (4, 60 * 24 * 6 + 26),
            (2, 60 * 24 + 40), (3, 60 * 24 + 36), (1, 60 * 24 + 32),
            (0, 50), (1, 46), (2, 42), (2, 38), (2, 34), (3, 30), (4, 8),
        ]
        return plays.map { entry(songs[$0.0], minutesAgo: $0.1) }
    }

    private static func cover(_ id: String) -> NSImage? {
        guard let song = songs.first(where: { $0.album == id }) else { return nil }
        let size = NSSize(width: 72, height: 72)
        let image = NSImage(size: size)
        image.lockFocus()
        NSGradient(colors: [NSColor(hue: song.hue, saturation: 0.55, brightness: 0.85, alpha: 1),
                            NSColor(hue: song.hue + 0.08, saturation: 0.7, brightness: 0.3, alpha: 1)])?
            .draw(in: NSRect(origin: .zero, size: size), angle: -70)
        image.unlockFocus()
        return image
    }

    private static func historyView(_ entries: [ListeningHistory.Entry]?, on: Bool = true, query: String = "") -> AnyView {
        AnyView(ListeningHistoryView(entries: entries, historyOn: on, now: now, query: query, groupNow: true, cover: cover))
    }

    private static var fixtures: [(String, AnyView, NSSize?)] {
        let historySize = NSSize(width: 420, height: 560)
        return [
            ("l01-settings-off", settingsView(settings(), .off), nil),
            ("l02-settings-history-on", settingsView(settings(history: true), .off), nil),
            ("l03-settings-wrong-token", settingsView(settings(), .off, problem: .invalid, token: "not-a-token"), nil),
            ("l04-settings-connected", settingsView(settings(history: true, user: "fenlights"), .upToDate), nil),
            ("l05-settings-waiting", settingsView(settings(user: "fenlights", nowPlaying: true),
                                                  .waiting(count: 3, until: now.addingTimeInterval(600)), waiting: 3), nil),
            ("l06-settings-needs-token", settingsView(settings(user: "fenlights"), .needsToken, waiting: 2), nil),
            ("l13-settings-connecting", settingsView(settings(), .off, token: "an-invented-token", connecting: true), nil),
            ("l14-settings-unreachable", settingsView(settings(history: true), .off, problem: .unreachable, token: "an-invented-token"), nil),
            ("l15-settings-submitting", settingsView(settings(history: true, user: "fenlights", retention: .month), .sending, waiting: 1), nil),
            ("l16-settings-no-keychain", settingsView(settings(), .off, problem: .couldNotSave, token: "an-invented-token"), nil),
            ("l07-history", historyView(entries), historySize),
            ("l08-history-search", historyView(entries, query: "fen"), historySize),
            ("l09-history-search-none", historyView(entries, query: "Marigold"), historySize),
            ("l10-history-empty", historyView([]), historySize),
            ("l11-history-off", historyView(nil, on: false), historySize),
            // 61 days, a song each, in a window tall enough to show where
            // the first 60 end with Show Earlier Days.
            ("l12-history-long", historyView((0..<61).reversed().map { entry(songs[$0 % songs.count], minutesAgo: Double($0) * 1_440 + 30) }),
             NSSize(width: 420, height: 6_200)),
        ]
    }
}
