import CoreGraphics
import Foundation
import Observation
import os

private let diagnosticsLog = Logger(subsystem: "com.alistairmerritt.MusicStandBy", category: "diagnostics")

public struct DiagnosticEntry: Identifiable, Sendable {
    public let id = UUID()
    public let date: Date
    public let message: String
}

@MainActor
@Observable
public final class AppModel {
    public private(set) var hasSeenIntro: Bool
    public private(set) var pairedMac: PairedMac?
    public private(set) var connection: ConnectionState = .disconnected
    public private(set) var attributes: MacPlaybackAttributes?
    /// Where the Mac can play to, from its last state. Empty when it doesn't say.
    public private(set) var outputs: [AudioOutput] = []
    /// True when the Mac's last state names the song's Apple Music catalogue ID,
    /// so Continue on iPhone can start it here.
    public private(set) var canContinueOnPhone = false
    /// Whether the Mac is connected to Music as a remote, from its newest
    /// state, with or without a session. Nil until a Mac that says has sent
    /// a state (16 November 2026).
    public private(set) var macMusicConnection: MusicConnection?
    /// The Mac app's version, from the relay (16 December 2026). Nil until
    /// it says.
    public private(set) var macAppVersion: String?
    /// A newer Mac app its own updater found, from the relay.
    public private(set) var macUpdateAvailable: String?
    /// Whether the Mac app is new enough for this build, or has an update
    /// waiting, for Settings › Mac.
    public var macCompatibility: MacCompatibility { .assess(installed: macAppVersion, available: macUpdateAvailable) }
    /// The Mac has a song, but no Apple Music catalogue ID for it: Continue
    /// on iPhone looks it up in the phone's Apple Music first (16 November
    /// 2026).
    public private(set) var macSongHasNoCatalogID = false
    public private(set) var artwork: CGImage?
    public private(set) var pushTokens = PushTokens()
    public private(set) var commandsFromSystem: [CommandRecord] = []
    public private(set) var log: [DiagnosticEntry] = []
    public private(set) var isNowPlayingEnabled: Bool
    /// Set while pairing waits for the person at the Mac to allow this phone.
    public private(set) var pairingAwaitingMac: PairedMac?
    /// True while the demo's simulated Mac stands in for a paired one.
    public private(set) var isDemo: Bool
    /// The Mac's song and whether it's playing, from its latest state, with or
    /// without a Now Playing session. The first run's "Play something" step
    /// shows it before the relay has named a session, which it does only once
    /// the Mac plays (16 November 2026).
    public private(set) var macTrack: TrackMetadata?
    public private(set) var macIsPlaying = false
    /// What Music on the Mac plays next, from its latest state, for the Up
    /// Next sheet. Nil when the Mac has no song or can't read its queue
    /// (5 December 2026).
    public private(set) var macUpNext: MacUpNext?
    /// This Mac has sent its Up Next at least once. Macs from before Up Next
    /// never do, so Home's row stops waiting for theirs.
    public private(set) var macSendsUpNext = false
    /// When the Mac's music last moved, from the Mac's own times (14
    /// December 2026, adaptive listening): for which session Home leads
    /// with, the Mac's or this iPhone's. See `DeviceActivity.mac`.
    public private(set) var macActivity: DeviceActivity?
    /// The queue's controls sent but not yet seen in the Mac's state
    /// (7 December 2026). The queue shows them done at once.
    private var pendingQueue: [PendingQueueAction] = []

    public let sessionController: any RemoteSessionControlling
    public let container: SharedContainer

    @ObservationIgnored private let transport: any PlaybackTransport
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let pairingStore: PairingStore
    @ObservationIgnored private let registrar: any PushTokenRegistrar
    @ObservationIgnored private let commandLog: CommandLog
    @ObservationIgnored private let artworkStore: ArtworkStore
    @ObservationIgnored private let policy: SessionLifecyclePolicy
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let sleep: @Sendable (TimeInterval) async throws -> Void
    @ObservationIgnored private var handledCommandIDs: Set<UUID>
    @ObservationIgnored private var commandSignal: CrossProcessSignal?
    @ObservationIgnored private var didSetUp = false
    @ObservationIgnored private(set) var latestMessage: PlaybackMessage?
    @ObservationIgnored private var assignedSessionID: String?
    @ObservationIgnored private var graceDeadline: Date?
    @ObservationIgnored private var graceTask: Task<Void, Never>?
    @ObservationIgnored private var lastRecordedActivationError: String?
    /// A tap older than this is dropped rather than replayed when the app wakes.
    @ObservationIgnored private let commandMaxAge: TimeInterval = 30

    /// True while `start()` is draining the transport's events.
    @ObservationIgnored public private(set) var isConsumingEvents = false

    public init(
        transport: any PlaybackTransport,
        sessionController: any RemoteSessionControlling,
        container: SharedContainer,
        defaults: UserDefaults,
        registrar: any PushTokenRegistrar,
        policy: SessionLifecyclePolicy = SessionLifecyclePolicy(),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.transport = transport
        self.sessionController = sessionController
        self.container = container
        self.defaults = defaults
        self.registrar = registrar
        self.policy = policy
        self.now = now
        self.sleep = sleep
        pairingStore = PairingStore(defaults: defaults)
        commandLog = CommandLog(container: container)
        artworkStore = ArtworkStore(container: container)
        hasSeenIntro = defaults.bool(forKey: "hasSeenIntro")
        isDemo = (transport as? any DemoSwitching)?.isInDemo ?? false
        isNowPlayingEnabled = defaults.bool(forKey: "nowPlayingEnabled")
        pairedMac = pairingStore.pairedMac
        // Read into a local: @Observable makes commandsFromSystem computed, so it
        // can't be read until every stored property is initialised.
        let existingCommands = commandLog.all()
        commandsFromSystem = existingCommands
        handledCommandIDs = Set(existingCommands.map(\.id))
        pushTokens = registrar.current()
        // What the app and the Now Playing extension last worked out, so a
        // relaunch keeps it. The demo's invented Mac starts afresh.
        if !isDemo { macActivity = WidgetSnapshot.load()?.activity }
    }

    /// Drains the transport until cancelled. Safe to call again afterwards: each
    /// run takes a fresh stream, which begins with the transport's current state.
    public func start() async {
        // Followed already, perhaps by an action that ends in a moment: this
        // takes over then, or the open app would hear nothing more.
        while isConsumingEvents {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        isConsumingEvents = true
        defer { isConsumingEvents = false }
        setUpOnce()
        let events = await transport.subscribe()
        if pairedMac != nil { await transport.connect() }
        for await event in events {
            await handle(event)
        }
    }

    private func setUpOnce() {
        guard !didSetUp else { return }
        didSetUp = true
        commandSignal = CrossProcessSignal(name: AppGroup.commandSignal) { [weak self] in
            Task { @MainActor in await self?.processCommandsFromExtension() }
        }
        if !container.isShared {
            record("App Group unavailable: the app and extension can’t share state.")
        }
        Task { await sessionController.observePushToStartTokens(registrar: registrar) }
    }

    /// Runs whenever the scene becomes active, the only moment the system
    /// honours a request to become the primary session, and the recovery point
    /// for anything that couldn't happen in the background.
    /// What coming to the front did about the Lock Screen player, for the
    /// Lock Screen Record (23 November 2026: it said "iOS took the request"
    /// even when nothing was asked).
    public enum ForegroundOutcome: Equatable, Sendable {
        /// Asked iOS to make the Mac's player the main one; `refused` is iOS's
        /// reason when it said no.
        case requested(refused: String?)
        /// This iPhone's session leads, or Apple Music here plays and the Mac
        /// doesn't: nothing asked, so the volume buttons stay with this iPhone.
        case deferredToPhone
        /// The player is turned off (first run, or Stop Showing): nothing asked.
        case notShowing
        /// Showing is on, but there's no song or session to show yet.
        case nothingToShow
        /// Player Display is Live Activity: Now Playing isn't asked for.
        case liveActivity
    }

    @discardableResult
    public func sceneDidBecomeActive() async -> ForegroundOutcome {
        isInFront = true
        suspendsAfterMove = false
        if pairedMac != nil { await transport.connect() }
        pushTokens = registrar.current()
        await uploadTokens()
        await processCommandsFromExtension()
        if let graceDeadline, now() >= graceDeadline {
            await endSession(.connectionLost)
        }
        // While this iPhone plays and the Mac doesn't, as after Continue on
        // iPhone, the phone's music keeps the system player: asking here put
        // the Mac's paused song in Control Centre whenever Second Chair was
        // open (17 November 2026). StandBy already preferred the phone's.
        // The same while this iPhone's session leads, paused or playing: the
        // system's player owns the volume buttons, and asking for the Mac's
        // sent them to the Mac (14 December 2026).
        let deferToPhone = !asksForTheMac
        guard isNowPlayingEnabled else { return .notShowing }
        guard usesNowPlaying() else { return .liveActivity }
        if shouldShowSession, let attributes {
            await activate(with: attributes, requestingPrimary: !deferToPhone)
        } else if sessionController.isActive, !deferToPhone {
            await sessionController.requestPrimary()
        } else if !sessionController.isActive {
            return .nothingToShow
        }
        return deferToPhone ? .deferredToPhone : .requested(refused: sessionController.lastPrimaryError)
    }

    /// Whether Apple Music on this iPhone is playing. The app sets it; Second
    /// Chair then leaves the system player to the phone's music on opening
    /// while the Mac is paused (17 November 2026).
    @ObservationIgnored public var phonePlaysMusic: @MainActor () -> Bool = { false }

    /// The session Home shows first, as Home last said (`listeningLeadChanged`).
    /// Nil until Home has said, as before Home shows.
    @ObservationIgnored public private(set) var listeningLead: ListeningDevice?
    /// Between the scene's becoming active and its going to the background:
    /// the only time iOS honours a request for the system's player.
    @ObservationIgnored private var isInFront = false

    /// Whether to ask for the system's player for the Mac now
    /// (`SystemPlayerClaim`): only while the Mac's session leads.
    private var asksForTheMac: Bool {
        SystemPlayerClaim.asksForTheMac(lead: listeningLead, phonePlays: phonePlaysMusic(),
                                        macPlays: attributes?.isPlaying == true)
    }

    /// Home's first session changed (14 December 2026, from review). When
    /// the Mac's takes the lead from this iPhone's while Second Chair is in
    /// front, as after Continue on Mac, Second Chair asks for the system's
    /// player again, so the volume buttons go back to the Mac. When this
    /// iPhone's takes it, nothing is asked: iOS gives the player to Apple
    /// Music when its music starts, and has no way to hand it back.
    /// Nothing plays, pauses or moves here.
    public func listeningLeadChanged(to lead: ListeningDevice?) async {
        let previous = listeningLead
        listeningLead = lead
        guard lead == .mac, previous == .iPhone, isInFront, asksForTheMac,
              isNowPlayingEnabled, usesNowPlaying(), sessionController.isActive else { return }
        await sessionController.requestPrimary()
        record("The Mac's session leads again; asked iOS for its player")
    }

    /// Whether Player Display uses Now Playing. The app sets it; with Live
    /// Activity chosen, nothing here starts the Mac's player or asks iOS to
    /// show it (24 November 2026).
    @ObservationIgnored public var usesNowPlaying: @MainActor () -> Bool = { true }

    /// Player Display was set to Live Activity: ends this app's Now Playing
    /// session so the player goes. Showing stays on, for the Live Activity.
    public func endNowPlayingForLiveActivity() async {
        if !sessionController.isActive { await sessionController.adoptExisting() }
        await endSession(.playerDisplay)
    }

    /// Time in the background is not a lost connection. Stop reading the Mac
    /// and drop any countdown; the next foreground reads afresh and reconciles.
    public func sceneDidEnterBackground() async {
        isInFront = false
        cancelGrace()
        // One still on its way has to hear the Mac start: `moving` stops the
        // reads when it's done.
        guard movesRunning == 0 else { return suspendsAfterMove = true }
        await transport.suspend()
    }

    @ObservationIgnored private var movesRunning = 0
    /// The app was left while a hand-over was running.
    @ObservationIgnored private var suspendsAfterMove = false

    /// Goes on reading the Mac until this hand-over is done, in the
    /// background too. Left at once, the app never heard that the Mac had
    /// started, and both played (on an iPhone, 25 December 2026).
    func moving<T>(_ work: () async -> T) async -> T {
        movesRunning += 1
        let result = await work()
        movesRunning -= 1
        if movesRunning == 0, suspendsAfterMove {
            suspendsAfterMove = false
            await rest()
        }
        return result
    }

    public func finishIntro() {
        hasSeenIntro = true
        defaults.set(true, forKey: "hasSeenIntro")
    }

    public func pair(rawCode: String) async throws {
        guard let code = PairingCode(rawCode) else { throw TransportError.pairingRejected }
        defer { pairingAwaitingMac = nil }
        let mac = try await transport.pair(code: code) { [weak self] progress in
            await self?.show(progress)
        }
        pairingStore.pairedMac = mac
        pairedMac = mac
        record("Paired with \(mac.name)")
        // Showing is on from the start: the Mac's first song puts the player on
        // the Lock Screen while the app is still open, which iOS requires. There's
        // no Show in Now Playing button to miss (first run V2, 16 November 2026).
        setNowPlayingEnabled(true)
        await uploadTokens()
        await transport.connect()
    }

    private func show(_ progress: PairingProgress) {
        switch progress {
        case .waitingForApproval(let mac):
            pairingAwaitingMac = mac
            record("Waiting for \(mac.name) to allow this iPhone")
        }
    }

    /// Whether this build can offer the demo.
    public var canTryDemo: Bool { transport is any DemoSwitching }

    /// The simulated Mac, treated as paired. Only from the pairing screen:
    /// a real pairing is never set aside for it.
    public func startDemo() async {
        guard pairedMac == nil, let switcher = transport as? any DemoSwitching else { return }
        let mac = await switcher.startDemo()
        defaults.set(true, forKey: DemoMode.key)
        isDemo = true
        pairingStore.pairedMac = mac
        pairedMac = mac
        record("Started the demo")
        await transport.connect()
    }

    /// Ends the demo's Now Playing and goes back to pairing.
    public func leaveDemo() async {
        guard isDemo, let switcher = transport as? any DemoSwitching else { return }
        await unpair()
        await switcher.endDemo()
        defaults.set(false, forKey: DemoMode.key)
        isDemo = false
        record("Left the demo")
    }

    public func reconnect() async {
        record("Reconnecting")
        await transport.reconnect()
    }

    public func unpair() async {
        await endSession(.unpaired)
        await transport.unpair()
        forgetPairing()
        record("Unpaired")
    }

    private func forgetPairing() {
        pairingStore.pairedMac = nil
        pairedMac = nil
        attributes = nil
        artwork = nil
        latestMessage = nil
        macTrack = nil
        macIsPlaying = false
        macUpNext = nil
        macSendsUpNext = false
        pendingQueue = []
        assignedSessionID = nil
        macMusicConnection = nil
        macAppVersion = nil
        macUpdateAvailable = nil
        macSongHasNoCatalogID = false
        setNowPlayingEnabled(false)
    }

    /// Show in Now Playing, and the reminder's tap. Turns showing on even
    /// before the Mac's state has arrived: the next state then activates it.
    public func activateNowPlaying() async {
        setNowPlayingEnabled(true)
        // Live Activity: showing on is all; the app asks the relay for the card.
        guard usesNowPlaying() else { return }
        guard let attributes, attributes.track != nil else { return }
        await sessionController.activate(with: attributes)
        if let error = sessionController.lastError {
            record("Now Playing failed: \(error)")
        } else {
            record("Now Playing session active. Primary: \(sessionController.isSystemPrimary)")
        }
    }

    /// `activateNowPlaying` from a Shortcuts action that runs in the background,
    /// where nothing has the event loop running: listens for the Mac's state
    /// until it has a song, then shows the player. False when no song arrived
    /// within `timeout`, so the caller can open the app instead.
    ///
    /// On 19 November 2026, with the phone locked and the player dismissed, this
    /// showed the player on the Lock Screen about 20 s after the Mac started
    /// playing, without opening the app.
    public func activateNowPlaying(waitingForTheMacFor timeout: Duration) async -> Bool {
        // Already followed when the app is open; then this only waits its turn.
        let listening = Task { await start() }
        defer { listening.cancel() }
        await wake()
        defer { Task { await rest() } }
        let step = Duration.milliseconds(50)
        var waited = Duration.zero
        while attributes?.track == nil, waited < timeout {
            try? await Task.sleep(for: step)
            waited += step
        }
        guard attributes?.track != nil else { return false }
        await activateNowPlaying()
        return true
    }

    /// iOS refused to make the player the system's own the last time it was
    /// asked: error 5 for a request from the background while another player
    /// (Apple Music) holds the Lock Screen, seen on 21 November 2026. Only an
    /// app on screen can then take it.
    public var primaryWasRefused: Bool { sessionController.lastPrimaryError != nil }

    public func stopNowPlaying() async {
        setNowPlayingEnabled(false)
        // A session from an earlier run that this one hasn't picked up yet,
        // as when a Shortcuts action stops showing without opening the app.
        if !sessionController.isActive { await sessionController.adoptExisting() }
        await endSession(.userStopped)
    }

    /// Answers why it didn't happen, for an alert, when the person should know.
    @discardableResult
    public func send(_ kind: CommandKind) async -> TransportFailure? {
        let before = attributes?.revision
        guard let error = await send(RemoteCommand(kind: kind, issuedAt: now())) else { return nil }
        // The relay waits 1.2 s for the Mac's answer, and Music can take
        // longer: a Mac that did it says so in its next state.
        if case TransportError.macUnreachable = error { try? await sleep(Self.lateAnswer) }
        guard attributes?.revision == before else { return nil }
        return TransportFailure(kind, error: error, mac: nil)
    }

    /// Jump to `seconds` into the current track on the Mac.
    public func seek(to seconds: TimeInterval) async {
        await send(.seek(to: seconds, issuedAt: now()))
    }

    /// Set Music's own output volume on the Mac, 0 to 1.
    public func setVolume(_ level: Double) async {
        await send(.setVolume(level, issuedAt: now()))
    }

    /// Play to this output alone. `id` is an `AudioOutput.id` from `outputs`.
    public func selectOutput(_ id: String) async {
        await send(.selectOutput(id, issuedAt: now()))
    }

    /// Continue on iPhone, from the Mac's live state. See `Handover`.
    /// `arrived` runs the moment the music starts here, before the rest of
    /// the hand-over finishes.
    public func continueOnPhone(with player: any PhoneMusicPlaying, timeout: TimeInterval = 10,
                                within: TimeInterval? = nil,
                                from source: HandoverSource = .app,
                                expecting expected: ListeningTrack? = nil,
                                arrived: (@MainActor () -> Void)? = nil) async -> ContinueOutcome {
        await moving {
            await handover.continueOnPhone(with: player, timeout: timeout, within: within, from: source,
                                           expecting: expected, arrived: arrived)
        }
    }

    /// How many songs ahead in the Mac's queue this catalogue ID is: 0 for
    /// the Mac's current song, 1 for the first of its Up Next. Nil when the
    /// Mac's last state doesn't have it.
    public func macQueuePosition(of catalogID: String?) -> Int? {
        handover.macQueuePosition(of: catalogID)
    }

    /// Continue on Mac, from the Mac's live state. See `Handover`.
    /// `arrived` runs the moment the Mac is seen playing, before the rest of
    /// the hand-over finishes.
    /// `askLibrary` shows the question about adding a playlist or album to
    /// the library (`LibraryChoice.swift`).
    public func sendBackToMac(with player: any PhoneMusicPlaying, timeout: TimeInterval = 10,
                              from source: HandoverSource = .app,
                              expecting expected: ListeningTrack? = nil,
                              askLibrary: LibraryAsker? = nil,
                              arrived: (@MainActor () -> Void)? = nil) async -> SendBackOutcome {
        await moving {
            await handover.sendBackToMac(with: player, timeout: timeout, from: source, expecting: expected,
                                         askLibrary: askLibrary, arrived: arrived)
        }
    }

    /// One hand-over at a time: the app's, unless a test gives its own.
    @ObservationIgnored public var handoverGate: HandoverGate = .shared

    /// The handover steps, reading the Mac through this model's transport.
    private var handover: Handover {
        var handover = Handover(
            latest: { [weak self] in self?.latestMessage },
            refresh: { [transport] in await transport.refreshState() },
            send: { [transport] in try await transport.send($0) },
            record: { [weak self] in self?.record($0) },
            now: now,
            sleep: sleep,
            memory: .defaults(defaults)
        )
        handover.gate = handoverGate
        handover.macID = { [weak self] in self?.pairedMac?.id }
        handover.macAway = { [weak self] in
            guard case .macOffline(_, let away) = self?.connection else { return nil }
            return away ?? .lost
        }
        return handover
    }

    @discardableResult
    public func send(_ command: RemoteCommand) async -> (any Error)? {
        let name = command.kind.rawValue
        do {
            let ack = try await transport.send(command)
            if ack.accepted {
                record("Sent \(name); acknowledged at revision \(ack.revision)")
                return nil
            }
            record("Command \(name) refused: \(ack.error?.code.rawValue ?? "no reason given")")
            return ack.error.map { TransportError.commandRejected($0.code) }
        } catch {
            record("Command \(name) failed: \(error.localizedDescription)")
            return error
        }
    }

    // MARK: The queue's controls (7 December 2026)

    /// What the queue shows: the Mac's Up Next, with the queue's controls
    /// that the Mac's state doesn't show yet already done.
    public var queueUpNext: MacUpNext? {
        guard let macUpNext else { return nil }
        return pendingQueue.reduce(macUpNext) { $1.applied(to: $0) }
    }

    /// The song a tap in the queue starts: the queue shows it playing until
    /// the Mac's state names its new song.
    public var queueSongStarting: QueuedTrack? {
        for pending in pendingQueue.reversed() {
            if case .play(let row) = pending.action, pending.trackID == macUpNext?.trackID { return row.song }
        }
        return nil
    }

    /// How long the queue shows an action as done without the Mac's state
    /// agreeing: the app reads the Mac's state 0.7 s after the Mac
    /// acknowledges, then every 5 s.
    static let queueHold: TimeInterval = 8
    static let lateAnswer: TimeInterval = 2

    /// Sends one of the queue's controls to the Mac, showing it done at
    /// once. Nil when the Mac took it; otherwise why not, for an alert, and
    /// the queue shows the Mac's state again.
    public func perform(_ action: QueueAction) async -> QueueFailure? {
        guard let upNext = macUpNext, upNext.takesCommands else { return nil }
        let command = action.command(issuedAt: now())
        let name = command.kind.rawValue
        pendingQueue.removeAll { $0.isReplaced(by: action) }
        pendingQueue.append(PendingQueueAction(action: action, commandID: command.id, trackID: upNext.trackID,
                                               songsBefore: upNext.songs, until: now().addingTimeInterval(Self.queueHold)))
        do {
            let ack = try await transport.send(command)
            guard ack.accepted else {
                pendingQueue.removeAll { $0.commandID == command.id }
                record("Command \(name) refused: \(ack.error?.code.rawValue ?? "no reason given")")
                return QueueFailure(action, code: ack.error?.code)
            }
            record("Sent \(name); acknowledged at revision \(ack.revision)")
            if let index = pendingQueue.firstIndex(where: { $0.commandID == command.id }) {
                pendingQueue[index].until = now().addingTimeInterval(Self.queueHold)
            }
            Task { [weak self, sleep] in
                try? await sleep(Self.queueHold)
                self?.dropExpiredQueueActions()
            }
            return nil
        } catch {
            pendingQueue.removeAll { $0.commandID == command.id }
            record("Command \(name) failed: \(error.localizedDescription)")
            return QueueFailure(action, error: error)
        }
    }

    private func dropExpiredQueueActions() {
        let date = now()
        if pendingQueue.contains(where: { $0.until <= date }) { pendingQueue.removeAll { $0.until <= date } }
    }

    public func refreshDiagnostics() {
        pushTokens = registrar.current()
        commandsFromSystem = commandLog.all()
    }

    private func setNowPlayingEnabled(_ enabled: Bool) {
        isNowPlayingEnabled = enabled
        defaults.set(enabled, forKey: "nowPlayingEnabled")
    }

    private func handle(_ event: TransportEvent) async {
        switch event {
        case .connection(let state):
            await apply(connection: state)
        case .playback(let message):
            await apply(playback: message)
        case .macApp(let version, let update):
            macAppVersion = version
            macUpdateAvailable = update
        case .sessionAssigned(let id):
            if id != assignedSessionID {
                if sessionController.isActive, sessionController.sessionID != id {
                    await endSession(.replaced)
                }
                assignedSessionID = id
                // The relay's new session, at once: otherwise the attributes kept the
                // old ID until the Mac's next change, and Player Display, switching
                // back from Live Activity, waited for it in vain (24 November 2026).
                if var current = attributes, current.id != id {
                    current.id = id
                    attributes = current
                }
            }
        case .sessionEnded(let reason):
            await endSession(reason)
            assignedSessionID = nil
            attributes = nil
            artwork = nil
            canContinueOnPhone = false
            if reason == .pairingRevoked {
                forgetPairing()
                record("The pairing was revoked. Pair with your Mac again.")
            }
        }
    }

    private func apply(connection next: ConnectionState) async {
        let previous = connection
        connection = next
        // So the widgets can say the Mac is asleep, not that it's playing.
        if !isDemo, next != previous { WidgetSnapshot.markConnection(next) }
        switch policy.decision(from: previous, to: next) {
        case .keep: break
        case .startGrace: startGrace()
        case .cancelGrace: cancelGrace()
        case .end(let reason): await endSession(reason)
        }
    }

    /// Whether the Mac is connected, as far as this connection says.
    static func macConnected(_ connection: ConnectionState) -> Bool? {
        switch connection {
        case .connected: true
        case .macOffline: false
        default: nil
        }
    }

    private func apply(playback message: PlaybackMessage) async {
        guard let mac = pairedMac else { return }
        if let latestMessage, !latestMessage.isSuperseded(by: message) {
            record("Ignored stale revision \(message.revision)")
            return
        }
        // Continue Listening works from the Mac's state with or without a
        // Now Playing session: before the session check below. With it after,
        // Continue on iPhone never appeared while the player wasn't showing,
        // though the status said Ready (16 November 2026).
        // Up Next re-sent at the same revision (a Mac after 0.3.13) changes
        // nothing else: only the Up Next sheet hears of it, not the Lock
        // Screen, the widget or the session (review, 5 December 2026).
        if let previous = latestMessage, previous.revision == message.revision,
           Self.queueRead(of: previous) != Self.queueRead(of: message),
           Self.sameExceptUpNext(previous, message) {
            latestMessage = message
            updateUpNext(from: message)
            if !isDemo { WidgetSnapshot.publishUpNext(from: message) }
            return
        }
        latestMessage = message
        macTrack = message.track
        macIsPlaying = message.state == .playing
        notePause(playing: macIsPlaying)
        macActivity = DeviceActivity.mac(after: macActivity, playing: macIsPlaying,
                                         trackKey: WidgetSnapshot.activityKey(title: message.track?.title, artist: message.track?.artist),
                                         position: message.elapsedTime, capturedAt: message.capturedAt)
        updateUpNext(from: message)
        macMusicConnection = message.musicConnection
        outputs = message.outputs ?? []
        // Any song: one the Mac has no catalogue ID for is looked up here.
        canContinueOnPhone = message.track != nil
        macSongHasNoCatalogID = message.track != nil && message.track?.catalogID == nil
        // A relay names every session. Showing one under a made-up name would
        // leave the Lock Screen with controls the relay refuses.
        if transport.issuesSessionIDs, assignedSessionID == nil { return }
        var updated = MacPlaybackAttributes(mac: mac, message: message, sessionID: assignedSessionID)
        // Once Music stops or quits the Mac reports no track. Keep the last one,
        // paused, in the same session: iOS shows only a session the app asked
        // for while open, so ending this one would leave the next song hidden
        // until the app is opened again.
        if updated.track == nil, let previous = attributes?.track { updated.track = previous }
        let previousArtworkID = attributes?.track?.artworkReference
        attributes = updated
        // The widgets' picture, with what the app knows of the connection.
        // Not the demo's songs.
        if !isDemo { WidgetSnapshot.publish(updated, connected: Self.macConnected(connection), message: message) }
        let artworkID = updated.track?.artworkReference
        if artworkID != previousArtworkID {
            if let artworkID {
                await loadArtwork(id: artworkID)
            } else {
                artwork = nil
            }
        }
        if isNowPlayingEnabled, usesNowPlaying(), !sessionController.isActive, updated.track != nil {
            // Includes a previous activation that failed: every update retries it.
            // The system's player only while the Mac's session leads, as on
            // coming to the front (14 December 2026).
            await activate(with: updated, requestingPrimary: asksForTheMac)
        } else {
            await sessionController.publish(updated)
        }
        await askAgainAfterLongPause()
    }

    /// About 8 minutes into a pause iOS gives the system's player to Apple
    /// Music, and an update never brings it back: only asking while in front
    /// does. With Second Chair left open through the pause, as on a stand,
    /// nothing asked, and the Live Activity was ended as if the player showed
    /// (24 December 2026, seen on an iPhone).
    static let longPause: TimeInterval = 7 * 60
    @ObservationIgnored private var pausedSince: Date?
    @ObservationIgnored private var playsAfterLongPause = false

    private func notePause(playing: Bool) {
        if playing {
            if let pausedSince, now().timeIntervalSince(pausedSince) >= Self.longPause { playsAfterLongPause = true }
            pausedSince = nil
        } else {
            if pausedSince == nil { pausedSince = now() }
            playsAfterLongPause = false
        }
    }

    /// Once, when the music starts again. This iPhone's own music, playing or
    /// leading, keeps the player.
    private func askAgainAfterLongPause() async {
        guard playsAfterLongPause, isInFront, asksForTheMac, !phonePlaysMusic(),
              isNowPlayingEnabled, usesNowPlaying(), sessionController.isActive else { return }
        playsAfterLongPause = false
        await sessionController.requestPrimary()
        record("Music plays again after a long pause; asked iOS for its player")
    }

    /// Set only on a change: every poll re-applies the same state. A state
    /// sent before the Mac's queue read came back has no Up Next; the same
    /// song's last one stands until the read arrives, which the Mac sends
    /// at the same revision.
    private func updateUpNext(from message: PlaybackMessage) {
        var upNext = MacUpNext(message)
        if message.upNext != nil, !macSendsUpNext { macSendsUpNext = true }
        if upNext == nil, message.upNext == nil, message.musicConnection == .connected,
           let last = macUpNext, last.trackID == message.track?.id {
            upNext = last
        }
        if upNext != macUpNext { macUpNext = upNext }
        if pendingQueue.contains(where: { $0.isSettled(by: upNext) }) { pendingQueue.removeAll { $0.isSettled(by: upNext) } }
    }

    /// What a Mac re-sends with Up Next at the same revision: the songs, and
    /// since 7 December 2026 the queue's controls with them. None of it is on
    /// the Lock Screen.
    private struct QueueRead: Equatable {
        var upNext: [QueuedTrack]?
        var autoplayFrom: Int?
        var queueControls, canShuffle, canRepeat: Bool?

        init(_ m: PlaybackMessage) {
            (upNext, autoplayFrom, queueControls, canShuffle, canRepeat) = (m.upNext, m.autoplayFrom, m.queueControls, m.canShuffle, m.canRepeat)
        }
    }

    private static func queueRead(of message: PlaybackMessage) -> QueueRead { QueueRead(message) }

    private static func sameExceptUpNext(_ a: PlaybackMessage, _ b: PlaybackMessage) -> Bool {
        func rest(_ message: PlaybackMessage) -> PlaybackMessage {
            var m = message
            (m.upNext, m.autoplayFrom, m.queueControls, m.canShuffle, m.canRepeat) = (nil, nil, nil, nil, nil)
            return m
        }
        return rest(a) == rest(b)
    }

    /// Whether a session ought to exist given the latest facts. A connection
    /// that is merely inside its grace period still counts.
    private var shouldShowSession: Bool {
        guard isNowPlayingEnabled, attributes?.track != nil else { return false }
        switch connection {
        case .connected, .macOffline: return true
        default: return graceDeadline != nil
        }
    }

    private func activate(with attributes: MacPlaybackAttributes, requestingPrimary: Bool = true) async {
        await sessionController.activate(with: attributes, requestingPrimary: requestingPrimary)
        let error = sessionController.lastError
        if let error, error != lastRecordedActivationError {
            record("Now Playing failed: \(error)")
        }
        lastRecordedActivationError = error
    }

    /// The one place a session ends, so the tokens always go with it.
    private func endSession(_ reason: SessionEndReason) async {
        cancelGrace()
        guard sessionController.isActive else { return }
        let id = sessionController.sessionID
        await sessionController.deactivate()
        if let id {
            do {
                try await registrar.invalidate(sessionID: id)
            } catch {
                record("Couldn’t invalidate the session token: \(error.localizedDescription)")
            }
        }
        pushTokens = registrar.current()
        record("Now Playing session ended: \(reason.rawValue)")
    }

    /// Going to the background stops the reads, so what's here is from then:
    /// reads the Mac once more, for work iOS has woken the app to do.
    func wake() async {
        guard !isInFront, pairedMac != nil, attributes != nil || isConsumingEvents else { return }
        await transport.connect()
        await transport.refreshState()
        // What was read arrives by the same way as everything else, in its turn.
        try? await Task.sleep(for: .milliseconds(100))
    }

    /// The work is done, and the app isn't in front.
    func rest() async {
        guard !isInFront, movesRunning == 0 else { return }
        await transport.suspend()
    }

    private func uploadTokens() async {
        do {
            try await registrar.uploadStored()
        } catch {
            record("Couldn’t upload push tokens: \(error.localizedDescription)")
        }
    }

    private func startGrace() {
        graceDeadline = now().addingTimeInterval(policy.reconnectGrace)
        graceTask?.cancel()
        let grace = policy.reconnectGrace
        graceTask = Task { [weak self, sleep] in
            do { try await sleep(grace) } catch { return }
            await self?.graceElapsed()
        }
    }

    private func graceElapsed() async {
        guard graceDeadline != nil, !(graceTask?.isCancelled ?? true) else { return }
        await endSession(.connectionLost)
    }

    private func cancelGrace() {
        graceDeadline = nil
        graceTask?.cancel()
        graceTask = nil
    }

    private func loadArtwork(id: String) async {
        do {
            let data = try await transport.artwork(id: id)
            try? artworkStore.save(data, id: id)
            artwork = MockArtwork.decode(data)
        } catch {
            artwork = nil
            record("Artwork failed: \(error.localizedDescription)")
        }
    }

    /// Commands tapped in system UI arrive here from the extension process, when
    /// the mock route recorded them. The relay route never writes to this log.
    private func processCommandsFromExtension() async {
        commandsFromSystem = commandLog.all()
        for record in commandsFromSystem where !handledCommandIDs.contains(record.id) {
            handledCommandIDs.insert(record.id)
            guard now().timeIntervalSince(record.receivedAt) <= commandMaxAge else {
                self.record("Dropped expired \(record.kind.rawValue) from the extension")
                continue
            }
            self.record("System sent \(record.kind.rawValue) to the extension")
            await send(record.kind)
        }
    }

    private func record(_ message: String) {
        // Also to the device log, so background runs (the reminder, Shortcuts)
        // can be read over a cable, not only in Diagnostics.
        diagnosticsLog.notice("\(message, privacy: .public)")
        log.insert(DiagnosticEntry(date: now(), message: message), at: 0)
        if log.count > 100 { log.removeLast() }
    }
}
