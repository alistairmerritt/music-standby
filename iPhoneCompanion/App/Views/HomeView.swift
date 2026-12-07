import StandByKit
import SwiftUI
import UIKit

/// Home: what's playing on the Mac, the remote, Continue Listening and the
/// Lock Screen button. Settings has the rest (21 November 2026 redesign; it
/// was one long Form until then).
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(OnboardingCoordinator.self) private var onboarding
    @State private var phoneMusic = SystemMusicPhonePlayer()
    /// Apple Music on this phone, read once a second while Home shows.
    @State private var phoneNowPlaying: PhoneNowPlaying?
    /// For Continue Listening: Apple Music access and subscription here.
    @State private var appleMusicAccess: AppleMusicAccess = .allowed
    @State private var canPlayCatalog: Bool?
    @Environment(\.openURL) private var openURL
    @State private var showsSettings = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    /// Add to Library, beside the song (7 December 2026).
    @State private var songActions = SongActions()
    @State private var showsUpNext = false
    /// A short screen, such as an iPhone SE's: Home's spacing tightens so
    /// Continue Listening stays in view (7 December 2026).
    @State private var compact = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: compact ? 18 : 28) {
                if isDemoLayout { demoBanner }
                if !model.isDemo, !onboarding.progress.snapshot.playerHasShown { finishSetupBanner }
                ConnectionCard(macName: model.pairedMac?.name ?? "Your Mac", connection: connection, isDemo: isDemoLayout) {
                    Task { await model.reconnect() }
                }

                NowPlayingPanel(attributes: attributes, mode: nowPlayingMode, songActions: songActions,
                                // The Mac's queue isn't what plays while the iPhone has its song.
                                showUpNext: nowPlayingMode == .onIPhone ? nil : { showsUpNext = true })

                VStack(spacing: 14) {
                    if isDemoLayout {
                        // Both directions need the real Mac's Music, so the demo only says what they do.
                        Notice(symbol: nil, title: nil,
                               text: "With Second Chair on your Mac, move what’s playing to Apple Music on this iPhone, and back again.",
                               button: nil, action: nil)
                    } else if isLive {
                        ContinueListeningArea(player: phoneMusic, here: $phoneNowPlaying, status: continueListening,
                                              allowAppleMusic: allowAppleMusic,
                                              setUp: { onboarding.resume(.continueMusic) },
                                              quiet: nowPlayingMode == .onIPhone)
                    }
                    // Only while the player is turned off (first run, or after
                    // Stop Showing): opening Second Chair already shows it again
                    // and asks iOS to put it first, so a Refresh here repeated
                    // that. Refresh and Stop Showing stay in Settings
                    // (Alistair, 23 November 2026).
                    if !model.isNowPlayingEnabled, nowPlayingMode != .onIPhone {
                        ShowOnLockScreenButton(enabled: attributes != nil && isLive, sessionIsActive: sessionIsActive)
                            .transition(.opacity)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .animation(.smooth(duration: 0.45), value: nowPlayingMode)
        }
        // The whole screen's height, bars included: under 700 points is an
        // iPhone SE or the like.
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom < 700
        } action: { compact = $0 }
        .environment(\.compactHome, compact)
        // The song’s artwork, blurred, behind
        // Home, as Apple Music's player does, with a dark band at the top
        // behind the title and the Mac's card.
        .background {
            HomeBackground(artwork: showsArtworkBackground ? model.artwork : nil, style: HomeBackground.style, muted: backgroundMuted)
                .animation(.easeInOut(duration: 0.8), value: backgroundMuted)
                .modifier(HandoffBackgroundRipple())
        }
        .environment(\.colorScheme, homeScheme)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationTitle("Second Chair")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { showsSettings = true }
            }
        }
        .navigationDestination(isPresented: $showsSettings) { SettingsView() }
        // In Home's scheme, as its other sheets are: not a white sheet over
        // the dark player.
        .sheet(isPresented: $showsUpNext) {
            // The sheet's own presentation, bars included; nil follows the system.
            UpNextSheet().preferredColorScheme(homeScheme == .dark ? .dark : nil)
        }
        .overlay(alignment: .bottom) {
            if let confirmation = songActions.confirmation {
                ConfirmationCapsule(text: confirmation)
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth(duration: 0.35), value: songActions.confirmation)
        .sensoryFeedback(.success, trigger: songActions.confirmation) { _, new in new != nil }
        // Said aloud too: VoiceOver doesn't read the capsule on its own.
        .onChange(of: songActions.confirmation) { _, new in
            if let new { AccessibilityNotification.Announcement(new).post() }
        }
        .alert(LibraryChoiceSheet.failedTitle, isPresented: addFailed) {
            Button("OK") { songActions.dismissFailure() }
        } message: {
            Text(addFailureText)
        }
        // Once per song, and again on coming back, so an add made in Apple
        // Music shows. Not for the demo's invented songs, not while songs are
        // skipped past (only once one has played a moment), and only while
        // Second Chair is open on screen: the + is always there, so it
        // mustn't ask Apple Music about songs nobody is looking at.
        .task(id: SongKey(model.macTrack, model.macUpNext?.source)) {
            #if DEBUG
            if model.isDemo, let state = HomeScreenshot.library, let track = model.macTrack {
                songActions.showDemo(trackID: track.id, title: track.title, state: state)
            }
            #endif
            guard !model.isDemo else { return }
            // The last song's state goes at once; the lookup waits.
            songActions.songChanged(to: model.macTrack)
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, scenePhase == .active else { return }
            await songActions.follow(model.macTrack, source: model.macUpNext?.source)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, !model.isDemo else { return }
            Task { await songActions.follow(model.macTrack, source: model.macUpNext?.source) }
        }
        #if DEBUG
        .onAppear { if ProcessInfo.processInfo.arguments.contains("-screenshotSettings") { showsSettings = true } }
        .task {
            // -screenshotUpNext: the Up Next sheet, once the demo Mac has sent its queue.
            guard ProcessInfo.processInfo.arguments.contains("-screenshotUpNext") else { return }
            try? await Task.sleep(for: .seconds(2))
            showsUpNext = true
            // -screenshotQueueModes shuffle,unshuffle,all,one,off,clear,play2: the queue's controls, as
            // the buttons and rows send them, 3 s apart; with the demo or a real Mac (device tests).
            let arguments = ProcessInfo.processInfo.arguments
            guard let at = arguments.firstIndex(of: "-screenshotQueueModes"), arguments.count > at + 1 else { return }
            for mode in arguments[at + 1].split(separator: ",") {
                let action: QueueAction? = switch mode {
                case "shuffle": .shuffle(true)
                case "unshuffle": .shuffle(false)
                case "all": .repeatMode(.all)
                case "one": .repeatMode(.one)
                case "off": .repeatMode(.off)
                case "clear": .clear
                default:
                    mode.hasPrefix("play") ? Int(mode.dropFirst(4)).flatMap { place in
                        model.queueUpNext?.rows.first { $0.position == place - 1 }.map(QueueAction.play)
                    } : nil
                }
                guard let action else { continue }
                let failure = await model.perform(action)
                print("PPROBE queue \(mode): \(failure.map { "\($0.title): \($0.message)" } ?? "sent")")
                try? await Task.sleep(for: .seconds(3))
            }
        }
        #endif
        .task {
            // Apple Music here has no change notice worth the wiring; once a
            // second is plenty for which handoff to offer.
            var tick = 0
            // A change counts once it has held for two seconds, so Apple
            // Music settling during a hand-over doesn't flicker the buttons
            // (23 November 2026). A hand-over on Home sets it straight away.
            var lastRead: PhoneNowPlaying?
            var steadyReads = 0
            while !Task.isCancelled {
                let fresh = phoneMusic.nowPlaying()
                steadyReads = Self.sameMusic(fresh, lastRead) ? steadyReads + 1 : 0
                lastRead = fresh
                if tick == 0 || steadyReads >= 2 || Self.sameMusic(fresh, phoneNowPlaying) { phoneNowPlaying = fresh }
                let access = phoneMusic.access
                // The subscription once access is allowed, then every five minutes.
                if access != appleMusicAccess || tick % 300 == 0 { canPlayCatalog = await phoneMusic.canPlayCatalog() }
                appleMusicAccess = access
                tick += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: State

    /// What Add to Library's lookup depends on.
    private struct SongKey: Equatable {
        var trackID: String?
        var catalogID: String?
        var source: MacUpNext.Source?
        init(_ track: TrackMetadata?, _ source: MacUpNext.Source?) {
            trackID = track?.id
            catalogID = track?.catalogID
            self.source = source
        }
    }

    private var addFailed: Binding<Bool> {
        Binding(get: { songActions.failure != nil },
                set: { if !$0 { songActions.dismissFailure() } })
    }

    /// Why an add failed, in a person's words. The usual cause, seen on 28
    /// November 2026, is Sync Library being off on this iPhone.
    private var addFailureText: String {
        guard let failure = songActions.failure else { return "" }
        // Named when another song plays now, so it isn't read as about that one.
        if let song = songActions.failedSong { return "\u{201C}\(song)\u{201D} wasn’t added. " + addFailureAdvice(failure) }
        return addFailureAdvice(failure)
    }

    private func addFailureAdvice(_ failure: SongActions.Failure) -> String {
        switch failure {
        case .notInAppleMusic:
            // As Continue on iPhone says it (ContinueListeningArea).
            return "This song couldn’t be found in Apple Music."
        case .error(let reason):
            if reason.localizedCaseInsensitiveContains("capabilit") || reason.localizedCaseInsensitiveContains("not enabled") {
                return "Turn on Sync Library in Settings › Apps › Music, then try again."
            }
            return "Check your connection and try again."
        }
    }

    /// Same song, same playing or paused: only the position differs.
    private static func sameMusic(_ a: PhoneNowPlaying?, _ b: PhoneNowPlaying?) -> Bool {
        a?.isPlaying == b?.isPlaying && a?.catalogID == b?.catalogID && a?.title == b?.title
    }

    /// Dark over the song's artwork, as Apple Music's player is; otherwise
    /// the system's. The Up Next sheet takes it too.
    private var homeScheme: ColorScheme {
        showsArtworkBackground && model.artwork != nil && HomeBackground.style != .none ? .dark : colorScheme
    }

    /// The artwork goes behind Home whenever there's a song, greyed (below)
    /// when it isn't what's playing.
    private var showsArtworkBackground: Bool {
        guard attributes?.track != nil else { return false }
        switch nowPlayingMode {
        case .live: return true
        case .onIPhone, .iPhonePlaysOther, .lastKnown: return HomeBackground.mutedStyle != .hide
        }
    }

    /// While the phone has the music, or the Mac can't be reached, the Mac's
    /// song is greyed out, and so is its background.
    private var backgroundMuted: Bool {
        switch nowPlayingMode {
        case .onIPhone, .iPhonePlaysOther, .lastKnown: true
        case .live: false
        }
    }

    private var connection: ConnectionState {
        #if DEBUG
        if let state = HomeScreenshot.connection { return state }
        #endif
        return model.connection
    }

    private var attributes: MacPlaybackAttributes? {
        #if DEBUG
        if HomeScreenshot.nothingPlaying { return nil }
        #endif
        return model.attributes
    }

    /// The Mac's state is current. Not while it's offline or the relay is
    /// unreachable: then the panel shows the last song without controls.
    private var isLive: Bool {
        switch connection {
        case .macOffline, .disconnected, .failed: false
        case .connected, .connecting, .reconnecting: true
        }
    }

    private var nowPlayingMode: NowPlayingMode {
        if !isLive { return .lastKnown }
        guard iPhoneIsPlaying else { return .live }
        return iPhoneHasMacSong ? .onIPhone : .iPhonePlaysOther(phoneNowPlaying?.title)
    }

    /// Apple Music on this iPhone plays while the Mac doesn't (17 November
    /// 2026). Read once a second, like the rest of Home's view of it.
    private var iPhoneIsPlaying: Bool {
        // Just after a hand-over lands, where the music went (HandoffMoment).
        if let assumed = HandoffMoment.shared.assumesPhonePlays { return assumed }
        guard attributes?.isPlaying != true else { return false }
        #if DEBUG
        if ScreenshotMode.iPhonePlaying { return true }
        #endif
        return phoneNowPlaying?.isPlaying == true
    }

    /// The iPhone plays the Mac's current song, as Continue on iPhone leaves it.
    private var iPhoneHasMacSong: Bool {
        if HandoffMoment.shared.assumesPhonePlays == true { return true }
        #if DEBUG
        if ScreenshotMode.iPhonePlaying { return true }
        #endif
        return model.macQueuePosition(of: phoneNowPlaying?.catalogID) == 0
    }

    /// Whether there's a session, or in a development build's screenshots
    /// what `-screenshotNowPlaying` asks for (the simulator has none).
    private var sessionIsActive: Bool {
        #if DEBUG
        if ScreenshotMode.nowPlayingState != nil { return true }
        #endif
        return model.sessionController.isActive
    }

    private var continueListening: ContinueListeningStatus? {
        #if DEBUG
        if let status = HomeScreenshot.continueListening { return status }
        #endif
        return ContinueListeningStatus.assess(mac: model.macMusicConnection, appleMusicAccess: appleMusicAccess, canPlayCatalog: canPlayCatalog)
    }

    /// Asks for Apple Music access, or, once refused, opens Settings.
    private func allowAppleMusic(canAsk: Bool) async {
        if canAsk {
            _ = await phoneMusic.requestAccess()
            appleMusicAccess = phoneMusic.access
            canPlayCatalog = await phoneMusic.canPlayCatalog()
        } else if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }

    /// The demo's own layout. Development builds' screenshots of the demo
    /// show a paired Mac's instead.
    private var isDemoLayout: Bool {
        #if DEBUG
        if ScreenshotMode.isOn { return false }
        #endif
        return model.isDemo
    }

    // MARK: Banners

    /// What the demo is, for App Review above all, and the way out.
    private var demoBanner: some View {
        Notice(symbol: "sparkles", title: "Demo",
               text: "You’re trying a simulated Mac. Its songs are invented, and nothing plays aloud. Tap Show on Lock Screen, then lock your iPhone or stand it on a charger for StandBy.",
               button: "Leave Demo") { Task { await model.leaveDemo() } }
    }

    /// Until the player has shown once: the first run, from where it stopped.
    private var finishSetupBanner: some View {
        Notice(symbol: "checklist", title: "Finish setting up",
               text: "Play something on \(model.pairedMac?.name ?? "your Mac"). Your music shows up here and on your Lock Screen once it’s playing.",
               button: "Continue") { onboarding.resume(.play) }
    }
}

extension ConnectionState {
    /// The short state after the Mac's name, on Home and in Settings.
    var summary: String {
        switch self {
        case .disconnected: "Not Connected"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        // Asleep when the Mac said so as it went to sleep; otherwise it's just
        // not there (25 November 2026: it said Connected while asleep).
        case .macOffline(_, away: .asleep): "Asleep"
        case .macOffline: "Unavailable"
        case .reconnecting: "Reconnecting…"
        case .failed: "Can’t Connect"
        }
    }
}

/// Shows the Mac's music on the Lock Screen, in StandBy and in Control
/// Centre: asks iOS again, which is also how a dismissed player comes back.
/// A long press offers Stop Showing, which Settings has too.
///
/// No "showing" status anywhere: iOS's `isSystemPrimary` read false while
/// Second Chair was on the Lock Screen (8 and 17 November 2026).
private struct ShowOnLockScreenButton: View {
    @Environment(AppModel.self) private var model
    let enabled: Bool
    let sessionIsActive: Bool

    var body: some View {
        Menu {
            Button("Stop Showing", systemImage: "eye.slash", role: .destructive) {
                Task { await model.stopNowPlaying() }
            }
            .disabled(!sessionIsActive)
        } label: {
            // "Restore" once the app has a session: it may be showing already,
            // and asking again is how a hidden player comes back.
            Label(sessionIsActive ? "Restore Now Playing" : "Show on Lock Screen",
                  systemImage: sessionIsActive ? "arrow.clockwise" : "lock.iphone")
                .frame(maxWidth: .infinity)
        } primaryAction: {
            Task {
                await model.activateNowPlaying()
                // Player Display set to Live Activity: the card instead.
                await LiveActivityController.shared.showCard(fresh: true)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .tint(.primary)
        .disabled(!enabled)
        .accessibilityHint("Shows your Mac’s music on the Lock Screen, in StandBy and in Control Centre. Use it if you dismissed the player.")
    }
}

#if DEBUG
/// `-screenshotHome offline|asleep|nothing|notSetUp|access|disconnected`: Home in a
/// state the simulated Mac can't reach by itself, for screenshots.
@MainActor
enum HomeScreenshot {
    static var state: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-screenshotHome"), arguments.count > at + 1 else { return nil }
        return arguments[at + 1]
    }

    static var connection: ConnectionState? {
        switch state {
        case "offline": .macOffline(macName: "MacBook Pro")
        case "asleep": .macOffline(macName: "MacBook Pro", away: .asleep)
        case "disconnected": .disconnected
        case "reconnecting": .reconnecting
        default: nil
        }
    }

    static var nothingPlaying: Bool { state == "nothing" }

    /// `-screenshotLibrary [STATE]`: the + beside the song in that state
    /// (`SongActions.showDemo`); `available` when no state follows.
    static var library: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-screenshotLibrary") else { return nil }
        guard arguments.indices.contains(at + 1), !arguments[at + 1].hasPrefix("-") else { return "available" }
        return arguments[at + 1]
    }

    static var continueListening: ContinueListeningStatus? {
        switch state {
        case "notSetUp": .setUpOnMac
        case "access": .allowAppleMusic(canAsk: true)
        case "noSubscription": .needsAppleMusic
        // The simulator can't grant Apple Music: screenshots show it ready.
        default: ScreenshotMode.isOn ? .ready : nil
        }
    }
}
#endif

/// Home's background: the song's artwork blurred, or its colour, with a dark
/// band at the top. Nothing when there's no artwork.
struct HomeBackground: View {
    enum Style: String { case artwork, colour, none }

    let artwork: CGImage?
    let style: Style
    /// Greyed and darker, as the artwork is while the iPhone has the music.
    var muted = false

    enum MutedStyle: String { case grey, hide }
    /// `-homeBackgroundMuted grey|hide` in development builds; grey by default.
    static var mutedStyle: MutedStyle {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-homeBackgroundMuted"), arguments.count > at + 1,
           let style = MutedStyle(rawValue: arguments[at + 1]) { return style }
        #endif
        return .grey
    }

    /// `-homeBackground artwork|colour|none` in development builds; artwork by default.
    static var style: Style {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-homeBackground"), arguments.count > at + 1,
           let style = Style(rawValue: arguments[at + 1]) { return style }
        #endif
        return .artwork
    }

    var body: some View {
        if let artwork, style != .none {
            ZStack {
                switch style {
                case .artwork:
                    Image(decorative: artwork, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 70, opaque: true)
                        .saturation(muted ? 0 : 1.25)
                        // Pale covers stay readable under white text.
                        .brightness(-0.12)
                        .overlay(Color.black.opacity(muted ? 0.5 : 0.35))
                case .colour:
                    let wall = ArtworkColours.wall(for: artwork)
                    LinearGradient(colors: [wall.top, wall.bottom], startPoint: .top, endPoint: .bottom)
                case .none:
                    EmptyView()
                }
                // Dark behind the title and the Mac's card, fading out by the song.
                LinearGradient(stops: [.init(color: .black.opacity(0.85), location: 0),
                                       .init(color: .black.opacity(0.55), location: 0.18),
                                       .init(color: .clear, location: 0.42)],
                               startPoint: .top, endPoint: .bottom)
            }
            .ignoresSafeArea()
            .transition(.opacity)
            .animation(.smooth(duration: 0.6), value: ObjectIdentifier(artwork))
            .animation(.smooth(duration: 0.6), value: muted)
        } else {
            Color(.systemBackground).ignoresSafeArea()
        }
    }
}

extension EnvironmentValues {
    /// Home on a short screen, such as an iPhone SE's (7 December 2026).
    @Entry var compactHome = false
}
