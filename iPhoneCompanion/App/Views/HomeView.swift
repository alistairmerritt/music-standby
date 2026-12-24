import StandByKit
import SwiftUI
import UIKit

/// Home: what's playing on the Mac, the remote, Continue Listening and the
/// Lock Screen button. Settings has the rest (21 November 2026 redesign; it
/// was one long Form until then).
///
/// 8 December 2026 (Direction G): no bar. "Second Chair" is a large title
/// with a capsule on its right for the Mac's connection and Settings, and
/// Home fills the screen: the player at the top, Continue Listening on the
/// floor, the spare height between them. The Mac's card shows only when the
/// connection needs explaining, below the last song where the remote was,
/// so the song doesn't move.
///
/// 14 December 2026 (adaptive listening): Home follows the listening, the
/// Mac's or this iPhone's (`ListeningState`). The session that leads takes
/// the player's place, with Continue Listening for its song; the other is a
/// card below it. The Mac's player is as it was when the Mac leads; when
/// the iPhone does, its card opens that player in a sheet.
///
/// 19 December 2026 (Direction D.1): upright, one list of parts whose places
/// depend on the screen alone (`HomeColumn`), and one way for things to
/// change: what's different gives way, what's the same stays.
///
/// 20 December 2026 (Direction E.3): upright, two contained players
/// (`ContainedHome`): the session open, as a player with its Continue, and
/// the other folded under it, which opens in place. The wider layouts are
/// as they were, the other session still opening in a sheet.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(OnboardingCoordinator.self) private var onboarding
    /// Apple Music on this phone, read once a second while Home shows.
    @State private var phone = PhoneListening.shared
    /// A hand-over's progress, kept while its buttons move.
    @State private var runner = ContinueListeningRun()
    /// The Mac's player, open over this iPhone's session.
    @State private var showsMacSession = false
    /// When Play was last tapped in the Mac's sheet: the one change that
    /// closes it (14 December 2026, review §5).
    @State private var macSheetPlayedAt: Date?
    /// This iPhone's player, open over the Mac's session (14 December 2026,
    /// from review: the two sessions open the same way).
    @State private var showsPhoneSession = false
    /// When Play was last tapped in this iPhone's sheet, as the Mac's.
    @State private var phoneSheetPlayedAt: Date?
    /// Which session led last, for when the times can't tell.
    @State private var lastPrimary: ListeningDevice? = Self.savedPrimary
    /// For Continue Listening: Apple Music access and subscription here.
    @State private var appleMusicAccess: AppleMusicAccess = .allowed
    @State private var canPlayCatalog: Bool?
    @Environment(\.openURL) private var openURL
    @State private var showsSettings = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Add to Library, beside the song (7 December 2026).
    @State private var songActions = SongActions()
    /// Add to Library for this iPhone's song, while its session leads.
    @State private var phoneSongActions = SongActions()
    /// Each session's song as links into Apple Music (18 December 2026):
    /// the Mac's player and sheet take the Mac's, this iPhone's take its own.
    @State private var macLinks = SongLinks()
    @State private var phoneLinks = SongLinks()
    @State private var transportFailure: TransportFailure?
    @State private var showsUpNext = false
    /// Home's first moments, before the app has asked the relay to connect:
    /// the model starts out disconnected, which showed "Not Connected" and
    /// Reconnect for a moment at every launch (8 December 2026).
    @State private var launching = true
    /// Whether the Mac's state was current when the connection last settled.
    /// Connecting and reconnecting keep it: a retry from Unavailable keeps the
    /// card, whose pill says it's connecting, and a blip while connected
    /// keeps the remote (8 December 2026, from the technical review).
    @State private var settledLive = true
    /// Home's size inside the safe areas, which picks its layout.
    @State private var containerSize: CGSize = .zero
    @State private var safeInsets = EdgeInsets()
    @AppStorage(LandscapeArtwork.key) private var landscapeArtwork = LandscapeArtwork.standard
    @AppStorage(ArtworkLayout.key) private var artworkLayout = ArtworkLayout.standard
    /// Upright, the session opened from its folded card; nil for the one
    /// that leads. Cleared whenever the lead changes, so the player open is
    /// the one with the music again.
    @State private var openedSession: ListeningDevice?
    /// When Home last went to the background, so a card opened long ago
    /// doesn't greet the person on their return (21 December 2026).
    @State private var backgroundedAt: Date?
    /// Full Screen (14 December 2026; "Display Mode" in the brief): the
    /// wider layouts with Home's chrome put away, for a device left out
    /// beside the Mac. Never on its own: tapped in, tapped or turned out.
    @State private var displayMode = false
    /// Full Screen's last touch, and whether it has dimmed since.
    @State private var lastTouch = Date()
    @State private var dimmed = false
    #if DEBUG
    /// `-screenshotConnectionCycle`: the connection's states in turn.
    @State private var cycledConnection: ConnectionState?
    #endif

    /// How long a card opened by hand outlasts a trip away from the app.
    static let openedCardKeeps: TimeInterval = 120

    /// Home's widest column: about an iPhone Pro Max's, held upright.
    static let widestColumn: CGFloat = 520
    /// At the accessibility text sizes, which keep the column on an iPad
    /// too: wider, or a song's title takes a line for every word (v1.1).
    static let widestColumnLargeText: CGFloat = 720

    var body: some View {
        // The composition for the space Home has (14 December 2026): the
        // column upright, or a wider layout. Everything below, from reading
        // Apple Music to the sheets, is the same for all of them, so turning
        // the device or resizing a window starts nothing again.
        //
        // The space is the window's, measured by a GeometryReader, which
        // never grows with what's inside it. Measured from the content
        // instead, the wider layouts fed their own width back: an open
        // iPhone Duo's 867 points crept to 1003, and closing it kept the
        // open layout (14 December 2026, in the simulator).
        GeometryReader { proxy in
            Group {
                if usesWideLayout { wideHome } else { portraitHome(proxy) }
            }
            .onChange(of: proxy.size, initial: true) { _, size in containerSize = size }
            .onChange(of: proxy.safeAreaInsets, initial: true) { _, insets in safeInsets = insets }
        }
        .onChange(of: usesWideLayout) { _, wide in
            // Full Screen belongs to the wider layouts: upright, or with
            // nothing to show, Home is itself again.
            if !wide { displayMode = false }
        }
        .modifier(KeepsScreenAwake(showsSong: listening.primary != nil))
        .onChange(of: connection, initial: true) { _, state in
            switch state {
            case .connected: settledLive = true
            case .macOffline, .disconnected, .failed: settledLive = false
            case .connecting, .reconnecting: break
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(3))
            launching = false
        }
        // The song’s artwork, blurred, behind
        // Home, as Apple Music's player does, with a dark band at the top
        // behind the title and the Mac's card.
        // The leading session's: the Mac's, or this iPhone's (14 December 2026).
        .background {
            HomeBackground(artwork: backgroundArtwork, style: HomeBackground.style)
                .modifier(HandoffBackgroundRipple())
        }
        .environment(\.colorScheme, homeScheme)
        .transportAlert($transportFailure)
        // No bar: the title row holds Settings and scrolls with Home. The
        // title stays the back button's word in Settings.
        .toolbar(.hidden, for: .navigationBar)
        .navigationTitle("Second Chair")
        .navigationDestination(isPresented: $showsSettings) { SettingsView() }
        // In Home's scheme, as its other sheets are: not a white sheet over
        // the dark player.
        .sheet(isPresented: $showsUpNext) {
            // The sheet's own presentation, bars included; nil follows the system.
            UpNextSheet(songActions: songActions).preferredColorScheme(homeScheme == .dark ? .dark : nil)
        }
        .sheet(isPresented: $showsMacSession) {
            MacSessionSheet(attributes: attributes, mode: isLive ? .live : .lastKnown, songActions: songActions, links: macLinks,
                            liveWording: liveWording, attentionCard: showsCard && !isDemoLayout ? AnyView(connectionCard) : nil,
                            onTransport: { if $0 == .play { macSheetPlayedAt = Date() } },
                            continueArea: isDemoLayout ? nil : AnyView(continueArea(for: .mac)))
        }
        .sheet(isPresented: $showsPhoneSession) {
            PhoneSessionSheet(attributes: phoneAttributes, panel: phoneSheetPanel, songActions: phoneSongActions, links: phoneLinks,
                              runner: runner,
                              continueArea: AnyView(continueArea(for: .iPhone)))
        }
        // Continue from either sheet: once its song plays on the other
        // device, Home shows it there, so the sheet closes. Opening or
        // closing a sheet never starts a hand-over (14 December 2026, from
        // review).
        .onChange(of: runner.working) { previous, working in
            guard working == nil, runner.result?.isFailure != true else { return }
            if previous == .macToPhone, showsMacSession { showsMacSession = false }
            if previous == .phoneToMac, showsPhoneSession { showsPhoneSession = false }
        }
        // This iPhone's song gone from Apple Music: nothing left to show.
        .onChange(of: listening.iPhone == nil) { _, gone in if gone { showsPhoneSession = false } }
        // A widget's tap (14 December 2026): the session it showed. The Mac's
        // opens its player in the sheet while this iPhone's leads; either
        // way Home is where it's shown, so Settings closes.
        .onOpenURL { url in
            guard let device = SessionLink.device(for: url) else { return }
            showsSettings = false
            showsUpNext = false
            // Upright, the session's own card opens in place.
            if !usesWideLayout {
                if listening.session(device) != nil { openedSession = device }
                return
            }
            if device == .mac, phoneLeads { showsMacSession = true }
            if device == .iPhone, !phoneLeads, listening.iPhone != nil { showsPhoneSession = true }
        }
        // A widget's Continue that would replace a song: Home asks, so
        // nothing covers it (14 December 2026).
        .onChange(of: HandoverReview.shared.pending) { _, request in
            guard request != nil else { return }
            showsSettings = false
            showsUpNext = false
            showsMacSession = false
            showsPhoneSession = false
            // The question is asked under the song that leads.
            openedSession = nil
        }
        // Continue on Mac's question about the library: over this iPhone's
        // sheet while it's open, which asks it itself.
        .sheet(item: Binding(get: { showsPhoneSession ? nil : runner.libraryPrompt }, set: { runner.libraryPrompt = $0 }),
               onDismiss: { runner.libraryPromptClosed() }) { LibraryChoiceSheet(prompt: $0) }
        // The folded session starting to play by itself (headphones, Control
        // Centre, the Mac's keyboard) while the card opened by hand isn't
        // playing: it opens, as music that starts should be in front. A
        // playing card opened by hand stays.
        // Only the session itself starting counts: opening a paused card
        // while the other plays isn't music starting, and mustn't undo the
        // tap (21 December 2026, found on the iPhone).
        .onChange(of: listening.mac?.isPlaying == true) { was, now in startedPlaying(.mac, was: was, now: now) }
        .onChange(of: listening.iPhone?.isPlaying == true) { was, now in startedPlaying(.iPhone, was: was, now: now) }
        .onChange(of: listening.primary) { _, primary in
            openedSession = nil
            // The Mac's player in a sheet is for while the iPhone leads: it
            // closes once its own Play has put the Mac first, and for
            // nothing else. Up Next, Add to Library, the volume, or the
            // iPhone pausing by itself leave it open (review §5).
            if primary == .mac, let played = macSheetPlayedAt, Date().timeIntervalSince(played) < 15 {
                showsMacSession = false
            }
            macSheetPlayedAt = nil
            // This iPhone's, the same way, once its own Play puts it first.
            if primary == .iPhone, let played = phoneSheetPlayedAt, Date().timeIntervalSince(played) < 15 {
                showsPhoneSession = false
            }
            phoneSheetPlayedAt = nil
        }
        // The system's player, and with it the volume buttons, follows the
        // session shown first; a card opened over it changes nothing
        // (14 December 2026, `SystemPlayerClaim`).
        .onChange(of: listening.primary, initial: true) { _, primary in
            Task { await model.listeningLeadChanged(to: primary) }
        }
        .onChange(of: decidedPrimary) { _, primary in
            guard let primary else { return }
            lastPrimary = primary
            #if DEBUG
            if ScreenshotMode.stagesPhone { return }
            #endif
            // For the widgets, when their own times can't tell.
            if !model.isDemo { ListeningPrimary.save(primary) }
        }
        // The capsule, the tap felt and spoken, or the alert, for Add to
        // Library: here, unless the Queue is in front and says it.
        // Each session's sheet says it itself while it's open.
        .modifier(LibraryFeedback(songActions: songActions, isInFront: !showsUpNext && !showsMacSession && !showsPhoneSession))
        .modifier(LibraryFeedback(songActions: phoneSongActions, isInFront: phoneInFront && !showsMacSession && !showsPhoneSession))
        // A link that opened nothing, said for the player in front.
        .modifier(LinkFeedback(links: macLinks, isInFront: !phoneInFront && !showsUpNext && !showsMacSession && !showsPhoneSession))
        .modifier(LinkFeedback(links: phoneLinks, isInFront: phoneInFront && !showsMacSession && !showsPhoneSession))
        // This iPhone's song, the same way, while it leads.
        .task(id: SongKey(phoneTrack, nil)) {
            guard !model.isDemo else { return }
            phoneSongActions.songChanged(to: phoneTrack)
            phoneLinks.songChanged(to: phoneTrack)
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, scenePhase == .active else { return }
            await phoneSongActions.follow(phoneTrack, source: nil)
            await followPhoneLinks()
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
            if model.isDemo, let mode = HomeScreenshot.links {
                macLinks.showDemo(model.macTrack, mode: mode)
            }
            #endif
            guard !model.isDemo else { return }
            // The last song's state goes at once; the lookup waits.
            songActions.songChanged(to: model.macTrack)
            macLinks.songChanged(to: model.macTrack)
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, scenePhase == .active else { return }
            await songActions.follow(model.macTrack, source: model.macUpNext?.source)
            await followMacLinks()
        }
        #if DEBUG
        .task(id: phoneTrack?.id) {
            // -screenshotLinks: this iPhone's demo song has links too.
            if model.isDemo, let mode = HomeScreenshot.links { phoneLinks.showDemo(phoneTrack, mode: mode) }
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
            // The widgets get the latest look at Apple Music here.
            if phase != .active { phone.publishLatest() }
            // Upright, a card opened by hand stays open while the person is
            // here and for a short trip away (to Apple Music and back); after
            // longer, Home opens on the session that leads, as at launch
            // (21 December 2026, from use on the iPhone).
            if phase == .background { backgroundedAt = Date() }
            if phase == .active, let away = backgroundedAt {
                if Date().timeIntervalSince(away) > Self.openedCardKeeps { openedSession = nil }
                backgroundedAt = nil
            }
            guard phase == .active, !model.isDemo else { return }
            Task {
                await songActions.follow(model.macTrack, source: model.macUpNext?.source)
                await followMacLinks()
            }
            if phoneTrack != nil {
                Task {
                    await phoneSongActions.follow(phoneTrack, source: nil)
                    await followPhoneLinks()
                }
            }
        }
        #if DEBUG
        .onAppear { if ProcessInfo.processInfo.arguments.contains("-screenshotSettings") { showsSettings = true } }
        .task {
            // -screenshotMacSession: the Mac's player in its sheet, over this iPhone's session.
            guard ProcessInfo.processInfo.arguments.contains("-screenshotMacSession") else { return }
            try? await Task.sleep(for: .seconds(3))
            showsMacSession = true
        }
        .task {
            // -screenshotPhoneSession: this iPhone's player in its sheet, over the Mac's session.
            guard ProcessInfo.processInfo.arguments.contains("-screenshotPhoneSession") else { return }
            try? await Task.sleep(for: .seconds(3))
            showsPhoneSession = true
        }
        .task {
            // -screenshotOpenOther: upright, the folded card opens 4 s in, as a
            // tap opens it; with -screenshotOpenCycle, it folds and opens again
            // every 3 s, four times, for recordings of the motion. With
            // -screenshotOpenChangeMind, each opening is turned back after
            // `-screenshotOpenChangeMind` milliseconds, as a second tap would.
            let arguments = ProcessInfo.processInfo.arguments
            guard arguments.contains("-screenshotOpenOther") else { return }
            let changeMind = arguments.firstIndex(of: "-screenshotOpenChangeMind").flatMap { at in
                arguments.count > at + 1 ? Double(arguments[at + 1]) : nil
            }
            try? await Task.sleep(for: .seconds(4))
            for turn in 0..<(arguments.contains("-screenshotOpenCycle") ? 4 : 1) {
                if turn > 0 { try? await Task.sleep(for: .seconds(3)) }
                openedSession = openSession == listening.primary ? listening.primary?.other : nil
                if let changeMind {
                    try? await Task.sleep(for: .milliseconds(Int(changeMind)))
                    openedSession = openSession == listening.primary ? listening.primary?.other : nil
                }
            }
        }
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
        .task {
            // -screenshotConnectionCycle: the connection's states in turn,
            // 4 s apart, for recordings of the capsule and the card.
            guard ProcessInfo.processInfo.arguments.contains("-screenshotConnectionCycle") else { return }
            let mac = model.pairedMac?.name ?? "MacBook Pro"
            let states: [ConnectionState] = [.connected(macName: mac), .reconnecting, .macOffline(macName: mac, away: .asleep),
                                             .connecting, .connected(macName: mac), .macOffline(macName: mac, away: .quit),
                                             .reconnecting, .connected(macName: mac)]
            try? await Task.sleep(for: .seconds(3))
            for state in states {
                cycledConnection = state
                try? await Task.sleep(for: .seconds(4))
            }
        }
        #endif
        .task {
            // Apple Music here has no change notice worth the wiring; once a
            // second is plenty for which handoff to offer.
            var tick = 0
            // A change counts once it has held for two seconds
            // (`PhoneListening.observe`); a hand-over sets it straight away.
            while !Task.isCancelled {
                phone.observe(phone.readNow(macTrack: model.macTrack))
                let access = phone.player.access
                // The subscription once access is allowed, then every five minutes.
                if access != appleMusicAccess || tick % 300 == 0 { canPlayCatalog = await phone.player.canPlayCatalog() }
                appleMusicAccess = access
                tick += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Upright: the two sessions as contained players, the one open with
    /// its Continue, the other folded under it (Direction E.3).
    private func portraitHome(_ screen: GeometryProxy) -> some View {
        var above: [AnyView] = []
        if isDemoLayout { above.append(AnyView(demoBanner)) }
        if !model.isDemo, !onboarding.progress.snapshot.playerHasShown { above.append(AnyView(finishSetupBanner)) }
        if cardAtTop { above.append(AnyView(macStatusCard.transition(.giveWay))) }
        var below: [AnyView] = []
        if !isDemoLayout {
            // Without a song on the Mac, its card if it has one.
            if phoneLeads, listening.mac == nil, showsCard { below.append(AnyView(macStatusCard.transition(.arrive))) }
            // Only while the player is turned off (first run, or after Stop Showing).
            if !phoneLeads, !model.isNowPlayingEnabled {
                below.append(AnyView(ShowOnLockScreenButton(enabled: attributes != nil && isLive, sessionIsActive: sessionIsActive)
                    .transition(.arrive)))
            }
        }
        return ContainedHome(screen: screen, sessions: containedSessions, open: openSession, onOpen: { openedSession = $0 },
                             layout: artworkLayout,
                             header: AnyView(ContainedTitleRow(connection: connection, isDemo: isDemoLayout) { showsSettings = true }),
                             above: above, below: below,
                             nothing: AnyView(ContainedNothing(mentionsPhone: phoneIsReadable && !isDemoLayout)))
            .animation(homeAnimation, value: shownNow)
    }

    // MARK: Contained players (20 December 2026, Direction E.3)

    /// The card open upright: the one opened, while it has a song, or the
    /// session that leads.
    private var openSession: ListeningDevice? {
        openedSession.flatMap { listening.session($0) != nil ? $0 : nil } ?? listening.primary
    }

    /// This iPhone's player is the one in front: leading on a wide layout,
    /// or open upright.
    private var phoneInFront: Bool { usesWideLayout ? phoneLeads : openSession == .iPhone }

    /// Both sessions for the cards, the Mac's first.
    private var containedSessions: [ContainedSession] {
        var sessions: [ContainedSession] = []
        if let mac = listening.mac, let attributes { sessions.append(macCard(mac, attributes: attributes)) }
        if let iPhone = listening.iPhone { sessions.append(phoneCard(iPhone)) }
        return sessions
    }

    /// Open in Apple Music as the player's icon, wherever it's one of the
    /// song's actions: it's never the blue button (21 December 2026). For
    /// a Mac that's away, its last song opens from its catalogue ID here,
    /// asking nothing of the Mac. Not in the demo, whose songs are invented.
    private func showsMusicIcon(_ device: ListeningDevice) -> Bool {
        guard !isDemoLayout else { return false }
        // As the card's own Continue asks: for the session that leads, nil.
        let options = ContinueListeningArea.options(model: model, listening: listening,
                                                    device: device == listening.primary ? nil : device, macIsLive: isLive,
                                                    macAwayReason: macAwayReason, macAway: macAway, status: continueListening)
        return options.actions.contains(.openMusic)
    }

    /// A folded session started playing while the card opened by hand
    /// isn't playing: the card opened by hand gives way.
    private func startedPlaying(_ device: ListeningDevice, was: Bool, now: Bool) {
        guard now, !was, let opened = openedSession, opened != device,
              listening.session(opened)?.isPlaying != true else { return }
        openedSession = nil
    }

    /// The Mac with no song, upright: its state and what to do, shaped as a folded player.
    private var macStatusCard: some View {
        ContainedMacStatus(words: MacAwayWords(connection, isDemo: isDemoLayout) ?? MacAwayWords(.connecting)!) {
            Task { await model.reconnect() }
        }
    }

    /// Continue for the card's song: for the session that leads as it
    /// always was, so a widget's question is asked there.
    private func cardActions(_ device: ListeningDevice) -> AnyView {
        if isDemoLayout {
            // Both directions need the real Mac's Music, so the demo only says what they do.
            return AnyView(Notice(symbol: nil, title: nil,
                                  text: "With Second Chair on your Mac, move what’s playing to Apple Music on this \(ThisDevice.name), and back again.",
                                  button: nil, action: nil)
                .padding(.bottom, 24))
        }
        return AnyView(continueArea(for: device == listening.primary ? nil : device))
    }

    private func macCard(_ mac: DeviceSession, attributes: MacPlaybackAttributes) -> ContainedSession {
        let folded: String = switch connection {
        case .macOffline(_, away: .asleep): "Mac asleep"
        case .macOffline: "Mac unavailable"
        default: mac.label
        }
        return ContainedSession(
            device: .mac, track: mac.track, attributes: attributes, live: isLive,
            status: isLive ? liveWording.text : "Last played on Mac", statusSymbol: isLive ? "laptopcomputer" : "clock",
            foldedStatus: folded, sameSong: macSameSongPosition.flatMap(macSameSongWords), artwork: model.artwork,
            songActions: songActions, links: macLinks,
            transport: { kind in Task { if let failure = await model.send(kind) { transportFailure = failure } } },
            seek: { seconds in Task { await model.seek(to: seconds) } },
            setVolume: { level in Task { await model.setVolume(level) } },
            showUpNext: isLive ? { showsUpNext = true } : nil,
            openInMusic: { Task { await macLinks.openInAppleMusic(with: openURL) } },
            showsMusicIcon: showsMusicIcon(.mac), actions: cardActions(.mac),
            note: isLive || isDemoLayout ? nil : MacAwayWords(connection).map { words in
                AnyView(MacAwayNote(words: words) { Task { await model.reconnect() } })
            })
    }

    private func phoneCard(_ iPhone: DeviceSession) -> ContainedSession {
        ContainedSession(
            device: .iPhone, track: iPhone.track, attributes: phoneAttributes, live: true,
            status: iPhone.label, statusSymbol: ThisDevice.symbol, foldedStatus: iPhone.label,
            sameSong: phoneSameSongPosition.flatMap { iPhone.isPlaying ? nil : "At \(Self.time($0))" },
            artwork: phoneArtwork, songActions: phoneSongActions, links: phoneLinks,
            transport: { phone.control($0) }, seek: { phone.seek(to: $0) }, setVolume: nil, showUpNext: nil,
            openInMusic: { Task { await phoneLinks.openInAppleMusic(with: openURL) } },
            showsMusicIcon: showsMusicIcon(.iPhone), actions: cardActions(.iPhone), note: nil)
    }

    /// Where the Mac's song stands, while this iPhone has the same song:
    /// "At 0:25", under the first line that says whether that's paused or
    /// last played. While it's known to be playing the position moves, so
    /// the artist stays instead (nil).
    private func macSameSongWords(_ position: TimeInterval) -> String? {
        if case .macOffline = connection { return "At \(Self.time(position))" }
        if let mac = listening.mac, mac.freshness == .live, mac.playback == .playing { return nil }
        return "At \(Self.time(position))"
    }

    private static func time(_ position: TimeInterval) -> String {
        Duration.seconds(max(0, position)).formatted(.time(pattern: .minuteSecond))
    }

    /// What Home shows, as far as it changes by itself: when any of it does,
    /// Home moves to the new state with one animation (19 December 2026;
    /// until then a new song only replaced the last).
    private struct ShownNow: Equatable {
        var primary: ListeningDevice?
        var isLive, showsCard, showsLockScreenButton: Bool
        var song, words, otherSong, otherWords: String?
    }

    private var shownNow: ShownNow {
        let listening = listening, other = listening.secondarySession
        return ShownNow(primary: listening.primary, isLive: isLive, showsCard: showsCard,
                        showsLockScreenButton: !model.isNowPlayingEnabled,
                        song: listening.primarySession?.track.key, words: phoneLeads ? listening.iPhone?.label : liveWording.text,
                        otherSong: other?.track.key, otherWords: other.map { "\($0.label) \(connection.summary)" })
    }

    // MARK: Wider layouts (14 December 2026)

    private var layout: ListeningLayout {
        ListeningLayout.decide(width: containerSize.width, height: containerSize.height,
                               accessibilityText: typeSize.isAccessibilitySize)
    }

    /// The wider layouts are for a song. Without one, during setup, in the
    /// demo, or with the Mac's card at the top, Home keeps its column,
    /// centred, which says those things best.
    private var usesWideLayout: Bool {
        layout != .portrait && showsControls && !cardAtTop && !isDemoLayout
            && (model.isDemo || onboarding.progress.snapshot.playerHasShown)
    }

    private var isLandscape: Bool { layout == .landscape }

    /// Short of room for the Up Next line and the other device's row: an
    /// iPhone on its side, an open iPhone Duo (867 by 635 points in the
    /// simulator), an iPad mini on its side. They go in the top row
    /// instead, as small buttons.
    private var tightWide: Bool { isLandscape || containerSize.height < 760 }

    /// The leading session's cover, as the panel shows it.
    private var wideCover: CGImage? { phoneLeads ? phoneArtwork : model.artwork }

    /// The song's artwork beside or above everything else, with the same
    /// hand-over motion as the column's.
    private var wideHome: some View {
        // On its side, the safe area is the margin at the sides, and more
        // above and below: everything about 12% under the most it could be
        // (14 December 2026, from review on an iPhone 15 Pro: none was "a
        // little too big", then 7% less was still too big).
        let hPad: CGFloat = isLandscape ? 0 : 40
        let vPad: CGFloat = isLandscape ? 20 : 28
        let stacked = layout == .expanded(stacked: true)
        // Side by side, Settings goes in the player's top row, as Apple
        // Music's player has no title: the room goes to the song.
        let titleRoom: CGFloat = stacked && !displayMode ? 76 : 0
        // Centred on the screen, not the safe area: on an iPhone on its side
        // the home indicator's inset is at the bottom only, so the top takes
        // the same again (14 December 2026, from review).
        let evenTop = max(0, safeInsets.bottom - safeInsets.top)
        let evenBottom = max(0, safeInsets.top - safeInsets.bottom)
        let width = max(0, containerSize.width - hPad * 2)
        let height = max(0, containerSize.height - vPad * 2 - titleRoom - evenTop - evenBottom)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if titleRoom > 0 {
                    HomeTitleRow(connection: connection, isDemo: isDemoLayout) { showsSettings = true }
                        .frame(height: titleRoom - 24, alignment: .top)
                        .padding(.bottom, 24)
                        .transition(.opacity)
                }
                if stacked {
                    let art = min(width, stackedArtwork(height: height), 560)
                    VStack(spacing: 32) {
                        wideArtwork(size: art, linked: true)
                        widePlayerColumn(minHeight: 0)
                            .frame(maxWidth: 640)
                    }
                    .frame(maxWidth: .infinity)
                } else if WideDirection.current == .immersive {
                    // Direction B, explored and not chosen: the cover full
                    // height at the edge, the player beside it.
                    HStack(spacing: 0) {
                        Color.clear.frame(width: width * 0.44)
                        widePlayerColumn(minHeight: height)
                            .padding(.leading, isLandscape ? 28 : 56)
                    }
                    .frame(minHeight: height)
                } else if isLandscape {
                    // An iPhone on its side: the song centred with room
                    // around it, the controls, then Continue in a quiet row
                    // (14 December 2026, from review). The artwork beside
                    // them, as tall as the space allows, with the song's top
                    // row level with its top and Continue's row with its
                    // bottom; or, in Settings, none. Full Screen is the song
                    // alone, so its arrows put the artwork away and bring it
                    // back: on its side the status bar is hidden anyway,
                    // and the arrows seemed to do nothing (14 December 2026,
                    // from review).
                    if landscapeArtwork && !displayMode {
                        // Room between the artwork and the controls, as
                        // StandBy leaves (14 December 2026, from review: the
                        // progress bar all but touched it at 28). With
                        // nothing in a row above the song, 320 holds the
                        // controls, so the artwork can stay full height.
                        let gap: CGFloat = 56
                        let art = max(120, min(height, width - gap - 320))
                        HStack(alignment: .top, spacing: gap) {
                            // A tap puts the artwork away, as Full Screen's
                            // arrows did; the arrows there bring it back.
                            Button {
                                lastTouch = Date()
                                displayMode = true
                            } label: {
                                wideArtwork(size: art)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Full Screen")
                            .accessibilityHint("Shows the song without its artwork.")
                            widePanel(WidePlayer(scale: .landscape, volume: false, upNext: false, besideArtwork: true),
                                      footer: AnyView(landscapeFloor))
                                .frame(height: art)
                        }
                        .frame(maxWidth: .infinity, minHeight: height)
                    } else {
                        widePanel(WidePlayer(scale: .landscape, volume: false, upNext: false), footer: AnyView(landscapeFloor))
                            .frame(height: height)
                    }
                } else {
                    // The artwork is the tallest thing, as tall as the space
                    // allows, leaving the column room for its top row. The
                    // column runs from the artwork's top to its bottom: its
                    // top row level with the top, Continue level with the
                    // bottom (14 December 2026).
                    let gap: CGFloat = isLandscape ? 28 : 48
                    let column: CGFloat = isLandscape ? 360 : 400
                    let art = max(120, min(height, width - gap - column, isLandscape ? .infinity : width * 0.58))
                    HStack(alignment: .top, spacing: gap) {
                        // Not a link: the brief keeps artwork still in any
                        // landscape space (18 December 2026). The song's
                        // lines beside it still open Apple Music.
                        wideArtwork(size: art)
                        widePlayerColumn(minHeight: art)
                    }
                    .frame(minHeight: height)
                }
            }
            .padding(.horizontal, hPad)
            .padding(.top, vPad + evenTop)
            .padding(.bottom, vPad + evenBottom)
            .frame(minHeight: containerSize.height)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(alignment: .leading) {
            if WideDirection.current == .immersive, layout != .expanded(stacked: true) {
                GeometryReader { proxy in
                    if let cover = wideCover {
                        Image(decorative: cover, scale: 1).resizable().scaledToFill()
                            .frame(width: proxy.size.width * 0.5, height: proxy.size.height)
                            .clipped()
                            .mask(LinearGradient(stops: [.init(color: .black, location: 0.7), .init(color: .clear, location: 1)],
                                                 startPoint: .leading, endPoint: .trailing))
                    }
                }
                .ignoresSafeArea()
            }
        }
        .environment(\.compactHome, isLandscape)
        // On its side and in Full Screen the song's lines open Apple Music
        // as they do upright (18 December 2026, Alistair: "like it does in
        // portrait"); a tap on a dimmed screen only brightens it, as
        // FullScreenDimming's cover takes it. The artwork stays as it was:
        // on its side a tap puts it away.
        .environment(\.artworkLinksEnabled, !isLandscape && !displayMode)
        .environment(\.continueInline, isLandscape)
        .animation(homeAnimation, value: listening.primary)
        .animation(homeAnimation, value: isLive)
        .animation(homeAnimation, value: displayMode)
        .modifier(FullScreenDimming(isOn: displayMode, lastTouch: $lastTouch, dimmed: $dimmed))
        .statusBarHidden(displayMode)
        .persistentSystemOverlays(displayMode ? .hidden : .automatic)
    }

    /// `linked`: the artwork opens where the music plays from (18 December
    /// 2026), above the column on an upright iPad or iPhone Duo. Never in a
    /// space wider than it's tall: on an iPhone on its side a tap puts the
    /// artwork away, and an iPad on its side is kept the same.
    private func wideArtwork(size: CGFloat, linked: Bool = false) -> some View {
        HandoffArtwork {
            LinkedArtwork(links: linked ? leadingLinks : nil, trackID: leadingTrackID) {
                Artwork(image: wideCover, size: size, cornerRadius: size > 240 ? 16 : 12)
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
    }

    /// The artwork above the player, upright on an iPad: 0.36 of the height,
    /// or less where the Mac's column, with Up Next, Open in Apple Music and
    /// the other device's row, would then run off the foot (19 December
    /// 2026: an iPad mini's and an 11-inch iPad's row did). The same
    /// whichever device leads, so a hand-over doesn't resize it. Where the
    /// column can't fit at any sensible size, as on an open iPhone Duo, it
    /// scrolls and the artwork keeps its size.
    private func stackedArtwork(height: CGFloat) -> CGFloat {
        let full = height * 0.36
        // The column, the gap above it and a margin at the foot, in points.
        let left = height - 690
        guard !displayMode, left >= height * 0.27 else { return full }
        return min(full, left)
    }

    /// The player as a column: its label row, the song, the controls, then
    /// Continue Listening and the other device's session at the foot.
    private func widePlayerColumn(minHeight: CGFloat) -> some View {
        let wide = WidePlayer(scale: isLandscape ? .landscape : .expanded, volume: !isLandscape,
                              upNext: !tightWide && !displayMode)
        // The song at the top and Continue on the floor, as the column's own
        // Home is: as tall as the artwork, unless they need more.
        return FootAnchoredStack(minHeight: minHeight, minGap: isLandscape ? 14 : 28) {
            widePanel(wide)
            VStack(spacing: 0) {
                HStack(alignment: .continueMiddle, spacing: 12) {
                    if showsContinueArea { continueArea }
                    // The Mac's Up Next beside Continue where there's no room
                    // for its line, as Open in Apple Music is beside Continue on
                    // Mac (14 December 2026).
                    if tightWide, !displayMode, !phoneLeads, isLive {
                        RoundGlassButton(symbol: "list.bullet", label: "Up Next") { showsUpNext = true }
                    }
                }
                // The other device's session, as a row where there's room.
                if !tightWide, !displayMode { otherSession }
                if !phoneLeads, !model.isNowPlayingEnabled, !displayMode {
                    ShowOnLockScreenButton(enabled: attributes != nil && isLive, sessionIsActive: sessionIsActive)
                        .padding(.top, listening.iPhone == nil || tightWide ? 0 : 14)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    /// The leading session's player, for the wider layouts.
    private func widePanel(_ wide: WidePlayer, footer: AnyView? = nil) -> some View {
        Group {
            if phoneLeads, let panel = phonePanel, let phoneAttributes {
                NowPlayingPanel(attributes: phoneAttributes, mode: .live, songActions: phoneSongActions, links: phoneLinks, phone: panel,
                                wide: wide, labelAccessory: wideLabelAccessory, footer: footer)
            } else {
                NowPlayingPanel(attributes: attributes, mode: isLive ? .live : .lastKnown, songActions: songActions, links: macLinks,
                                showUpNext: { showsUpNext = true },
                                attentionCard: cardInPanel ? AnyView(connectionCard) : nil,
                                liveWording: liveWording, wide: wide, labelAccessory: wideLabelAccessory,
                                footer: footer)
            }
        }
        .transition(.opacity)
    }

    /// An iPhone on its side: Add to Library, Continue, and Up Next under the
    /// Mac's song or Open in Apple Music under this iPhone's, in one centred
    /// row of small glass buttons.
    /// The row's buttons are one height and sit on its floor: 36 points to
    /// the eye, as Full Screen's arrows, in 44 to the finger. Up Next stays
    /// in Full Screen so the row stays balanced (14 December 2026, from
    /// review on an iPhone).
    private var landscapeFloor: some View {
        let height: CGFloat = 36
        return HStack(alignment: .bottom, spacing: 10) {
            landscapeLibraryButton(diameter: height)
            if phoneLeads || isLive || macAway == .asleep {
                // Given the row's room, not its own: it picks words that fit.
                continueArea
                    .environment(\.continueButtonHeight, height)
            }
            if !phoneLeads, isLive {
                RoundGlassButton(symbol: "list.bullet", label: "Up Next", diameter: height) { showsUpNext = true }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Add to Library for the leading song, in a glass circle like its neighbours.
    @ViewBuilder private func landscapeLibraryButton(diameter: CGFloat) -> some View {
        let actions = phoneLeads ? phoneSongActions : songActions
        if let trackID = phoneLeads ? phoneAttributes?.track?.id : (isLive ? attributes?.track?.id : nil) {
            LibraryButton(state: actions.libraryControl(for: trackID), action: {
                Task { await actions.addToLibrary(expecting: trackID) }
            }, circle: diameter)
        }
    }

    /// The end of the label's row: where there's no room for its row, or in
    /// Full Screen, the other device's session as a small button; Full
    /// Screen; and Settings, outside Full Screen, wherever there's no title
    /// row to hold it (side by side). Their 44-point touch areas meet: what
    /// shows is 36 points tall, so 12 apart.
    private var wideAccessories: some View {
        HStack(spacing: 4) {
            if tightWide || displayMode {
                if phoneLeads, let mac = listening.mac {
                    SessionChip(session: mac, artwork: model.artwork, symbol: "laptopcomputer") { showsMacSession = true }
                } else if !phoneLeads, let iPhone = listening.iPhone {
                    SessionChip(session: iPhone, artwork: phoneArtwork, symbol: ThisDevice.symbol) { showsPhoneSession = true }
                }
            }
            fullScreenButton
            if layout != .expanded(stacked: true), !displayMode {
                StatusSettingsCapsule(connection: connection, isDemo: isDemoLayout) { showsSettings = true }
                    .fixedSize()
            }
        }
    }

    /// What goes beside the song's label. On an iPhone on its side, only
    /// Full Screen's arrows, and only to bring the artwork back, or where
    /// there's no artwork to tap (it's off in Settings): Settings and the
    /// other session are upright (14 December 2026, from review).
    private var wideLabelAccessory: AnyView? {
        guard isLandscape else { return AnyView(wideAccessories) }
        guard displayMode || !landscapeArtwork else { return nil }
        return AnyView(fullScreenButton)
    }

    private var fullScreenButton: some View {
        // On its side, the height of the row below (14 December 2026).
        RoundGlassButton(symbol: displayMode ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                         label: displayMode ? "Exit Full Screen" : "Full Screen") {
            lastTouch = Date()
            displayMode.toggle()
        }
    }

    // MARK: Layout

    /// The session that doesn't lead, below Continue, playing or paused: its
    /// player opens from here (14 December 2026, from review).
    @ViewBuilder private var otherSession: some View {
        if phoneLeads, let mac = listening.mac {
            MacSessionRow(session: mac, artwork: model.artwork, connection: connection,
                          sameSongPosition: macSameSongPosition) { showsMacSession = true }
                .transition(.arrive)
        } else if !phoneLeads, let iPhone = listening.iPhone {
            PhoneSessionRow(session: iPhone, artwork: phoneArtwork, sameSongPosition: phoneSameSongPosition) { showsPhoneSession = true }
                .transition(.arrive)
        }
    }

    /// Where this iPhone's song is, while the Mac has the same song (after a
    /// hand-over): its row needn't name the song again.
    private var phoneSameSongPosition: TimeInterval? {
        guard let mac = listening.mac, let iPhone = listening.iPhone, iPhone.track.isSameSong(as: mac.track) else { return nil }
        return phoneAttributes?.elapsedTime
    }

    /// This iPhone's player in its sheet: its Play noted, as the Mac's is.
    private var phoneSheetPanel: PhonePanel? {
        guard let panel = phonePanel else { return nil }
        return PhonePanel(artwork: panel.artwork, label: panel.label, seek: panel.seek,
                          transport: { kind in
                              if kind == .play { phoneSheetPlayedAt = Date() }
                              panel.transport(kind)
                          })
    }

    /// Where the Mac's song is, while this iPhone has the same song (after
    /// a hand-over): the Mac's row needn't name the song again.
    private var macSameSongPosition: TimeInterval? {
        guard let mac = listening.mac, let iPhone = listening.iPhone, mac.track.isSameSong(as: iPhone.track),
              let attributes else { return nil }
        return attributes.elapsedTime
    }

    /// Continue Listening for the song that leads.
    private var continueArea: some View { continueArea(for: nil) }

    /// Whether Home shows it: under this iPhone's song always; under the
    /// Mac's while it can be asked, or asleep, when its last song can still
    /// continue here (review §11). Under the last song of a Mac that's
    /// closed or out of reach, Open in Apple Music alone (19 December 2026).
    private var showsContinueArea: Bool {
        phoneLeads || isLive || macAway == .asleep || listening.mac != nil
    }

    /// Continue Listening for `device`'s song, or the one that leads: one
    /// runner for both, so only one hand-over runs at a time.
    private func continueArea(for device: ListeningDevice?) -> some View {
        ContinueListeningArea(runner: runner, listening: listening, device: device, macIsLive: isLive, macAwayReason: macAwayReason,
                              macAway: macAway, status: continueListening, allowAppleMusic: allowAppleMusic,
                              setUp: { onboarding.resume(.continueMusic, model) },
                              openInMusic: { device in
                                  // The song of the session the button is under, as its title's link.
                                  await (device == .mac ? macLinks : phoneLinks).openInAppleMusic(with: openURL)
                              },
                              reconnect: MacAwayWords(connection)?.canReconnect == true ? { Task { await model.reconnect() } } : nil)
    }

    /// Why the Mac said it went, while it's away.
    private var macAway: MacAway? {
        if case .macOffline(_, let away) = connection { return away ?? .lost }
        return nil
    }

    private var liveWording: MacSessionWording {
        MacSessionWording.assess(connection: connection, macReportsSong: model.macTrack != nil,
                                 isPlaying: attributes?.isPlaying == true)
    }

    /// Why Continue on Mac waits, under this iPhone's song.
    private var macAwayReason: String? {
        switch connection {
        case .connected: nil
        case .macOffline(_, away: .asleep): "Your Mac is asleep."
        case .macOffline(_, away: .quit): "Second Chair isn’t open on your Mac."
        case .macOffline: "Your Mac isn’t available right now."
        case .connecting, .reconnecting: "Connecting to your Mac…"
        case .disconnected, .failed: "Not connected to your Mac."
        }
    }

    private var connectionCard: some View {
        ConnectionCard(macName: model.pairedMac?.name ?? "Your Mac", connection: connection, isDemo: isDemoLayout, isOnHome: true) {
            Task { await model.reconnect() }
        }
    }

    /// The card shows only when the connection needs explaining: the Mac
    /// asleep or unavailable, Second Chair quit on it, not connected or
    /// can't connect. Connecting and reconnecting show in the capsule
    /// alone. The demo keeps its card, which says it's a simulated Mac.
    private var showsCard: Bool { isDemoLayout || !isLive }

    /// Below the Mac's last song, where the remote was, so the song stays
    /// where it is; at the top when there's no song.
    private var cardInPanel: Bool { showsCard && !isDemoLayout && attributes?.track != nil }
    /// While this iPhone leads, the card goes with the Mac's player, in its
    /// sheet, or on the floor when the Mac has no song.
    private var cardAtTop: Bool { showsCard && !cardInPanel && !phoneLeads }

    /// The player shows its controls, which is what the wider layouts are for.
    private var showsControls: Bool { phoneLeads ? phoneAttributes != nil : attributes?.track != nil && isLive }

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

    /// Dark over the song's artwork, as Apple Music's player is; otherwise
    /// the system's. The Up Next sheet takes it too.
    private var homeScheme: ColorScheme {
        backgroundArtwork != nil && HomeBackground.style != .none ? .dark : colorScheme
    }

    /// The leading session's cover, in full colour: never greyed, whichever
    /// device has it (14 December 2026; until then the Mac's cover went grey
    /// while the iPhone played).
    private var backgroundArtwork: CGImage? {
        switch listening.primary {
        case .mac?: attributes?.track != nil ? model.artwork : nil
        case .iPhone?: phoneArtwork
        case nil: nil
        }
    }

    /// This iPhone's cover. The Mac's song, as just after Continue on
    /// iPhone, has its cover here already.
    private var phoneArtwork: CGImage? {
        guard let iPhone = listening.iPhone else { return nil }
        if let artwork = phone.artwork, phone.artworkKey == iPhone.track.key { return artwork }
        if let mac = listening.mac, iPhone.track.isSameSong(as: mac.track) { return model.artwork }
        return nil
    }

    /// This iPhone's song for the player, as the Mac's state is.
    private var phoneAttributes: MacPlaybackAttributes? {
        guard let session = listening.iPhone else { return nil }
        // The Mac's position, when it has the same song: where a hand-over
        // picks it up, until Apple Music here has been read.
        let movedAt = listening.mac?.track.isSameSong(as: session.track) == true ? attributes?.elapsed(at: Date()) : nil
        return PhonePlayback.attributes(for: session, read: phone.nowPlaying, readAt: phone.readAt, movedAt: movedAt)
    }

    private var phonePanel: PhonePanel? {
        guard let session = listening.iPhone else { return nil }
        return PhonePanel(artwork: phoneArtwork, label: session.label,
                          seek: { phone.seek(to: $0) }, transport: { phone.control($0) })
    }

    // MARK: Apple Music links (18 December 2026)

    /// The leading session's links and song, for the wide artwork.
    private var leadingLinks: SongLinks { phoneLeads ? phoneLinks : macLinks }
    private var leadingTrackID: String? { phoneLeads ? phoneAttributes?.track?.id : attributes?.track?.id }

    /// The Mac's song's links: where it plays from is the Mac's playlist,
    /// when the Mac's Up Next is for this song.
    private func followMacLinks() async {
        let track = model.macTrack
        let place = model.macUpNext.flatMap { $0.trackID == track?.id ? $0.playlistPlace : nil }
        await macLinks.follow(track, searched: track?.catalogID == nil ? songActions.foundSong(for: track?.id) : nil,
                              context: place.map(SongLinks.Context.macPlaylist), phone: nil)
    }

    /// This iPhone's song's links: where it plays from is the playlist
    /// Continue on iPhone last started here, while Music's queue is still it.
    private func followPhoneLinks() async {
        let track = phoneTrack
        await phoneLinks.follow(track, searched: track?.catalogID == nil ? phoneSongActions.foundSong(for: track?.id) : nil,
                                context: HandoverMemory.appGroup.loadPlaylist().map(SongLinks.Context.phoneRemembered),
                                phone: phone.player)
    }

    /// This iPhone's song for Add to Library: its Apple Music ID is the
    /// one Music plays.
    private var phoneTrack: TrackMetadata? {
        guard phoneLeads || showsPhoneSession || phoneInFront, let track = listening.iPhone?.track else { return nil }
        return TrackMetadata(id: track.key, title: track.title, artist: track.artist, album: track.album,
                             duration: track.duration ?? 0, catalogID: track.catalogID)
    }

    private var connection: ConnectionState {
        #if DEBUG
        if let cycledConnection { return cycledConnection }
        if let state = HomeScreenshot.connection { return state }
        #endif
        // Nothing in the app disconnects on purpose: with a paired Mac, this
        // is the moment before the app connects. Shown as connecting, unless
        // it lasts.
        if launching, model.connection == .disconnected, model.pairedMac != nil { return .connecting }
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
        case .connected: true
        case .connecting, .reconnecting: settledLive
        }
    }

    private var homeAnimation: Animation { .home(reduceMotion: reduceMotion) }

    // MARK: Listening (14 December 2026)

    /// The primary kept for a tie. Staged screenshots start without one,
    /// whatever the simulator's real widgets last saved.
    private static var savedPrimary: ListeningDevice? {
        #if DEBUG
        if ScreenshotMode.stagesPhone { return nil }
        #endif
        return ListeningPrimary.load()
    }

    /// Both sessions, and which leads.
    private var listening: ListeningState {
        composition.state(previous: lastPrimary)
    }

    private var phoneLeads: Bool { listening.primary == .iPhone }

    /// Which leads, once both sessions are known: the one kept for a tie.
    private var decidedPrimary: ListeningDevice? {
        SessionComposition.decided(listening)
    }

    /// Apple Music here can be read, so its song would show on Home.
    private var phoneIsReadable: Bool {
        #if DEBUG
        // The simulator can't grant Apple Music: screenshots show it allowed.
        if ScreenshotMode.isOn { return true }
        #endif
        return appleMusicAccess == .allowed
    }

    /// Home's sessions from the Mac's state, Apple Music here and a
    /// hand-over that has just landed (`SessionComposition`, 14 December 2026).
    private var composition: SessionComposition {
        SessionComposition(mac: macReading, phone: isDemoLayout ? nil : phone.session, phoneSteadyAt: phone.steadyAt,
                           phoneActivity: phone.activity, assumption: HandoffMoment.shared.assumption,
                           waitingForMac: launching && model.pairedMac != nil && model.attributes == nil, now: Date())
    }

    /// The Mac's song as the listening state sees it.
    private var macReading: SessionComposition.Mac? {
        guard let attributes, let track = attributes.track else { return nil }
        let freshness: DeviceFreshness = if isLive {
            .live
        } else if case .macOffline(_, let away) = connection {
            .unavailable(away)
        } else {
            .stale
        }
        return SessionComposition.Mac(track: ListeningTrack(title: track.title, artist: track.artist, album: track.album,
                                                            catalogID: model.macTrack?.catalogID,
                                                            duration: track.duration > 0 ? track.duration : nil),
                                      isPlaying: attributes.isPlaying, revision: attributes.revision, freshness: freshness,
                                      activity: model.macActivity)
    }

    private var macSession: DeviceSession? { composition.macSession }
    private var phoneSession: DeviceSession? { composition.phoneSession }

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
            _ = await phone.player.requestAccess()
            appleMusicAccess = phone.player.access
            canPlayCatalog = await phone.player.canPlayCatalog()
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
               text: "You’re trying a simulated Mac. Its songs are invented, and nothing plays aloud. Tap Show on Lock Screen, then lock your \(ThisDevice.name == "iPhone" ? "iPhone or stand it on a charger for StandBy" : ThisDevice.name).",
               button: "Leave Demo") { Task { await model.leaveDemo() } }
    }

    /// Until the player has shown once: the first run, from where it stopped.
    private var finishSetupBanner: some View {
        Notice(symbol: "checklist", title: "Finish setting up",
               text: "Play something on \(model.pairedMac?.name ?? "your Mac"). Your music shows up here and on your Lock Screen once it’s playing.",
               button: "Continue") { onboarding.resume(.play, model) }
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
/// A long press offers Hide Now Playing, which Settings has too.
///
/// No "showing" status anywhere: iOS's `isSystemPrimary` read false while
/// Second Chair was on the Lock Screen (8 and 17 November 2026).
private struct ShowOnLockScreenButton: View {
    @Environment(AppModel.self) private var model
    let enabled: Bool
    let sessionIsActive: Bool

    var body: some View {
        Menu {
            // Hiding is undone by Restore, so it isn't drawn as destructive
            // (21 December 2026, with Settings).
            Button("Hide Now Playing", systemImage: "eye.slash") {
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
/// `-screenshotHome offline|asleep|quit|lost|disconnected|failed|connecting|reconnecting|nothing|notSetUp|access`:
/// Home in a state the simulated Mac can't reach by itself, for screenshots.
@MainActor
enum HomeScreenshot {
    static var state: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-screenshotHome"), arguments.count > at + 1 else { return nil }
        return arguments[at + 1]
    }

    /// `<state>-nothing` (`asleep-nothing`): that state, with no song on the Mac.
    static var connection: ConnectionState? {
        switch state.map({ $0.replacingOccurrences(of: "-nothing", with: "") }) {
        case "offline": .macOffline(macName: "MacBook Pro")
        case "asleep": .macOffline(macName: "MacBook Pro", away: .asleep)
        case "disconnected": .disconnected
        case "reconnecting": .reconnecting
        case "connecting": .connecting
        case "quit": .macOffline(macName: "MacBook Pro", away: .quit)
        case "lost": .macOffline(macName: "MacBook Pro", away: .lost)
        case "failed": .failed("This iPhone isn’t paired with a Mac.")
        default: nil
        }
    }

    static var nothingPlaying: Bool { state == "nothing" || state?.hasSuffix("-nothing") == true }

    /// `-screenshotUpNextState loading|unavailable|empty|repeatOne`: Home's
    /// Up Next row in a state the demo Mac doesn't reach by itself.
    static var upNextState: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-screenshotUpNextState"), arguments.count > at + 1 else { return nil }
        return arguments[at + 1]
    }

    /// `-screenshotLibrary [STATE]`: the + beside the song in that state
    /// (`SongActions.showDemo`); `available` when no state follows.
    static var library: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-screenshotLibrary") else { return nil }
        guard arguments.indices.contains(at + 1), !arguments[at + 1].hasPrefix("-") else { return "available" }
        return arguments[at + 1]
    }

    /// `-screenshotLinks [playlist|album|search|elsewhere|none]`: the song's links
    /// into Apple Music for the demo's songs (`SongLinks.showDemo`); a tap
    /// says what it would open instead of opening it. `album` when no mode follows.
    static var links: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let at = arguments.firstIndex(of: "-screenshotLinks") else { return nil }
        guard arguments.indices.contains(at + 1), !arguments[at + 1].hasPrefix("-") else { return "album" }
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
    /// Greyed and darker. Unused since 14 December 2026 (adaptive
    /// listening): the background is always the leading session's own.
    var muted = false

    /// `-homeBackground artwork|colour|none` in development builds; artwork by default.
    static var style: Style {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-homeBackground"), arguments.count > at + 1,
           let style = Style(rawValue: arguments[at + 1]) { return style }
        #endif
        return .artwork
    }

    /// How dark the veil over the blurred artwork is: 0.35, or 0.5 greyed,
    /// and darker for a pale cover, until secondary text reads at 4.5:1 (4.7 by this estimate, which runs a little light at the foot)
    /// over its lightest part below the title band (8 December 2026: with
    /// Continue Listening on the floor, its line sat at 2.8:1 over a pale
    /// cover's lower half; Up Next's artist at 3.2:1). Dark covers are
    /// unchanged.
    static func veil(over artwork: CGImage, muted: Bool) -> Double {
        let base = muted ? 0.5 : 0.35
        if let last = lastVeil, last.artwork === artwork, last.muted == muted { return last.veil }
        var veil = base
        if let lightest = lightestRegion(of: artwork, muted: muted) {
            while veil < 0.7, secondaryContrast(over: lightest.map { $0 * (1 - veil) }) < 4.7 { veil += 0.01 }
        }
        lastVeil = (artwork, muted, veil)
        return veil
    }

    @MainActor private static var lastVeil: (artwork: CGImage, muted: Bool, veil: Double)?

    /// The lightest of six regions of what shows below the title band: the
    /// cover's middle half across (the screen crops a square cover to its
    /// middle) and its lower 65%, as Home draws it before the veil.
    private static func lightestRegion(of image: CGImage, muted: Bool) -> [Double]? {
        let size = 16
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        guard let context = CGContext(data: &pixels, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        var lightest: [Double]?
        // Rows from the top of the picture; the context's first row is its top.
        for (rows, columns) in [(6..<11, 4..<8), (6..<11, 8..<12), (11..<16, 4..<8), (11..<16, 8..<12), (8..<13, 6..<10), (13..<16, 6..<10)] {
            var sum = [0.0, 0.0, 0.0], count = 0.0
            for y in rows { for x in columns {
                let i = (y * size + x) * 4
                for c in 0..<3 { sum[c] += Double(pixels[i + c]) / 255 }
                count += 1
            } }
            var colour = sum.map { $0 / count }
            if muted {
                let grey = 0.2126 * colour[0] + 0.7152 * colour[1] + 0.0722 * colour[2]
                colour = [grey, grey, grey]
            }
            colour = colour.map { max(0, $0 - 0.12) }
            if lightest.map({ luminance($0) < luminance(colour) }) ?? true { lightest = colour }
        }
        return lightest
    }

    /// The system's secondary label in dark mode (235, 235, 245 at 60%) over a colour.
    private static func secondaryContrast(over background: [Double]) -> Double {
        let label = [235.0, 235, 245].map { $0 / 255 }
        let text = zip(label, background).map { 0.6 * $0 + 0.4 * $1 }
        let (a, b) = (luminance(text), luminance(background))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private static func luminance(_ rgb: [Double]) -> Double {
        let linear = rgb.map { $0 <= 0.03928 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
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
                        .overlay(Color.black.opacity(Self.veil(over: artwork, muted: muted)))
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
