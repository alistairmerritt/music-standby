#if DEBUG
import Foundation
import Observation
import StandByKit
import UIKit

/// Development builds only: the demo's songs on this phone, laid out as a
/// paired Mac's, for App Store screenshots, without unpairing the real Mac
/// (16 November 2026).
///
///     xcrun devicectl device process launch --device <udid> --terminate-existing \
///         com.alistairmerritt.MusicStandBy -- -screenshotDemo [-screenshotSong N] [-screenshotAt S] [-screenshotPaused] [-screenshotIntro]
///         [-screenshotLongNames] [-screenshotLibrary STATE] [-screenshotUpNext [-screenshotQueueLarge]]
///         [-screenshotMacName NAME] [-screenshotUpNextState STATE] [-screenshotConnectionCycle]
///         [-screenshotMacVersion V [-screenshotMacUpdate W]]
///         [-screenshotPhone pausedOnMacSong|playsOther|pausedOther|playsMacSong] [-screenshotPhoneLeads]
///
/// `N` is 1 to 6, in `MockLibrary.standard`'s order. The song starts `S` seconds in (1:12 by default)
/// and shows in Now Playing straight away. The interface stays portrait,
/// even on a charger on its side. Settings live in their own defaults suite
/// and the Keychain is never read, so the real pairing is untouched; push
/// tokens go nowhere. To go back, launch without the switch and pass
/// `-showNowPlaying`. Lock Screen controls do nothing meanwhile: the
/// extension still holds the real pairing.
@MainActor
enum ScreenshotMode {
    static var isOn: Bool { ProcessInfo.processInfo.arguments.contains("-screenshotDemo") }

    /// `-screenshotNowPlaying on`: Home's Lock Screen section as if the
    /// player had a session (the simulator can't start one).
    static var nowPlayingState: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-screenshotNowPlaying"), arguments.count > at + 1 else { return nil }
        return arguments[at + 1]
    }

    /// `-screenshotOnIPhone`: Home as if Apple Music here played the Mac's
    /// song, as after Continue on iPhone. Use with `-screenshotPaused`. The
    /// demo's Continue buttons change it, as a real hand-over would.
    static var iPhonePlaying: Bool { DemoHandover.shared.phonePlaying }

    /// `-screenshotScroll ID`: Home scrolls to that section (`continueListening`, `lockScreen`).
    static var scrollTarget: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-screenshotScroll"), arguments.count > at + 1 else { return nil }
        return arguments[at + 1]
    }

    /// `-screenshotPhone pausedOnMacSong|playsOther|pausedOther|playsMacSong`:
    /// Apple Music here as Home reads it, since the simulator has none (8
    /// December 2026; 14 December, adaptive listening): paused on the Mac's
    /// song; playing or paused on another of the demo's songs, two along
    /// (a long invented name with `-screenshotLongNames`); or playing the
    /// Mac's. `-screenshotOnIPhone` and the demo's hand-overs stage the
    /// Mac's song too. Home's own rules take it from there.
    static func stagedPhone(mac: TrackMetadata?) -> PhoneNowPlaying? {
        let handover = DemoHandover.shared
        if let held = handover.phoneHeld { return held }
        if handover.phonePlaying || handover.phoneHasMacSong, let mac {
            return song(mac, position: mac.duration > 0 ? handover.macSongPosition : 0, playing: handover.phonePlaying)
        }
        // Not before the demo Mac's song is in: the song staged depends on
        // it, and one changing while paused reads as activity here.
        guard let mac else { return nil }
        switch phoneArgument {
        case "pausedOnMacSong": return song(mac, position: 72, playing: false)
        case "playsMacSong": return song(mac, position: 72, playing: true)
        case "playsOther", "pausedOther":
            let playing = phoneArgument == "playsOther"
            let library = MockLibrary.standard.tracks
            let index = library.firstIndex { $0.title == mac.title }.map { ($0 + 2) % library.count } ?? 3
            let other = library[index]
            // One invented catalogue ID per song, as the catalogue has.
            let catalogID = String(1_799_999_990 + index)
            if ProcessInfo.processInfo.arguments.contains("-screenshotLongNames") {
                return PhoneNowPlaying(catalogID: catalogID, position: 40, isPlaying: playing,
                                       title: "Morning Ferry to the Outer Islands (Slow Crossing, Live at the Harbour Hall)",
                                       artist: other.artist, album: other.album, duration: other.duration,
                                       lastPlayedDate: Date().addingTimeInterval(-3 * 3600))
            }
            return PhoneNowPlaying(catalogID: catalogID, position: 40, isPlaying: playing, title: other.title,
                                   artist: other.artist, album: other.album, duration: other.duration,
                                   lastPlayedDate: Date().addingTimeInterval(-3 * 3600))
        default:
            return nil
        }
    }

    private static func song(_ track: TrackMetadata, position: TimeInterval, playing: Bool) -> PhoneNowPlaying {
        PhoneNowPlaying(catalogID: track.catalogID, position: position, isPlaying: playing, title: track.title,
                        artist: track.artist, album: track.album, duration: track.duration,
                        lastPlayedDate: Date().addingTimeInterval(-3 * 3600))
    }

    private static var phoneArgument: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-screenshotPhone"), arguments.count > at + 1 else { return nil }
        return arguments[at + 1]
    }

    /// Home reads a staged phone rather than Apple Music.
    static var stagesPhone: Bool { phoneArgument != nil || isOn }

    /// `-screenshotPhoneLeads`: the iPhone's music moved last, so it leads
    /// when neither or both play; otherwise the Mac's did. Staged here
    /// because the demo Mac's times are its launch's.
    static func stagedPhoneActivity(playing: Bool, at now: Date) -> DeviceActivity? {
        guard stagesPhone else { return nil }
        guard ProcessInfo.processInfo.arguments.contains("-screenshotPhoneLeads") else {
            // No times of its own, as the Mac's first paused state has none
            // (14 December 2026): neither can be told apart, so the Mac leads.
            return DeviceActivity(lastActiveAt: nil, startedAt: nil, wasPlaying: playing, trackKey: nil, position: nil,
                                  seenAt: now, playingBy: playing ? now : nil)
        }
        let later = now.addingTimeInterval(60)
        return DeviceActivity(lastActiveAt: later, startedAt: playing ? later : nil, wasPlaying: playing,
                              trackKey: nil, position: nil, seenAt: now)
    }

    /// The argument after `flag`, if any.
    private static func text(after flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: flag), arguments.count > at + 1 else { return nil }
        return arguments[at + 1]
    }

    static let suite = "com.alistairmerritt.MusicStandBy.screenshots"
    /// `-screenshotMacName NAME`: another name for the Mac, such as a long one.
    private static var mac: PairedMac {
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-screenshotMacName"), arguments.count > at + 1 {
            return PairedMac(id: DemoMode.mac.id, name: arguments[at + 1])
        }
        return PairedMac(id: DemoMode.mac.id, name: "MacBook Pro")
    }

    static func makeModel() -> AppModel {
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        // -screenshotIntro: the first-launch screen, which otherwise shows once.
        defaults.set(!showsIntro, forKey: "hasSeenIntro")
        defaults.set(true, forKey: DemoMode.key)
        PairingStore(defaults: defaults).pairedMac = mac
        let scratch = SharedContainer(directory: FileManager.default.temporaryDirectory.appending(path: "screenshots", directoryHint: .isDirectory))
        let demo = MockTransport(library: library, mac: mac, startingAt: songIndex, elapsed: number(after: "-screenshotAt") ?? 72,
                                 isPlaying: !ProcessInfo.processInfo.arguments.contains("-screenshotPaused"),
                                 musicConnection: .connected,
                                 // -screenshotMacVersion V [-screenshotMacUpdate W]: the Mac app's
                                 // version and an update its updater found (16 December 2026).
                                 macAppVersion: text(after: "-screenshotMacVersion"),
                                 macUpdateAvailable: text(after: "-screenshotMacUpdate"),
                                 // Above any earlier launch's, so the Lock Screen takes this one.
                                 revision: UInt64(Date().timeIntervalSince1970))
        return AppModel(
            transport: DemoCapableTransport(real: UnconfiguredTransport(), demo: demo, startsInDemo: true),
            sessionController: RemoteSessionController(),
            // The real App Group, so the Now Playing extension finds the covers' cache.
            container: SharedContainer.appGroup(),
            defaults: defaults,
            registrar: MockPushTokenRegistrar(container: scratch)
        )
    }

    /// Shows the song in Now Playing once the simulated Mac has sent it.
    static func start(model: AppModel) {
        guard isOn, !showsIntro else { return }
        DemoHandover.shared.startLoopIfAsked()
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            // A fresh session, so nothing of the last launch's lingers.
            await model.stopNowPlaying()
            await model.activateNowPlaying()
        }
    }

    /// The demo's songs with made-up catalogue IDs, so Continue Listening
    /// reads as it does for an Apple Music song. Nothing is tapped.
    private static var library: MockLibrary {
        MockLibrary(tracks: MockLibrary.standard.tracks.enumerated().map { offset, track in
            // -screenshotLongNames: long invented names for the song shown, and the next one.
            let long = ProcessInfo.processInfo.arguments.contains("-screenshotLongNames")
            if long, offset == songIndex {
                return TrackMetadata(id: track.id, title: "The Long Way Round Through the Harbour Lights (Extended Version)",
                                     artist: "Brennan & Hale featuring The Small Holdings",
                                     album: "Estuary: Songs from the Low Tide Sessions, Vol. 2",
                                     duration: track.duration, artworkID: track.artworkID, catalogID: String(1_800_000_001 + offset))
            }
            if long, offset == songIndex + 1 {
                return TrackMetadata(id: track.id, title: "Everything We Left at the Allotment Gate (Live at the Corn Exchange)",
                                     artist: "The Small Holdings and the Seed Catalogue Orchestra", album: track.album,
                                     duration: track.duration, artworkID: track.artworkID, catalogID: String(1_800_000_001 + offset))
            }
            return TrackMetadata(id: track.id, title: track.title, artist: track.artist, album: track.album,
                                 duration: track.duration, artworkID: track.artworkID, catalogID: String(1_800_000_001 + offset))
        })
    }

    private static var showsIntro: Bool { ProcessInfo.processInfo.arguments.contains("-screenshotIntro") }

    private static var songIndex: Int {
        number(after: "-screenshotSong").map { Int($0) - 1 } ?? 0
    }

    private static func number(after flag: String) -> Double? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: flag), arguments.indices.contains(at + 1) else { return nil }
        return Double(arguments[at + 1])
    }
}

/// Development builds' screenshots: a pretend hand-over, so Home's motion can
/// be recorded in the simulator, which has no Apple Music (23 November 2026).
/// `-motionDemo` hands over to the iPhone and back on a loop by itself.
@MainActor
@Observable
final class DemoHandover {
    static let shared = DemoHandover()

    var phonePlaying = ProcessInfo.processInfo.arguments.contains("-screenshotOnIPhone")
    /// The demo's song went to the iPhone and back: Apple Music here is
    /// paused on it, as a real hand-over leaves it.
    private(set) var phoneHasMacSong = false
    /// Where Apple Music here is on the Mac's song, after a hand-over.
    private(set) var macSongPosition: TimeInterval = 72
    /// Apple Music here while the demo Mac skips to its song.
    private(set) var phoneHeld: PhoneNowPlaying?
    /// Goes up for each automatic hand-over; `autoDirection` says which way.
    private(set) var autoRuns = 0
    private(set) var autoDirection: HandoffDirection = .toPhone

    /// About as long as a real hand-over takes, then the music has moved.
    /// Like a real one, it says when the music moves, then takes a moment
    /// more to finish.
    func run(_ direction: HandoffDirection, model: AppModel,
             arrived: @MainActor () -> Void) async -> (text: String, isFailure: Bool)? {
        try? await Task.sleep(for: .seconds(1.8))
        // `-screenshotHandoverFails`, with `-motionDemo`: the words for one that didn't.
        if ProcessInfo.processInfo.arguments.contains("-screenshotHandoverFails") {
            return ("Your Mac didn’t respond. Try again. Music is still playing on your \(ThisDevice.name).", true)
        }
        arrived()
        switch direction {
        case .toPhone:
            phonePlaying = true
            await model.send(.pause)
        case .toMac:
            // The iPhone's song, when it's another: the demo Mac can only
            // skip, so it skips to it, then picks up where the iPhone was
            // (14 December 2026, for the iPhone's own card).
            // Apple Music here stays on it meanwhile, paused.
            let here = ScreenshotMode.stagedPhone(mac: model.macTrack)
            if let here, let mac = model.macTrack, here.title != mac.title {
                var paused = here
                paused.isPlaying = false
                phoneHeld = paused
                for _ in MockLibrary.standard.tracks.indices {
                    guard model.macTrack?.title != here.title else { break }
                    let before = model.macTrack?.id
                    await model.send(.next)
                    // Its next song arrives a moment later.
                    for _ in 0..<40 where model.macTrack?.id == before { try? await Task.sleep(for: .milliseconds(50)) }
                }
                await model.seek(to: here.position)
            }
            await model.send(.play)
            phonePlaying = false
            phoneHasMacSong = true
            phoneHeld = nil
            if let here { macSongPosition = here.position }
        }
        try? await Task.sleep(for: .seconds(0.8))
        return nil
    }

    func startLoopIfAsked() {
        guard ProcessInfo.processInfo.arguments.contains("-motionDemo") else { return }
        Task {
            try? await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                autoDirection = phonePlaying ? .toMac : .toPhone
                autoRuns += 1
                try? await Task.sleep(for: .seconds(7))
            }
        }
    }
}

#endif
