import AppKit
import Foundation
import Observation
import os
import StandByProtocol

/// The Mac companion's engine. Watches Music, publishes `PlaybackMessage`s
/// through a `CompanionTransport`, and applies the phone's `RemoteCommand`s.
///
/// Everything that reads Music or sends frames runs through one serial chain,
/// so state frames leave in revision order. A phone command is acknowledged as
/// soon as Music takes it; the state showing its result follows, with a later
/// revision (PROTOCOL.md §5). The UI observes the published properties.
@MainActor
@Observable
public final class Companion {
    // MARK: Published state

    public private(set) var snapshot: MusicSnapshot?
    /// For the menu bar icon, and set only when it changes. The icon read
    /// `snapshot`, which is new every 2–5 s, and macOS drew it again each time:
    /// most of what the app cost at rest (24 December 2026).
    public private(set) var isAutomationDenied = false
    /// The last message produced for the relay.
    public private(set) var message: PlaybackMessage?
    /// Album art for the current track, when it has any.
    public private(set) var artwork: ProcessedArtwork?
    public private(set) var connection: ConnectionStatus = .disconnected
    /// Set by the relay's `paired` frame, cleared by `revoked`.
    public private(set) var pairedPhone: DeviceIdentity?
    /// Phones waiting for the person at the Mac to allow them.
    public private(set) var pairRequests: [PairRequest] = []
    public private(set) var lastAck: CommandAck?
    public private(set) var events: [CompanionEvent] = []
    /// True once Continue on iPhone has paused this Mac: the phone has its
    /// music, so the menu offers Continue from iPhone. False again as soon as
    /// Music plays here. Kept in the store across restarts.
    public private(set) var phoneHasMusic = false {
        didSet { if phoneHasMusic != oldValue { store.phoneHasMusic = phoneHasMusic } }
    }
    /// The last Continue from iPhone request and how far it got. Nil once
    /// Music plays here, or before the first.
    public private(set) var handBack: HandBackProgress?

    /// Whether the menu offers Continue from iPhone: after Continue on iPhone
    /// until Music plays here, and also whenever Music here is paused or
    /// stopped, since this Mac can't see what the phone plays. Music started
    /// on the phone some other way left no button (16 November 2026). Not
    /// while Music plays here, nor when it isn't running, which the phone's
    /// commands couldn't start.
    public var offersContinueFromPhone: Bool {
        guard pairedPhone != nil else { return false }
        if phoneHasMusic || handBack != nil { return true }
        switch snapshot?.state {
        case .paused?, .stopped?: return true
        default: return false
        }
    }

    // MARK: Parts

    @ObservationIgnored public let controller: MusicController
    @ObservationIgnored public let monitor: MusicMonitor
    @ObservationIgnored public let transport: any CompanionTransport
    @ObservationIgnored public let device: DeviceIdentity
    /// Wait between a command and re-reading Music. 0.4 s was verified enough.
    @ObservationIgnored public var settleDelay: Duration = .milliseconds(400)
    /// How long Continue from iPhone waits for the phone before saying it
    /// didn't answer. The relay forgets a request after 2 minutes.
    @ObservationIgnored public var handBackTimeout: Duration = .seconds(45)
    /// Shows the question about adding the phone's playlist or album to the
    /// library (28 November 2026), with Try Again in place of Add & Continue
    /// when `addFailed`, and returns the answer; nil is Cancel. Set by the
    /// app; without it the phone is told nobody can be asked.
    /// `item` names the playlist or album when the phone said which.
    @ObservationIgnored public var askLibrary: (@MainActor (_ addFailed: Bool, _ item: HandBackLibraryItem?) async -> LibraryDialogAnswer?)?
    @ObservationIgnored private var askingLibrary = false
    @ObservationIgnored private var libraryAsks = 0
    /// Questions for one click at most, should the phone's music keep
    /// moving to another playlist or album while each is open. Try Again
    /// after a failed add isn't counted: each needs the person, who can
    /// always cancel (28 November 2026).
    static let libraryAsksAtMost = 3
    /// How long after a track change Music's artwork isn't trusted. Music can
    /// report the previous track's image in that time, then none at all. Was
    /// 1.5 s; 0.75 s since 11 Nov 2026, as the previous track's image from
    /// another album is caught and read again anyway (`isStale`).
    @ObservationIgnored public var artworkSettle: TimeInterval = 0.75
    /// How soon Music is asked again after handing out the previous track's
    /// image, rather than waiting for the next poll.
    static let staleArtworkRetry: TimeInterval = 0.5
    @ObservationIgnored private var settleRead: Task<Void, Never>?
    /// Artwork the relay has from this connection, so it isn't sent twice.
    @ObservationIgnored private var uploadedArtwork: Set<String> = []
    /// How long a state waits for its artwork's upload. The phone gets about
    /// a second after each update to fetch the image, so the relay should
    /// already have it; past this the state goes anyway and the relay asks.
    static let uploadAheadLimit: Duration = .seconds(2)
    /// Called for every event as well as appending it to `events`.
    @ObservationIgnored public var onEvent: ((CompanionEvent) -> Void)?
    /// Called once when the relay refuses or revokes this Mac's credential, so
    /// the owner can register afresh and reconnect.
    @ObservationIgnored public var onCredentialsRejected: (() -> Void)?
    /// Allows every pair request without asking. For scripted local tests
    /// only (`msbctl watch --auto-approve`); the app never sets it.
    @ObservationIgnored public var autoApprovePairing = false

    @ObservationIgnored private let store: CompanionStore
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var errorHold = ReadErrorHold()
    @ObservationIgnored private var holdingErrors = false
    @ObservationIgnored private var publisher: PlaybackPublisher
    @ObservationIgnored private var artworkByTrack: [String: ArtworkEntry] = [:]
    /// The track whose artwork is being shown, and since when.
    @ObservationIgnored private var shownTrack: (id: String, album: String, albumKey: String?, since: Date)?
    /// The artwork the previous track had, to catch Music still handing it out,
    /// and to stand in for the next song from the same album.
    @ObservationIgnored private var previousArtwork: (trackID: String, album: String, albumKey: String?, artworkID: String)?
    /// After a skip Music can go on returning the previous track's image for
    /// the new one: for 0.9 s once, for a whole track another time (11 Nov
    /// 2026). An identical image from a different album is read again during
    /// this window, then taken as Music having none, so the catalogue's is used.
    static let staleArtworkWindow: TimeInterval = 4
    @ObservationIgnored private var artworkByID: [String: ProcessedArtwork] = [:]
    @ObservationIgnored private var acks: [UUID: CommandAck] = [:]
    @ObservationIgnored private var ackOrder: [UUID] = []
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var listeners: [Task<Void, Never>] = []
    @ObservationIgnored private var started = false
    /// The Mac said goodbye as it went to sleep, and reconnects only when it
    /// wakes properly. Power Nap's dark wakes don't post `didWakeNotification`,
    /// so they don't reconnect and the phone keeps saying Asleep (25 November 2026).
    @ObservationIgnored public private(set) var isAsleep = false
    @ObservationIgnored private var sleepObservers: [NSObjectProtocol] = []
    /// How long the Mac may wait for its goodbye before sleeping. macOS lets an
    /// app delay sleep while it handles `willSleepNotification` (up to 30 s).
    @ObservationIgnored var sleepGoodbyeLimit: TimeInterval = 3
    @ObservationIgnored private var eventCount = 0

    private struct ArtworkEntry {
        var artworkCount: Int
        var artwork: ProcessedArtwork?
        /// Set when extraction failed rather than finding no artwork.
        var failedAt: Date?
    }

    @ObservationIgnored private let artworkLookup: (any CatalogArtworkLookup)?
    /// Listening history and ListenBrainz (6 December 2026). Nil unless one
    /// is turned on: then nothing about listening runs at all.
    @ObservationIgnored public weak var listening: (any ListeningObserver)?
    @ObservationIgnored private var catalogArtwork: [String: CatalogEntry] = [:]
    /// Music's remote protocol, once the companion is paired with Music: the
    /// catalogue ID and Up Next. Nil leaves both out of the state.
    @ObservationIgnored public var remote: (any MusicRemoteReading)? {
        didSet {
            remoteRead = nil
            // Connecting to Music, or forgetting it, reaches the phone at once.
            if started { refresh() }
        }
    }
    /// One read of `remote` per song and playback state, shared by the
    /// snapshots in between (Up Next lags an edit until the next of those).
    @ObservationIgnored private var remoteRead: (key: String, task: Task<RemoteQueue?, Never>)?
    static let remoteWait: Duration = .milliseconds(400)
    /// When the current answer was asked for, and whether a re-read is out.
    @ObservationIgnored private var remoteReadAt: Date?
    @ObservationIgnored private var rereading = false
    /// How often the same song's queue is read again, for a change of
    /// shuffle, repeat or source part-way through it (17 November 2026).
    /// Tests shorten it.
    @ObservationIgnored var remoteRereadInterval: TimeInterval = 15

    private enum RemoteArtworkEntry {
        case asking(Task<ProcessedArtwork?, Never>)
        case found(ProcessedArtwork)
        case missing(retryAt: Date)
    }
    /// Music's own artwork over its remote protocol, by track: see `remoteArtwork(for:)`.
    @ObservationIgnored private var remoteArtworkByTrack: [String: RemoteArtworkEntry] = [:]
    static let remoteArtworkRetry: TimeInterval = 20
    private static let artworkLog = Logger(subsystem: "com.alistairmerritt.MusicStandBy.Mac", category: "artwork")
    static let catalogRetryAfterFailure: TimeInterval = 60
    static let catalogRetryAfterNoMatch: TimeInterval = 1800

    private enum CatalogEntry {
        case pending
        case found(ProcessedArtwork)
        case missing(retryAt: Date)
    }

    /// `artworkLookup` supplies art for tracks Music has none for; nil means
    /// Music's own artwork only.
    public init(controller: MusicController, transport: any CompanionTransport, store: CompanionStore,
                device: DeviceIdentity, artworkLookup: (any CatalogArtworkLookup)? = nil,
                now: @escaping @Sendable () -> Date = { Date() },
                isMusicLaunching: @escaping () -> Bool = MusicController.isMusicLaunching) {
        self.controller = controller
        self.monitor = MusicMonitor(controller: controller, isLaunching: isMusicLaunching)
        self.transport = transport
        self.store = store
        phoneHasMusic = store.phoneHasMusic
        self.device = device
        self.artworkLookup = artworkLookup
        self.now = now
        publisher = PlaybackPublisher(revisions: RevisionCounter(lastPersisted: store.lastRevision, now: now()),
                                      resuming: store.listeningSession(now: now()))
    }

    /// The app's companion: real Music.app, mock relay unless given one, and
    /// catalogue artwork unless `catalogArtwork` is set to false in `defaults`.
    public static func live(transport: any CompanionTransport = MockRelayTransport(), defaults: UserDefaults = .standard) -> Companion {
        let store = CompanionStore(defaults: defaults)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let device = store.deviceIdentity(name: Host.current().localizedName ?? "Mac", appVersion: version)
        let lookup: (any CatalogArtworkLookup)? = (defaults.object(forKey: "catalogArtwork") as? Bool) == false ? nil : ITunesCatalogArtwork()
        return Companion(controller: MusicController(), transport: transport, store: store, device: device, artworkLookup: lookup)
    }

    // MARK: Lifecycle

    public func start() {
        guard !started else { return }
        started = true
        monitor.onSnapshot = { [weak self] snapshot, trigger in
            self?.enqueue { [weak self] in await self?.ingest(snapshot, trigger: trigger) }
        }
        let inbound = transport.inbound
        let statuses = transport.statusUpdates
        listeners.append(Task { [weak self] in
            for await frame in inbound { await self?.receive(frame) }
        })
        listeners.append(Task { [weak self] in
            for await status in statuses { self?.connectionChanged(status) }
        })
        monitor.start()
        Task { await restoreMusicVolume() }   // the app went away while it found a song
        let transport = transport
        let hello = Hello(device: device)
        Task { await transport.connect(hello: hello) }
        observeSleep()
    }

    /// Says goodbye so the relay needn't wait out its reconnect grace period.
    public func stop() async {
        sleepObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        sleepObservers.removeAll()
        monitor.stop()
        // Never leave Music silent, or on a song nobody asked for.
        await endTheStart()
        await restoreMusicVolume()
        await serial { [weak self] in await self?.send(.goodbye(reason: "app_quit")) }
        await transport.disconnect()
        listeners.forEach { $0.cancel() }
        listeners.removeAll()
        started = false
    }

    // MARK: Sleep and wake

    /// Before 25 November 2026 a sleeping Mac said nothing: its socket stayed
    /// open, so the relay, and the phone, said "Connected" for hours while
    /// nothing answered, and a Continue on iPhone in the car waited on it.
    private func observeSleep() {
        let center = NSWorkspace.shared.notificationCenter
        sleepObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.holdSleepForGoodbye() }
        })
        sleepObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.didWake() }
            }
        })
    }

    /// Runs `willSleep` while holding off sleep, as macOS allows, by running
    /// the main run loop until it's done or `sleepGoodbyeLimit` passes. Its
    /// work runs on the main actor, which the run loop serves.
    private func holdSleepForGoodbye() {
        let done = Flag()
        Task { await willSleep(); done.isSet = true }
        let deadline = Date().addingTimeInterval(sleepGoodbyeLimit)
        while !done.isSet, Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        if !done.isSet { record("sleep: the goodbye didn't finish within \(sleepGoodbyeLimit) s") }
    }

    /// The Mac is going to sleep. One last read, so the relay keeps where
    /// Music stopped; then goodbye with the reason `sleep`, so the phone says
    /// Asleep at once and a Continue on iPhone doesn't wait on the Mac; then
    /// disconnect, without reconnecting until `didWake`.
    public func willSleep() async {
        guard started, !isAsleep else { return }
        isAsleep = true
        sleeps += 1
        let mine = sleeps
        record("going to sleep: telling the relay")
        await serial { [weak self] in
            guard let self else { return }
            await self.ingest(await self.monitor.read(.sleep), trigger: .sleep)
            guard self.isAsleep, self.sleeps == mine else { return }
            await self.send(.goodbye(reason: Self.sleepGoodbye))
        }
        // The Mac may have slept before this was done, and woken: the
        // connection is the new one then, and it stays.
        guard isAsleep, sleeps == mine else { return }
        await transport.disconnect()
    }

    @MainActor private final class Flag { var isSet = false }
    /// Tells a goodbye that finishes late which sleep it was for.
    @ObservationIgnored private var sleeps = 0

    /// The reason a sleeping Mac gives (`MacFrame.goodbye`); the relay tells
    /// the phone the Mac is asleep rather than gone.
    public static let sleepGoodbye = "sleep"

    /// Awake again: connect, which says hello and sends Music's state.
    public func didWake() async {
        guard started, isAsleep else { return }
        isAsleep = false
        record("awake: reconnecting")
        // Afresh, though the goodbye wasn't finished: nothing sent before the
        // sleep can be trusted to have a connection still.
        await transport.disconnect()
        await transport.connect(hello: Hello(device: device))
        monitor.requestRead(.wake)
    }

    /// Waits until queued reads, commands and sends have finished.
    public func settle() async {
        while let current = tail {
            await current.value
            if tail == current { return }
        }
    }

    // MARK: Local controls (the menu)

    /// The menu's buttons. Same path as a phone command, minus the ack.
    public func perform(_ command: MusicCommand) {
        enqueue { [weak self] in
            guard let self else { return }
            await monitor.waitOutLaunch()
            await endTheStart(staysSilent: command == .pause)
            stationSeek?.cancel()
            let outcome = await controller.perform(command)
            record("menu \(command.rawValue): \(outcome)")
            if outcome == .performed { scheduleSettleRead() } else { await ingest(await monitor.read(.command), trigger: .command) }
        }
    }

    public func refresh() {
        monitor.requestRead(.start)
    }

    // MARK: Continue from iPhone

    /// Asks the phone to hand its music back (docs/relay/API-v1.md §14). The
    /// relay wakes the phone's app, or shows it a notification; the phone
    /// then skips this Mac to its song, seeks to its position and plays.
    ///
    /// `canAsk` (the menu): when the phone plays an Apple Music playlist or
    /// album that isn't in the library and its setting is Ask Every Time, it
    /// answers `needs_library_choice` without moving anything, this Mac asks
    /// the person, and a new request carries the answer. False (the
    /// Shortcuts action, which can't show a dialog): the phone plays the
    /// song's station and adds nothing.
    public func continueFromPhone(canAsk: Bool = true) {
        libraryAsks = 0
        requestHandBack(library: canAsk && askLibrary != nil ? .ask : nil, remember: nil)
    }

    private func requestHandBack(library: HandBackLibraryChoice?, remember: Bool?) {
        let id = UUID()
        guard connection.phase == .connected else {
            handBack = HandBackProgress(id: id, status: .unreachable, macOffline: true)
            recordHandBack("continue from iPhone: not connected to the relay")
            return
        }
        handBack = HandBackProgress(id: id, library: library)
        recordHandBack("continue from iPhone: asking")
        enqueue { [weak self] in await self?.send(.handBackRequest(id: id, library: library, remember: remember)) }
        Task { [weak self, handBackTimeout] in
            try? await Task.sleep(for: handBackTimeout)
            self?.handBackTimedOut(id)
        }
    }

    /// The phone's question, asked here. The phone plays on meanwhile, and
    /// the answer goes in a new request, so the phone starts from where it
    /// is by then. One dialog at a time; its answer is for the request
    /// waiting on it when it closes.
    private func askAboutLibrary(addFailed: Bool, item: HandBackLibraryItem?) {
        guard let askLibrary, !askingLibrary else { return }
        guard addFailed || libraryAsks < Self.libraryAsksAtMost else {
            recordHandBack("continue from iPhone: the iPhone's music kept changing while asked about the library; stopped")
            return
        }
        askingLibrary = true
        if !addFailed { libraryAsks += 1 }
        handBack?.askingYou = true
        recordHandBack("continue from iPhone: asking about the library\(addFailed ? " after adding failed" : "")")
        Task { [weak self] in
            let answer = await askLibrary(addFailed, item)
            guard let self else { return }
            askingLibrary = false
            handBack?.askingYou = false
            // Music started here meanwhile, or the question was answered elsewhere.
            guard let waiting = handBack, waiting.status == .needsLibraryChoice || waiting.status == .libraryAddFailed else {
                recordHandBack("continue from iPhone: nothing waits on the library answer any more")
                return
            }
            guard let answer else {
                handBack = HandBackProgress(id: waiting.id, status: .cancelled)
                recordHandBack("continue from iPhone: cancelled; nothing moved")
                return
            }
            recordHandBack("continue from iPhone: \(answer.choice)\(answer.remember ? ", remembered" : "")")
            requestHandBack(library: answer.choice, remember: answer.remember)
        }
    }

    private func handBackTimedOut(_ id: UUID) {
        guard var progress = handBack, progress.id == id, !progress.isFinished else { return }
        progress.timedOut = true
        handBack = progress
        recordHandBack("continue from iPhone: no answer from the iPhone")
    }

    // MARK: Inbound frames

    public func receive(_ frame: RelayFrame) async {
        switch frame {
        case .welcome(let version):
            record("relay welcome, protocol \(version)")
            guard version == StandByWire.version else {
                connection = .failed(ProtocolError(.unsupportedProtocolVersion, message: "relay speaks \(version)"))
                return
            }
            await serial { [weak self] in
                await self?.sendCurrentState()
                // The updater's news, again after every reconnect, "none" included.
                if let self, updaterReported { await send(.updateStatus(available: availableUpdate)) }
            }
        case .command(let command):
            _ = await handle(command)
        case .unsupportedCommand(let id, let kind):
            await serial { [weak self] in
                guard let self else { return }
                let ack = CommandAck.rejected(id, revision: publisher.latestRevision,
                                              ProtocolError(.unsupportedCommand, message: "unknown command kind \(kind)"))
                remember(ack)
                await send(.ack(ack))
            }
        case .artworkRequest(let id):
            await serial { [weak self] in await self?.serveArtwork(id) }
        case .pairRequest(let request):
            pairRequests.removeAll { $0.claimID == request.claimID }
            pairRequests.append(request)
            record("\(request.phone.name) asks to pair", logged: "a phone asks to pair")
            if autoApprovePairing { decidePairing(request.claimID, approved: true) }
        case .paired(let phone):
            pairedPhone = phone
            pairRequests.removeAll()
            record("paired with \(phone.name)", logged: "paired with a phone")
        case .revoked(let reason):
            pairedPhone = nil
            pairRequests.removeAll()
            phoneHasMusic = false
            handBack = nil
            record("pairing revoked: \(reason)")
        case .handBackStatus(let id, let status, let item):
            guard var progress = handBack, progress.id == id else { return }
            progress.status = status
            progress.item = item
            progress.askingYou = askingLibrary && (status == .needsLibraryChoice || status == .libraryAddFailed)
            progress.timedOut = false
            handBack = progress
            recordHandBack("continue from iPhone: \(status)")
            if status == .needsLibraryChoice || status == .libraryAddFailed {
                askAboutLibrary(addFailed: status == .libraryAddFailed, item: item)
            }
        case .error(let error):
            record("relay error \(error.code): \(error.message ?? "")")
        case .unknown(let type):
            record("ignored unknown frame type \(type)")
        }
    }

    /// Applies a phone command, sends its ack, and returns it. A repeated id
    /// gets the original ack back and does not act twice. When Music took the
    /// command, a re-read is queued straight after the ack.
    @discardableResult
    public func handle(_ command: RemoteCommand) async -> CommandAck {
        let received = ContinuousClock.now
        return await serial { [weak self] in
            guard let self else { return .rejected(command.id, revision: 0, ProtocolError(.internal)) }
            if command.kind == .next || command.kind == .previous { await spaceSkips() }
            let (ack, performed) = await apply(command)
            if performed, command.kind == .next || command.kind == .previous { lastSkipAt = ContinuousClock.now }
            await send(.ack(ack))
            // The relay gives up on an ack after 1.2 s, and the phone says the
            // Mac didn't respond (a shuffle in Autoplay, 7 December 2026).
            let took = ContinuousClock.now - received
            if took > .seconds(1) {
                record("command \(command.kind.rawValue) acked after \(took.components.seconds * 1000 + took.components.attoseconds / 1_000_000_000_000_000) ms")
            }
            if performed { scheduleSettleRead() }
            return ack
        }
    }

    /// Answers a `pair-request`. Only the person at the Mac should call this.
    public func decidePairing(_ claimID: String, approved: Bool) {
        pairRequests.removeAll { $0.claimID == claimID }
        record("pairing \(approved ? "allowed" : "refused")")
        enqueue { [weak self] in await self?.send(.pairDecision(claimID: claimID, approved: approved)) }
    }

    // MARK: Work on the serial chain

    private func apply(_ command: RemoteCommand) async -> (CommandAck, performed: Bool) {
        if let previous = acks[command.id] {
            record("command \(command.id) repeated; resending its ack")
            return (previous, false)
        }
        var performed = false
        var ack: CommandAck
        let needsTrack = command.kind == .next || command.kind == .previous || command.kind == .seek
        if command.isExpired(at: now()) {
            ack = reject(command, .commandExpired, "issued more than \(Int(RemoteCommand.maximumAge)) s ago")
        } else if !command.hasRequiredValue {
            ack = reject(command, .invalidRequest, "\(command.kind.rawValue) needs \(command.kind.requiredValue ?? "a value")")
        } else if let handOver = command.callsOff {
            performed = await callOff(handOver)
            ack = .accepted(command.id, revision: publisher.latestRevision)
        } else if needsTrack, await currentTrackIsMissing() {
            // Music answers "next track" with nothing loaded as a success that
            // does nothing (seen right after a relaunch), so check first.
            ack = reject(command, .noCurrentTrack, "nothing is loaded in Music")
        } else {
            await monitor.waitOutLaunch()
            // Anything else from the phone ends a wait for its playlist to arrive.
            // Play is what it's doing already.
            if Self.choosesMusic.contains(command.kind), !(command.kind == .play && startingSong) {
                await endTheStart(staysSilent: command.kind == .pause)
                stationSeek?.cancel()
                lastHandOver = nil
                if ![.play, .pause, .next, .previous].contains(command.kind) || command.reason == .continueOnPhone { forgetTheStation() }
            }
            let outcome: MusicController.CommandOutcome
            var start: HandOverStart?
            switch command.kind {
            case .play where startingSong:
                outcome = .performed
            case .setShuffle where startingSong, .setRepeat where startingSong, .clearUpNext where startingSong, .seek where startingSong:
                // What these are for isn't there yet: shuffle would lose the
                // song, and seeks slowed it (12 s, 25 December 2026).
                outcome = .failed("Music is still finding the song")
            case .seek:
                // Clamped to the track Music had at the last read; Music
                // clamps again to the one it has now.
                let duration = snapshot?.track?.duration ?? 0
                let position = command.position ?? 0
                outcome = await controller.seek(to: duration > 0 ? min(position, duration) : position)
            case .setVolume:
                let level = Int((min(1, max(0, command.level ?? 0)) * 100).rounded())
                if startingSong || lateStart != nil {
                    // Silent while it finds a song: the level is for the song.
                    store.quietedVolume = level
                    outcome = .performed
                } else {
                    outcome = await controller.setVolume(level)
                    if outcome == .performed { store.quietedVolume = nil }
                }
            case .selectOutput:
                outcome = await controller.selectOutput(command.outputID ?? "")
            case .playStation:
                // Continue on Mac: Music starts from the top, then seeks.
                listening?.handoverBegins(at: now())
                lastHandOver = command
                let started = await playPlaylistOrStation(command)
                outcome = started.outcome
                start = started
            case .setShuffle:
                outcome = await modesAvailable().shuffle == false ? .unavailable : await controller.setShuffle(command.shuffle ?? false)
            case .setRepeat:
                outcome = await modesAvailable().repeating == false ? .unavailable : await controller.setRepeat(command.repeatMode ?? .off)
            case .playQueueItem, .clearUpNext:
                outcome = await editQueue(command)
            case .next where stationNext == nil && stationWatch != nil:
                stationWatch?.cancel()
                stationWatch = nil
                outcome = await controller.perform(.next)
            case .next where stationNext != nil:
                outcome = await playTheStationNext("Next from the phone")
            case .previous where stationNext != nil:
                // A station has no song before this one; the album would.
                outcome = await controller.seek(to: 0)
            case .play, .pause, .next, .previous:
                outcome = await controller.perform(MusicCommand(command.kind)!)
            }
            switch outcome {
            case .notRunning:
                ack = reject(command, .musicNotRunning, "Music.app is not running. The companion does not launch it.")
            case .automationDenied(let detail):
                ack = reject(command, .automationDenied, detail)
            case .failed(let detail):
                ack = reject(command, .commandFailed, detail)
            case .outputNotFound:
                ack = reject(command, .invalidRequest, "Music lists no output with id \(command.outputID ?? "")")
            case .queueChanged:
                ack = reject(command, .queueChanged, "Up Next no longer has that song")
            case .unavailable:
                ack = reject(command, .unavailable, command.kind == .clearUpNext ? "Clearing a station's Up Next would end it"
                             : "Music won't change \(command.kind == .setShuffle ? "shuffle" : "repeat") for what's playing")
            case .performed:
                performed = true
                // The queue's controls change the queue under the same song:
                // the settle read must ask Music again, not take the last answer.
                if Self.queueKinds.contains(command.kind) { remoteRead = nil }
                ack = .accepted(command.id, revision: publisher.latestRevision)
                // Continue on Mac from the library at the phone's song: only that
                // song counts as arrived on the phone (16 December 2026).
                if let start, start.onlyTheSong || (!start.waiting && start.fromLibrary) { ack.startedAtTheSong = true }
                if let start {
                    ack.canCallOff = true
                    if start.onlyTheSong, follows(command) != nil { ack.stationFollows = true }
                }
                if command.kind == .pause, command.reason == .continueOnPhone {
                    phoneHasMusic = true
                    recordHandBack("the iPhone has the music now")
                }
                if let start, !start.waiting { await afterStart(command, start) }
            }
        }
        remember(ack)
        lastAck = ack
        let answer = "→ \(ack.accepted ? "accepted" : "rejected \(ack.error?.code.rawValue ?? "")") r\(ack.revision)"
        // A catalogue ID names the song to anyone who looks it up: the menu's list only.
        record("command \(command.summary) \(answer)", logged: "command \(command.kind.rawValue) \(answer)")
        return (ack, performed)
    }

    /// Commands that decide what plays: they end a start still on its way.
    static let choosesMusic: Set<CommandKind> = [.play, .pause, .next, .previous, .playStation, .playQueueItem]
    static let queueKinds: Set<CommandKind> = [.playQueueItem, .setShuffle, .setRepeat, .clearUpNext]

    /// Music takes `set shuffle enabled` and `set song repeat` in Autoplay
    /// and changes nothing, so ask it first (7 December 2026). Without its
    /// remote protocol, try anyway. Asking takes a few milliseconds, but
    /// finding Music again after it restarts can take 3 s, past the 1.2 s
    /// the relay waits for the ack: after `modesWait`, the last state's
    /// answer stands.
    private func modesAvailable() async -> (shuffle: Bool?, repeating: Bool?) {
        guard let queue = remote as? any MusicRemoteQueueing else { return (nil, nil) }
        let fresh = await Self.waitAtMost(modesWait) { await ModesAnswer(queue.modesAvailable()) }
        return fresh.map { ($0.shuffle, $0.repeating) } ?? (message?.canShuffle, message?.canRepeat)
    }

    @ObservationIgnored public var modesWait: Duration = .milliseconds(300)

    private struct ModesAnswer: Sendable {
        var shuffle: Bool?
        var repeating: Bool?
        init(_ answer: (shuffle: Bool?, repeating: Bool?)) { (shuffle, repeating) = answer }
    }

    /// Plays a song from Up Next, or clears it, over Music's remote protocol
    /// (7 December 2026).
    private func editQueue(_ command: RemoteCommand) async -> MusicController.CommandOutcome {
        guard let queue = remote as? any MusicRemoteQueueing else {
            return .failed("not connected to Music's remote protocol")
        }
        let edit: QueueEditOutcome = if command.kind == .clearUpNext {
            await queue.clearUpNext()
        } else {
            await queue.playUpNext(at: command.queueIndex ?? 0, title: command.title ?? "", catalogID: command.catalogID)
        }
        switch edit {
        case .done: return .performed
        case .changed: return .queueChanged
        case .unavailable: return .unavailable
        case .failed(let reason): return .failed(reason)
        }
    }

    /// True when Music is running with nothing loaded. Re-reads first if the
    /// last snapshot can't say, e.g. Music was closed or relaunching.
    private func currentTrackIsMissing() async -> Bool {
        guard snapshot?.track == nil else { return false }
        if snapshot?.state != .stopped {
            await ingest(await monitor.read(.command), trigger: .command)
        }
        return snapshot?.state == .stopped && snapshot?.track == nil
    }

    private func reject(_ command: RemoteCommand, _ code: ErrorCode, _ message: String) -> CommandAck {
        .rejected(command.id, revision: publisher.latestRevision, ProtocolError(code, message: message))
    }

    private func remember(_ ack: CommandAck) {
        acks[ack.commandID] = ack
        ackOrder.append(ack.commandID)
        if ackOrder.count > 64 { acks[ackOrder.removeFirst()] = nil }
    }

    /// Music ignores a skip that comes while the last one is still loading
    /// its song: two `next track` back to back advance once (19 November
    /// 2026, on this Mac with a streamed album; 0.6 s apart both land). The
    /// settle-read sat between commands once and spaced them by accident;
    /// since it left the chain (0.3.4) the phone's "next, next, seek, play"
    /// lost its second skip. Skips are now spaced on purpose.
    @ObservationIgnored public var skipSpacing: Duration = .milliseconds(650)
    @ObservationIgnored private var lastSkipAt: ContinuousClock.Instant?

    private func spaceSkips() async {
        guard let last = lastSkipAt else { return }
        let wait = skipSpacing - (ContinuousClock.now - last)
        if wait > .zero { try? await Task.sleep(for: wait) }
    }

    @ObservationIgnored private var settleSleeper: Task<Void, Never>?
    @ObservationIgnored private var settleToken = 0

    /// One re-read after a burst of commands, `settleDelay` after the last.
    /// It used to sit on the serial chain, sleeping, then reading Music, its
    /// artwork and the queue, so the next command waited behind all of it:
    /// "next, seek, play" took 8 s in the 19 November 2026 soak test. Now the
    /// sleep is off the chain, a newer command replaces it, and a read that
    /// was queued but not started is skipped when a newer command came.
    private func scheduleSettleRead() {
        settleSleeper?.cancel()
        settleToken += 1
        let token = settleToken
        settleSleeper = Task { [weak self, settleDelay] in
            try? await Task.sleep(for: settleDelay)
            guard !Task.isCancelled else { return }
            self?.enqueue { [weak self] in
                guard let self, token == settleToken else { return }
                await ingest(await monitor.read(.command), trigger: .command)
            }
        }
    }

    /// `queueLater`: sent without waiting for Music's queue, which the next read brings.
    private func ingest(_ snapshot: MusicSnapshot, trigger: MusicMonitor.Trigger, queueLater: Bool = false) async {
        if startingSong, snapshot.state != .notRunning { return }
        var snapshot = snapshot
        if lateStart != nil, snapshot.state != .notRunning {
            // It sees to what plays, and to the volume, which isn't really 0.
            if snapshot.state == .playing { return }
            snapshot.volume = store.quietedVolume ?? snapshot.volume
        } else if store.quietedVolume != nil, snapshot.volume != nil {
            // Music had quit, or didn't answer, when its volume was to go back.
            await restoreMusicVolume()
        }
        // Reads queue behind commands, so one taken before a command's own
        // re-read can arrive after it. Seen against real Music: a notification
        // read from before a pause landed after the pause and briefly said
        // "playing" again. Reads never overlap, so read time is read order.
        if let latest = self.snapshot, snapshot.capturedAt < latest.capturedAt {
            record("dropped a stale \(snapshot.state.rawValue) read [\(trigger.rawValue)]")
            return
        }
        if trigger == .launch || trigger == .terminate {
            record("Music \(trigger == .launch ? "launched" : "quit") (NSWorkspace)")
        }
        // A slow Music, as when it starts a streamed song, can fail a few
        // reads in a row. Keep the last good one for a short while instead.
        if errorHold.holds(snapshot, lastGood: self.snapshot) {
            if !holdingErrors { record("held a failed read: \(snapshot.detail ?? "no detail") [\(trigger.rawValue)]") }
            holdingErrors = true
            return
        }
        holdingErrors = false
        if self.snapshot?.state != snapshot.state || self.snapshot?.track != snapshot.track {
            record("music \(snapshot.state.rawValue)\(snapshot.track.map { ": \($0.title) — \($0.artist)" } ?? "") [\(trigger.rawValue)]",
                   logged: "music \(snapshot.state.rawValue)\(snapshot.track == nil ? "" : ": <song>") [\(trigger.rawValue)]")
        }
        let wasPlaying = self.snapshot?.state == .playing
        self.snapshot = snapshot
        if isAutomationDenied != (snapshot.state == .automationDenied) { isAutomationDenied.toggle() }
        // Only Music starting here counts. A read taken just before Continue on
        // iPhone's pause took effect still says playing, and arrives just after
        // it: seen on the real Mac, 8 ms after the pause, 12 Nov 2026.
        if snapshot.state == .playing, !wasPlaying, phoneHasMusic || handBack != nil {
            phoneHasMusic = false
            handBack = nil
            recordHandBack("Music started here: Continue from iPhone is over")
        }
        let artworkID = await artworkID(for: snapshot)
        var queue = queueLater ? RemoteQueue(catalogID: nil, upNext: []) : await remoteQueue(for: snapshot)
        // Looked up by name, it can be another release of the same song.
        if let startedSong, snapshot.track?.trackID == startedSong.trackID { queue?.catalogID = startedSong.catalogID }
        // The album isn't what follows: the station does.
        if stationNext != nil, queue != nil {
            queue?.upNext = []
            queue?.album = nil
        }
        if let listening {
            let trackID = snapshot.track?.trackID
            let catalogID = queue?.catalogID ?? (message?.track?.id == trackID ? message?.track?.catalogID : nil)
            listening.observe(snapshot, catalogID: catalogID, artwork: artworkID != nil && artwork?.artworkID == artworkID ? artwork : nil)
        }
        guard let message = publisher.ingest(snapshot, artworkID: artworkID, queue: queue, musicConnection: await musicConnection()) else {
            // A queue read slower than `remoteWait` (5 December 2026): its Up
            // Next goes out at the same revision, as an edit's does.
            if let queue, let trackID = snapshot.track?.trackID, let late = publisher.refreshingUpNext(from: queue, trackID: trackID) {
                self.message = late
                await send(.state(late))
            }
            return
        }
        store.lastRevision = message.revision
        store.saveListeningSession(message.listeningSessionID, now: now())
        self.message = message
        await uploadAhead(message)
        await send(.state(message))
    }

    /// The remote's answer for this song, if it comes within `remoteWait`; a
    /// later answer serves the next snapshot of the same song, such as the
    /// one that brings its artwork.
    private func remoteQueue(for snapshot: MusicSnapshot) async -> RemoteQueue? {
        guard let remote, let track = snapshot.track else { return nil }
        let key = "\(track.trackID)|\(snapshot.state.rawValue)"
        if remoteRead?.key == key, !rereading, let at = remoteReadAt, now().timeIntervalSince(at) >= remoteRereadInterval {
            rereadRemote(key: key, track: track, remote: remote)
        }
        if remoteRead?.key != key {
            remoteReadAt = now()
            remoteRead = (key, Task {
                let started = ContinuousClock.now
                let queue = await remote.queue(current: track)
                Self.logQueue(queue, read: ContinuousClock.now - started)
                return queue
            })
        }
        guard let task = remoteRead?.task else { return nil }
        if let answer = await Self.waitAtMost(Self.remoteWait, { await task.value }) { return answer }
        // Slower than that (a catalogue lookup): read Music again once it's in,
        // so the answer goes out without waiting for the next change.
        Task { [weak self] in
            _ = await task.value
            guard let self, self.remoteRead?.key == key else { return }
            self.refresh()
        }
        return nil
    }

    /// The same song's queue again, in the background. A change of shuffle,
    /// repeat or the source is a new state, pushed to the phone. Up Next
    /// alone changing (an edit, a reorder, Autoplay adding songs) isn't worth
    /// a push: since 5 December 2026 it goes to the relay at the same
    /// revision, which stores it without pushing (`resendUpNext`).
    private func rereadRemote(key: String, track: MusicTrack, remote: any MusicRemoteReading) {
        guard let current = remoteRead?.task else { return }
        rereading = true
        remoteReadAt = now()
        Task { [weak self] in
            let before = await current.value
            let fresh = await remote.queue(current: track)
            guard let self else { return }
            self.rereading = false
            guard self.remoteRead?.key == key, let fresh, let before else { return }
            if fresh.context != before.context {
                self.remoteRead = (key, Task { fresh })
                Self.queueLog.log("read again: from \(fresh.sourceSummary, privacy: .public); repeat \(fresh.repeatMode?.rawValue ?? "-", privacy: .public)")
                self.refresh()
            } else if fresh.upNext != before.upNext || fresh.autoplayFrom != before.autoplayFrom {
                self.remoteRead = (key, Task { fresh })
                Self.queueLog.log("read again: Up Next changed, \(fresh.upNext.count, privacy: .public) songs")
                let trackID = track.trackID
                self.enqueue { [weak self] in await self?.resendUpNext(fresh, trackID: trackID) }
            }
        }
    }

    /// The last state again with a fresher Up Next, at its own revision: the
    /// relay keeps it without a push (see `PlaybackPublisher.refreshingUpNext`).
    private func resendUpNext(_ queue: RemoteQueue, trackID: String) async {
        guard let message = publisher.refreshingUpNext(from: queue, trackID: trackID) else { return }
        self.message = message
        await send(.state(message))
    }

    /// What Continue on Mac started, for the steps once Music plays it.
    struct HandOverStart {
        var outcome: MusicController.CommandOutcome
        /// Music's shuffle once the song plays; nil leaves it.
        var shuffle: Bool?
        /// Music's repeat once the song plays; nil leaves it.
        var repeatMode: RepeatMode?
        /// What plays, for the log: never a name.
        var what: String
        /// True while waiting for a playlist or album the phone has just
        /// added to the library: nothing has started yet.
        var waiting = false
        /// Started from the library (an album, a playlist, or the library
        /// itself) at the phone's song, so the song that starts must be that
        /// one, by its persistent ID. A station starts where it likes.
        var fromLibrary = false
        /// The song itself or nothing: the phone counts nothing else as arrived.
        var onlyTheSong = false
    }

    /// Continue on Mac for a song outside the Mac's queue (17 November 2026),
    /// when this Mac is connected to Music and has what the phone says:
    /// - the library playlist or album the phone plays it from, from the
    ///   song (an album in order: Music can't shuffle within one);
    /// - the library, shuffled, from the song;
    /// - an Apple Music playlist or album the phone has just added to the
    ///   library: once it arrives here, which can take a few seconds
    ///   (`librarySyncWait`, `waitForTheLibrary`);
    /// - the phone's Apple Music station, which starts on another song.
    /// Otherwise the song's station, as before. Logs places, never names.
    private func playPlaylistOrStation(_ command: RemoteCommand) async -> HandOverStart {
        let catalogID = command.catalogID ?? ""
        let player = remote as? any MusicRemotePlaying
        var waitFor = false
        if command.playlist == nil, let album = command.album {
            if !album.isValid {
                recordHandBack("playStation: the phone's album place isn't usable; the song by itself instead")
            } else if let player {
                if let start = await playAlbum(catalogID, in: album, with: player, repeatMode: command.repeatMode) { return start }
                waitFor = album.addedToLibrary == true
            } else {
                recordHandBack("playStation: not connected to Music, so no album; the song by itself instead")
            }
        }
        if let place = command.playlist {
            if !place.isValid {
                recordHandBack("playStation: the phone's playlist place isn't usable; the song by itself instead")
            } else if let player {
                if let start = await playPlaylist(catalogID, in: place, with: player, repeatMode: command.repeatMode) { return start }
                waitFor = place.addedToLibrary == true
            } else {
                recordHandBack("playStation: not connected to Music, so no playlist; the song by itself instead")
            }
        }
        if let player, waitFor {
            waitForTheLibrary(command, with: player)
            return HandOverStart(outcome: .performed, what: "the phone's new library playlist or album", waiting: true)
        }
        if command.shuffledLibrary == true {
            if let player {
                let controller = controller
                // Shuffle off until the song plays, or Music starts on another one.
                switch await player.playInLibrary(catalogID, beforeStart: { _ = await controller.setShuffle(false) }) {
                case .played:
                    recordHandBack("playStation: the song from the library, then the library shuffled")
                    return HandOverStart(outcome: .performed, shuffle: true, repeatMode: command.repeatMode, what: "the library", fromLibrary: true)
                case .notHere:
                    recordHandBack("playStation: the song isn't in the library here; the song by itself instead")
                case .failed(let reason):
                    recordHandBack("playStation: the library didn't play (\(reason)); the song by itself instead")
                }
            } else {
                recordHandBack("playStation: not connected to Music, so no library shuffle; the song by itself instead")
            }
        }
        return await playTheSong(for: command)
    }

    /// The song itself, from its Apple Music album (`CatalogStart`), or
    /// nothing: until 24 December 2026 this played the song's station, which
    /// started with another song about half the time. What the phone played
    /// it from (a station, a playlist or album that isn't here) doesn't
    /// follow; the right song does.
    ///
    /// Answers before Music starts, as finding the song takes a few seconds
    /// and the relay waits 1.2 s. Says no at once when it can't be done, with
    /// nothing changed here.
    /// `since`: when the phone's request arrived, by this Mac's clock. The
    /// phone gives up 15 s after it asked (or `waitsFor`) and plays on, so a start any later
    /// would have both playing.
    private func playTheSong(for command: RemoteCommand, since: Date? = nil) async -> HandOverStart {
        let deadline = (since ?? now()).addingTimeInterval(CatalogStart.allowance(phoneWaits: command.waitsFor))
        let what = "the song from its album"
        guard let catalogID = command.catalogID, let albums = catalogAlbums else {
            recordHandBack("playStation: no way to look the song up; nothing changed")
            return HandOverStart(outcome: .failed("the song can't be looked up"), what: what)
        }
        // Music takes a second or two to load a page it hasn't shown, and goes
        // on with what it's playing meanwhile: asked for as soon as the album
        // is known. Not under a start still on its way, nor where the song may
        // turn out too far to reach.
        let early = !startingSong && remote is any MusicRemoteQueueing
        let page = OpenedPage()
        let find = Task { [controller] in
            await albums.album(withSong: catalogID) { albumID in
                guard early, let url = CatalogStart.albumURL(id: albumID), case .performed = await controller.openLocation(url) else { return }
                await page.opened()
            }
        }
        // Usually 0.3 s. Slower, and it's answered while still looking: reading
        // Music first has taken 0.6 s of the relay's 1.2 s.
        if let answer = await Self.waitAtMost(catalogWait, { await Found(album: find.value) }), !canStart(catalogID, in: answer.album) {
            return HandOverStart(outcome: .failed("the song can't be started here"), what: what)
        }
        let last = libraryWait
        last?.cancel()
        libraryWait = Task { [weak self] in
            // One at a time: the last may be in the middle of telling Music something.
            await last?.value
            guard let album = await find.value, let self, !Task.isCancelled, canStart(catalogID, in: album) else { return }
            guard now() < deadline.addingTimeInterval(-CatalogStart.leastTime) else {
                return recordHandBack("playStation: too late to start the song before the phone gives up; nothing changed")
            }
            await startTheSong(catalogID, in: album, pageOpened: page.isOpen, for: command, by: deadline)
        }
        return HandOverStart(outcome: .performed, what: what, waiting: true, onlyTheSong: true)
    }

    private struct Found: Sendable { var album: CatalogAlbum? }

    private actor OpenedPage {
        private(set) var isOpen = false
        func opened() { isOpen = true }
    }

    private func canStart(_ catalogID: String, in album: CatalogAlbum?) -> Bool {
        guard let album, let index = album.songs.firstIndex(where: { $0.catalogID == catalogID }) else {
            recordHandBack("playStation: Apple Music's catalogue has no such song here; nothing changed")
            return false
        }
        guard CatalogStart.canReach(index, connected: remote is any MusicRemoteQueueing) else {
            recordHandBack("playStation: song \(index + 1) of its album is too far to reach\(remote == nil ? " without a connection to Music" : ""); nothing changed")
            return false
        }
        return true
    }

    private func startTheSong(_ catalogID: String, in album: CatalogAlbum, pageOpened: Bool, for command: RemoteCommand, by deadline: Date) async {
        let asked = command.issuedAt ?? now()
        let now = now
        var start = CatalogStart(controller: controller, queue: remote as? any MusicRemoteQueueing,
                                 deadline: deadline, now: now)
        let log = Self.handBackLog
        start.trace = { log.info("start the song: \(Int(now().timeIntervalSince(asked) * 1000), privacy: .public) ms \($0, privacy: .public)") }
        // The album's first song, on the way, isn't what's playing: neither
        // the phone nor the history hears of it.
        startingSong = true
        // Nor does the room: a slow Music can play a song on the way for a
        // moment before it can be stopped (24 December 2026).
        guard await quietMusic() else {
            recordHandBack("playStation: couldn't start the song (Music's volume didn't change); nothing changed")
            startingSong = false
            return
        }
        let turn = startTurn
        var outcome = await start.start(catalogID, title: command.title, in: album, pageOpened: pageOpened) {
            guard let position = command.position else { return 0 }
            return command.positionIsPaused == true ? position : position + max(0, now().timeIntervalSince(asked)) + 0.2
        }
        // Still silent. The phone plays on until it hears of this, so while it
        // can't, Music isn't heard either, and past its patience it's paused.
        if case .playing = outcome, !(await canTellThePhone(by: deadline)) {
            _ = await controller.perform(.pause)
            outcome = .failed("the connection to the phone went; paused at the song")
        }
        // Music is at the song, stopped, or playing what someone here chose.
        let mayStartLate = switch outcome {
        case .playing: false
        case .failed: await controller.glance().state != .notRunning
        case .cancelled(let onTheWay): onTheWay
        }
        let restored = mayStartLate ? nil : await restoreMusicVolume()
        if mayStartLate { stopALateStart(of: album, title: command.title) }
        switch outcome {
        case .playing(let steps):
            recordHandBack("playStation: the song itself, from its album (\(steps) step\(steps == 1 ? "" : "s")), \(Int(now().timeIntervalSince(asked) * 1000)) ms after the phone asked")
            // The phone plays on until it hears of this, so that comes first,
            // from the reading just taken and without Music's queue, which
            // follows: it came 1.3 to 2 s after the song did, and both played
            // meanwhile (25 December 2026).
            // No reading back: Music was at 0 already.
            let read: MusicSnapshot
            if let restored { read = restored } else { read = await controller.snapshot() }
            let track = read.track
            if let track { startedSong = (track.trackID, catalogID) }
            startingSong = false
            // Not waited for: a command that came just now is ahead of it, and
            // waits for this start to end. It reads Music itself afterwards.
            if read.state == .playing, track != nil {
                enqueue { [weak self] in
                    guard let self, turn == startTurn else { return }
                    await ingest(read, trigger: .start, queueLater: true)
                }
            }
            refresh()
            if let mode = command.repeatMode { _ = await controller.setRepeat(mode) }
            if let track {
                if let station = follows(command) { followWithTheStation(station, after: track, in: album) }
            }
        case .failed(let reason):
            recordHandBack("playStation: couldn't start the song (\(reason)); Music is stopped, the phone plays on")
        case .cancelled:
            recordHandBack("playStation: something else was chosen meanwhile")
        }
        startingSong = false
        refresh()
    }

    /// Whether the phone can hear that the song has started. Waits, as a
    /// connection often comes straight back; not once something else is chosen.
    private func canTellThePhone(by deadline: Date) async -> Bool {
        while connection.phase != .connected, !Task.isCancelled {
            guard now() < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return true
    }

    /// The phone stopped waiting for this hand-over, and plays on. True when
    /// that changed something here. Music chosen since is never touched.
    private func callOff(_ handOver: UUID) async -> Bool {
        guard let last = lastHandOver, last.id == handOver else {
            recordHandBack("playStation: called off by the phone; it isn't what this Mac is doing")
            return false
        }
        lastHandOver = nil
        await endTheStart(staysSilent: true)
        stationSeek?.cancel()
        forgetTheStation()
        let read = await controller.glance()
        guard read.state == .playing, let track = read.track else {
            recordHandBack("playStation: called off by the phone before the song started")
            return true
        }
        let isTheSong = startedSong.map { $0.trackID == track.trackID && $0.catalogID == last.catalogID } == true
            || last.title.map { $0.compare(track.title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame } == true
        if isTheSong { _ = await controller.perform(.pause) }
        recordHandBack("playStation: called off by the phone; \(isTheSong ? "the song is paused" : "what plays here stays")")
        return true
    }

    /// The last hand-over from a phone, until something else is chosen.
    @ObservationIgnored private var lastHandOver: RemoteCommand?
    /// Counts starts ended by something else: what one was about to say is old.
    @ObservationIgnored private var startTurn = 0

    // MARK: The phone's station, after the song (25 December 2026)

    /// The station to play after this hand-over's song, if any.
    private func follows(_ command: RemoteCommand) -> StationPlace? {
        guard let station = command.station, station.isValid, command.repeatMode != .one else { return nil }
        return station
    }

    /// The phone was playing a station. Music starts one on a song of its own
    /// choosing, and nothing tells it which, so opening the station straight
    /// away would lose the song (as before 24 December 2026). The song plays
    /// first, and its station takes over where the album would have gone on:
    /// what Continue on iPhone does the other way.
    ///
    /// Forgotten as soon as anything else is chosen, here or on the phone.
    @ObservationIgnored private var stationNext: StationPlace?
    @ObservationIgnored private var stationWatch: Task<Void, Never>?
    /// How long before the song's end the station is opened: Music plays on for
    /// 0.3 to 0.5 s meanwhile, and the album's next song was heard for 0.3 s
    /// with less.
    static let stationLead: TimeInterval = 0.8

    private func forgetTheStation() {
        stationWatch?.cancel()
        stationWatch = nil
        stationNext = nil
    }

    private func followWithTheStation(_ station: StationPlace, after song: MusicTrack, in album: CatalogAlbum) {
        forgetTheStation()
        stationNext = station
        recordHandBack("playStation: the phone's station follows this song")
        stationWatch = Task { [weak self] in
            var missing = 0
            while !Task.isCancelled {
                guard let self else { return }
                let read = await controller.glance()
                guard !Task.isCancelled, stationNext == station else { return }
                if let track = read.track, track.trackID == song.trackID, track.title == song.title {
                    missing = 0
                    let left = track.duration - read.position
                    if read.state == .playing, track.duration > 0, left <= Self.stationLead {
                        _ = await playTheStationNext("the song has ended")
                        return
                    }
                    // Far from the end, or paused: seldom. Close to it: often.
                    let nap = read.state != .playing ? 0.5 : left < 6 ? min(0.2, max(0.02, left - Self.stationLead)) : min(3, left - 5)
                    try? await Task.sleep(for: .seconds(nap))
                } else if let track = read.track, album.songs.contains(where: { !$0.title.isEmpty && CatalogStart.isSong(track, titles: [$0.title], duration: $0.duration) }) || (album.title != nil && track.album == album.title) {
                    // The album went on: Next pressed on this Mac, or the end missed.
                    _ = await playTheStationNext("the album had gone on")
                    return
                } else {
                    // A read can fail while Music is busy: twice over a second.
                    missing += 1
                    if missing >= 3 { return forgetTheStation() }
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
        }
    }

    private func playTheStationNext(_ why: String) async -> MusicController.CommandOutcome {
        guard let station = stationNext, let url = CatalogStart.stationURL(station) else { return .failed("no station") }
        stationNext = nil
        recordHandBack("playStation: the phone's station now (\(why))")
        let song = await controller.glance()
        let outcome = await controller.openLocation(url)
        if case .performed = outcome, let track = song.track { stationWatch = Task { [weak self] in await self?.skip(track, playedTo: song.position) } }
        return outcome
    }

    /// A station made from a song can open with that song, which has just
    /// played (2 of 2 on real Music): on to the station's next.
    private func skip(_ played: MusicTrack, playedTo end: TimeInterval) async {
        var changed = false
        let until = now().addingTimeInterval(8)
        while !Task.isCancelled, now() < until {
            let read = await controller.glance()
            if let track = read.track {
                let same = track.title == played.title && track.artist == played.artist
                // Still the one that was playing, until Music has unloaded it.
                if same, changed || read.position < end - 1 {
                    guard !Task.isCancelled else { return }
                    recordHandBack("playStation: the station opened with the song just played; on to its next")
                    _ = await controller.perform(.next)
                    // Music drops a skip while it's still loading a song: seen
                    // once in four, with the song heard twice (25 December 2026).
                    for _ in 0..<20 {
                        try? await Task.sleep(for: .milliseconds(100))
                        if Task.isCancelled { return }
                        let after = await controller.glance()
                        if after.track.map({ $0.title != played.title || $0.artist != played.artist }) ?? true { return }
                    }
                    recordHandBack("playStation: still that song; its next once more")
                    _ = await controller.perform(.next)
                    return
                }
                if !same, read.state == .playing, read.position > 1.5 { return }
            } else {
                changed = true
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Music's own volume to 0, the level kept where a crash can't lose it.
    /// Its `mute` won't do: it sets the volume to 0 and forgets what it was.
    private func quietMusic() async -> Bool {
        guard let level = await controller.snapshot().volume else { return false }
        guard level > 0 else { return true }
        store.quietedVolume = level
        // Kept when it fails: Music can do it after the answer was given up
        // on, and the next read puts it back.
        return await controller.setVolume(0) == .performed
    }

    @discardableResult
    private func restoreMusicVolume() async -> MusicSnapshot? {
        guard let level = store.quietedVolume else { return nil }
        var read = await controller.snapshot()
        // Turned up here meanwhile: that's the level now.
        if let now = read.volume, now > 0 { store.quietedVolume = nil; return read }
        // Kept if Music didn't take it, as when it has quit: `ingest` tries again.
        if await controller.setVolume(level) == .performed { store.quietedVolume = nil; read.volume = level }
        return read
    }

    /// Ends a hand-over still waiting or on its way, and lets its last word to
    /// Music come before whatever is next.
    /// `staysSilent`: nothing is to play now, so what Music starts late is
    /// still watched for. Anything else has the volume back at once.
    private func endTheStart(staysSilent: Bool = false) async {
        startTurn += 1
        libraryWait?.cancel()
        if startingSong { await libraryWait?.value }
        if !staysSilent, let watch = lateStart {
            watch.cancel()
            await watch.value
            lateStart = nil
            await restoreMusicVolume()
        }
    }

    /// Music answers a jump or `play` before it acts on it, and a `stop` in
    /// between is lost: called off, it played the song a second later, aloud,
    /// with the phone playing on (25 December 2026, with real Music). So its
    /// volume stays at 0 for a moment longer, and a song of that album that
    /// starts by itself is stopped.
    private func stopALateStart(of album: CatalogAlbum, title: String?) {
        lateStart?.cancel()
        let controller = controller
        lateStart = Task { [weak self, lateStartWait] in
            let end = ContinuousClock.now + lateStartWait
            while ContinuousClock.now < end, !Task.isCancelled {
                let read = await controller.glance()
                if Task.isCancelled { return }
                if read.state == .playing, let track = read.track {
                    if CatalogStart.isLate(track, from: album, title: title) {
                        _ = await controller.perform(.stop)
                        self?.recordHandBack("playStation: Music started it late; stopped, unheard")
                    }
                    break   // or someone here chose something
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled, let self else { return }
            lateStart = nil
            await restoreMusicVolume()
            refresh()
        }
    }

    @ObservationIgnored private var lateStart: Task<Void, Never>?
    /// A jump has landed up to 4.5 s after Music took it. Tests shorten it.
    @ObservationIgnored var lateStartWait: Duration = .seconds(5)

    /// Nil when the album isn't here with the song, or didn't play.
    private func playAlbum(_ catalogID: String, in album: AlbumPlace, with player: any MusicRemotePlaying,
                           repeatMode: RepeatMode?, quiet: Bool = false) async -> HandOverStart? {
        // Shuffle on, Music draws from the whole library after an album's cue.
        let controller = controller
        switch await player.playAlbum(catalogID, in: album, beforeStart: { _ = await controller.setShuffle(false) }) {
        case .played(let index):
            recordHandBack("playStation: the phone's album, from song \(index + 1) of \(album.count)\(album.isShuffled ? ", in order (Music can't shuffle within an album)" : "")")
            return HandOverStart(outcome: .performed, shuffle: false, repeatMode: repeatMode, what: "the album", fromLibrary: true)
        case .notHere:
            if !quiet { recordHandBack("playStation: no album here has the song\(album.addedToLibrary == true ? " yet" : "; the song by itself instead")") }
        case .failed(let reason):
            recordHandBack("playStation: the album didn't play (\(reason)); the song by itself instead")
        }
        return nil
    }

    /// Nil when no playlist here by that name has the song, or it didn't play.
    private func playPlaylist(_ catalogID: String, in place: PlaylistPlace, with player: any MusicRemotePlaying,
                              repeatMode: RepeatMode?, quiet: Bool = false) async -> HandOverStart? {
        switch await player.play(catalogID, in: place) {
        case .played(let index):
            recordHandBack("playStation: the phone's playlist, from song \(index + 1) of \(place.count)\(place.isShuffled ? ", shuffled" : "")")
            return HandOverStart(outcome: .performed, shuffle: place.isShuffled, repeatMode: repeatMode, what: "the playlist", fromLibrary: true)
        case .notHere:
            if !quiet { recordHandBack("playStation: no playlist here by that name has the song\(place.addedToLibrary == true ? " yet" : "; the song by itself instead")") }
        case .failed(let reason):
            recordHandBack("playStation: the playlist didn't play (\(reason)); the song by itself instead")
        }
        return nil
    }

    @ObservationIgnored private var libraryWait: Task<Void, Never>?
    /// True while `CatalogStart` works its way to the song.
    @ObservationIgnored private var startingSong = false
    /// The song `CatalogStart` last started, by the ID the phone gave.
    @ObservationIgnored private var startedSong: (trackID: String, catalogID: String)?
    /// Finds a song's album in Apple Music's catalogue. Nil, and only songs
    /// this Mac's library or queue has can be continued here.
    @ObservationIgnored public var catalogAlbums: (any CatalogAlbumLookup)?
    /// How long to look before answering the phone.
    @ObservationIgnored var catalogWait: Duration = .milliseconds(500)
    /// How often to look for the phone's new playlist or album. Tests shorten it.
    @ObservationIgnored var libraryPoll: Duration = .seconds(2)
    /// How long after the phone asked to look. Tests shorten it.
    @ObservationIgnored var librarySyncWait: TimeInterval = PlaylistPlace.librarySyncWait

    /// The phone added an Apple Music playlist or album to the library just
    /// before it asked: look for it here every `libraryPoll` until
    /// `librarySyncWait` after the phone asked, then play it from the song.
    /// The command has been answered already; the phone plays on meanwhile,
    /// so the seek still lands where it is. Not here in time: the station.
    /// It took 4 s to arrive on 17 November 2026.
    private func waitForTheLibrary(_ command: RemoteCommand, with player: any MusicRemotePlaying) {
        libraryWait?.cancel()
        let catalogID = command.catalogID ?? ""
        let deadline = (command.issuedAt ?? now()).addingTimeInterval(librarySyncWait)
        recordHandBack("playStation: waiting for the phone's playlist or album to reach this library")
        libraryWait = Task { [weak self] in
            guard let self else { return }
            while now() < deadline {
                try? await Task.sleep(for: libraryPoll)
                guard !Task.isCancelled else { return }
                var start: HandOverStart?
                if let place = command.playlist, place.isValid {
                    start = await playPlaylist(catalogID, in: place, with: player, repeatMode: command.repeatMode, quiet: true)
                } else if let album = command.album, album.isValid {
                    start = await playAlbum(catalogID, in: album, with: player, repeatMode: command.repeatMode, quiet: true)
                }
                guard !Task.isCancelled else { return }
                if let start {
                    await afterStart(command, start)
                    return
                }
            }
            guard !Task.isCancelled else { return }
            recordHandBack("playStation: the phone's playlist or album didn't reach this library in \(Int(librarySyncWait)) s")
            // The phone waits for the list's own song, so this is in time.
            _ = await playTheSong(for: command)
        }
    }

    /// Once Music has been told: seek to the phone's point when the song
    /// starts, and set shuffle and repeat to the phone's.
    private func afterStart(_ command: RemoteCommand, _ start: HandOverStart) async {
        if let position = command.position, let title = command.title {
            seekWhenTheStationStarts(with: title, catalogID: start.fromLibrary ? command.catalogID : nil, at: position,
                                     issuedAt: command.issuedAt ?? now(), positionIsPaused: command.positionIsPaused ?? false,
                                     shuffle: start.shuffle, repeatMode: start.repeatMode, what: start.what,
                                     command: start.fromLibrary ? command : nil)
        } else {
            if let shuffle = start.shuffle { _ = await controller.setShuffle(shuffle) }
            if let mode = start.repeatMode { _ = await controller.setRepeat(mode) }
        }
    }

    @ObservationIgnored private var stationSeek: Task<Void, Never>?
    /// How long a station may take to start before the seek is given up.
    static let stationStartWait: TimeInterval = 10
    static let stationPoll: Duration = .milliseconds(150)

    /// Continue on Mac with a song the Mac's queue didn't have: Music plays
    /// the song's station, which usually starts with the song. Once Music
    /// plays a new song, if it's that one, seek to where the phone is: the
    /// phone's position at `issuedAt`, plus the time since, as the phone
    /// plays on. Seeking here rather than from the phone saves the second or
    /// two the phone takes to see the Mac playing (16 November 2026). The
    /// ack has gone already; the relay waits only 1.2 s for it.
    ///
    /// For a playlist (`shuffle` set), Music's shuffle follows the phone's
    /// once the song plays: on, Music keeps the song and shuffles the rest
    /// (seen 17 November 2026).
    ///
    /// With `catalogID` (a start from the library), the song that starts is
    /// checked by its persistent ID against the library's songs with that
    /// catalogue ID, not by its title: an album can hold two songs of one
    /// title, and a wrong index started a neighbour (16 December 2026). A
    /// station's songs keep the title check: Music's persistent IDs for
    /// streamed songs aren't dependable (11 November 2026).
    private func seekWhenTheStationStarts(with title: String, catalogID: String? = nil, at position: TimeInterval, issuedAt: Date,
                                          positionIsPaused: Bool = false, shuffle: Bool? = nil, repeatMode: RepeatMode? = nil,
                                          what: String = "the library", command: RemoteCommand? = nil) {
        let before = snapshot?.track?.persistentID ?? snapshot?.track?.title
        let player = remote as? any MusicRemotePlaying
        let began = now()
        stationSeek?.cancel()
        stationSeek = Task { [weak self] in
            guard let self else { return }
            var expected: Set<String> = []
            if let catalogID, let player { expected = await player.persistentIDs(forCatalogID: catalogID) }
            let deadline = now().addingTimeInterval(Self.stationStartWait)
            while now() < deadline, !Task.isCancelled {
                try? await Task.sleep(for: Self.stationPoll)
                let read = await controller.snapshot()
                guard read.state == .playing, let track = read.track, (track.persistentID ?? track.title) != before else { continue }
                // The seek first: setting shuffle can take Music a second or
                // more, and the phone seeks itself if the Mac is slow (17
                // November 2026).
                let isTheSong = if !expected.isEmpty, let id = track.persistentID?.uppercased() {
                    expected.contains(id)
                } else {
                    track.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                }
                if isTheSong {
                    // A paused phone isn't moving on: seek to where it stopped.
                    let target = positionIsPaused ? position + 0.2 : position + max(0, now().timeIntervalSince(issuedAt)) + 0.2
                    if track.duration <= 0 || target < track.duration - 2 {
                        _ = await controller.seek(to: target)
                        recordHandBack("playStation: \(what) starts with the song; seek to \(Int(target)) s")
                    }
                } else if !expected.isEmpty {
                    // Not left playing over the phone's own.
                    _ = await controller.perform(.pause)
                    recordHandBack("playStation: \(what) started another song, not the one asked for; paused")
                    if let command, !Task.isCancelled { _ = await playTheSong(for: command, since: began) }
                    refresh()
                    return
                } else {
                    _ = await controller.perform(.pause)
                    recordHandBack("playStation: \(what) started another song; paused")
                    if let command, !Task.isCancelled { _ = await playTheSong(for: command, since: began) }
                    refresh()
                    return
                }
                // Say so now rather than at the next poll, up to 2 s away: the
                // phone checks the Mac's position soon after and seeks itself
                // if it hasn't moved (soak test, 19 November 2026).
                refresh()
                if let shuffle { _ = await controller.setShuffle(shuffle) }
                if let repeatMode { _ = await controller.setRepeat(repeatMode) }
                refresh()
                return
            }
        }
    }

    /// For the phone's Continue Listening status: whether this Mac is
    /// connected to Music as a remote (added 16 November 2026).
    private func musicConnection() async -> MusicConnection {
        guard let remote else { return .notConnected }
        return await remote.isForgottenByMusic ? .forgotten : .connected
    }

    private func sendCurrentState() async {
        if let message = publisher.lastSent {
            await uploadAhead(message)
            await send(.state(message))   // same revision: a re-send, not a change
        } else {
            await ingest(await monitor.read(.start), trigger: .start)
        }
    }

    /// Music's own artwork; failing that, when Music has none at all, the
    /// catalogue's. A failed read from Music is retried, not replaced.
    private func artworkID(for snapshot: MusicSnapshot) async -> String? {
        guard let track = snapshot.track else {
            artwork = nil
            return nil
        }
        if shownTrack?.id != track.trackID {
            if let shown = shownTrack, let art = artwork {
                previousArtwork = (shown.id, shown.album, shown.albumKey, art.artworkID)
            }
            shownTrack = (track.trackID, track.album, Self.albumKey(track), now())
        }
        let processed: ProcessedArtwork?
        switch await musicArtwork(for: track) {
        case .found(let art): processed = art
        case .none:
            switch await remoteArtwork(for: track) {
            case .found(let art): processed = art
            case .waiting: processed = nil
            case .notThere: processed = catalogArtwork(for: track)
            }
        case .unavailable: processed = nil
        }
        artwork = processed
        return processed?.artworkID
    }

    private enum MusicArtwork {
        case found(ProcessedArtwork)
        /// Music reports no artwork for the track.
        case none
        /// Music has artwork that couldn't be read or decoded this time.
        case unavailable
    }

    private func musicArtwork(for track: MusicTrack) async -> MusicArtwork {
        let key = track.trackID
        if let entry = artworkByTrack[key], entry.artworkCount == track.artworkCount,
           entry.failedAt.map({ now().timeIntervalSince($0) < 30 }) ?? true {
            if let art = entry.artwork { return .found(art) }
            return entry.failedAt == nil ? .none : .unavailable
        }
        guard track.artworkCount > 0 else {
            artworkByTrack[key] = ArtworkEntry(artworkCount: 0)
            return .none
        }
        if let shown = shownTrack, shown.id == key, now().timeIntervalSince(shown.since) < artworkSettle {
            readAgain(key, after: artworkSettle - now().timeIntervalSince(shown.since))
            // Songs from one album share artwork, so the previous song's stands
            // in until Music's can be trusted. Not cached: that read replaces it.
            if let previous = previousArtwork, previous.trackID != key, let album = shown.albumKey,
               previous.albumKey == album, let art = artworkByID[previous.artworkID] {
                return .found(art)
            }
            return .unavailable   // not read, not cached: too soon to trust
        }
        let started = now()
        let result = await controller.artwork()
        guard case .image(let bytes, let pid, let type) = result else {
            if case .noArtwork = result {
                artworkByTrack[key] = ArtworkEntry(artworkCount: track.artworkCount)
                return .none
            }
            artworkByTrack[key] = ArtworkEntry(artworkCount: track.artworkCount, failedAt: now())
            record("artwork unavailable: \(result)")
            return .unavailable
        }
        guard pid == track.persistentID else {
            record("artwork belonged to another track; will retry")
            return .unavailable
        }
        let processed = await Task.detached(priority: .utility) { ArtworkProcessor.process(bytes) }.value
        if let processed, isStale(processed, for: track) {
            if let shown = shownTrack, now().timeIntervalSince(shown.since) < Self.staleArtworkWindow {
                record("artwork matches the previous track's; will read it again")
                readAgain(key, after: Self.staleArtworkRetry)
                return .unavailable   // not cached: the next read tries again
            }
            record("artwork still matches the previous track's; using the catalogue instead")
            artworkByTrack[key] = ArtworkEntry(artworkCount: track.artworkCount)
            return .none
        }
        if artworkByTrack.count > 64 { artworkByTrack.removeAll() }
        if artworkByID.count > 64 { artworkByID.removeAll() }
        artworkByTrack[key] = ArtworkEntry(artworkCount: track.artworkCount, artwork: processed,
                                           failedAt: processed == nil ? now() : nil)
        guard let processed else {
            record("artwork bytes could not be decoded (\(bytes.count) bytes, '\(type)')")
            return .unavailable
        }
        artworkByID[processed.artworkID] = processed
        let ms = Int(now().timeIntervalSince(started) * 1000)
        record("artwork \(processed.artworkID.prefix(12))… \(bytes.count) bytes '\(type)' \(processed.sourceFormat) → \(processed.descriptor.byteCount) byte JPEG, \(ms) ms")
        return .found(processed)
    }

    private enum RemoteArtwork {
        case found(ProcessedArtwork)
        /// Asked; the answer isn't in yet. A fresh read follows it.
        case waiting
        /// Not paired, or Music has none there either: try the catalogue.
        case notThere
    }

    /// Music's own artwork over its remote protocol, for a track AppleScript
    /// reports none for: songs streamed from Apple Music without being in the
    /// library, which would otherwise take the catalogue's. Asked once per
    /// track; an answer slower than `remoteWait` is picked up by a fresh read,
    /// so the state never waits long for it.
    private func remoteArtwork(for track: MusicTrack) async -> RemoteArtwork {
        guard let remote else { return .notThere }
        let key = track.trackID
        let task: Task<ProcessedArtwork?, Never>
        switch remoteArtworkByTrack[key] {
        case .found(let art)?:
            artworkByID[art.artworkID] = art   // may have been trimmed since
            return .found(art)
        case .missing(let retryAt)? where now() < retryAt:
            return .notThere
        case .asking(let pending)?:
            task = pending
        case .missing?, nil:
            if remoteArtworkByTrack.count > 64 { remoteArtworkByTrack.removeAll() }
            task = Task.detached(priority: .utility) {
                guard let bytes = await remote.artwork(for: track) else { return nil }
                return ArtworkProcessor.process(bytes)
            }
            remoteArtworkByTrack[key] = .asking(task)
            Task { [weak self] in
                _ = await task.value
                guard let self, self.snapshot?.track?.trackID == key else { return }
                self.refresh()
            }
        }
        guard let answer = await Self.waitAtMost(Self.remoteWait, { await task.value }) else { return .waiting }
        guard let art = answer, !isStale(art, for: track) else {
            remoteArtworkByTrack[key] = .missing(retryAt: now().addingTimeInterval(answer == nil ? Self.remoteArtworkRetry : Self.staleArtworkRetry))
            if answer != nil { readAgain(key, after: Self.staleArtworkRetry) }
            return answer == nil ? .notThere : .waiting
        }
        remoteArtworkByTrack[key] = .found(art)
        artworkByID[art.artworkID] = art
        record("artwork \(art.artworkID.prefix(12))… from Music's remote protocol")
        Self.artworkLog.info("artwork \(art.artworkID.prefix(12), privacy: .public)… from Music's remote protocol")
        return .found(art)
    }

    /// The album a track's artwork belongs to: its name and album artist (or
    /// artist, as streamed tracks report no album artist). Nil without a name.
    static func albumKey(_ track: MusicTrack) -> String? {
        guard !track.album.isEmpty else { return nil }
        let artist = track.albumArtist.flatMap { $0.isEmpty ? nil : $0 } ?? track.artist
        return "\(track.album)\u{1F}\(artist)"
    }

    /// One more read of the track, `after` seconds from now: once Music has had
    /// time to settle on the new track's artwork, or to stop handing out the old.
    private func readAgain(_ key: String, after delay: TimeInterval) {
        settleRead?.cancel()
        let wait = max(0, delay) + 0.05
        settleRead = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self, self.snapshot?.track?.trackID == key else { return }
            self.monitor.requestRead(.poll)
        }
    }

    /// The previous track's image, from another album, moments after a skip:
    /// Music hasn't switched it yet. The same album legitimately shares art.
    private func isStale(_ art: ProcessedArtwork, for track: MusicTrack) -> Bool {
        guard let previous = previousArtwork, previous.trackID != track.trackID,
              previous.artworkID == art.artworkID, previous.album != track.album,
              let shown = shownTrack else { return false }
        return shown.id == track.trackID
    }

    /// The catalogue's art for a track Music has none for. Looked up once per
    /// track, off the serial chain, so the state isn't held up waiting for it;
    /// when it arrives a fresh read follows, and that read carries it.
    private func catalogArtwork(for track: MusicTrack) -> ProcessedArtwork? {
        guard let artworkLookup, !track.title.isEmpty, !track.artist.isEmpty else { return nil }
        let key = track.trackID
        switch catalogArtwork[key] {
        case .found(let art):
            artworkByID[art.artworkID] = art   // may have been trimmed since
            return art
        case .pending:
            return nil
        case .missing(let retryAt) where now() < retryAt:
            return nil
        case .missing, nil:
            break
        }
        if catalogArtwork.count > 128 { catalogArtwork = catalogArtwork.filter { if case .pending = $0.value { true } else { false } } }
        catalogArtwork[key] = .pending
        let query = CatalogQuery(title: track.title, artist: track.artist, album: track.album, duration: track.duration)
        Task { [weak self] in
            let outcome: Result<Data?, any Error>
            do { outcome = .success(try await artworkLookup.artwork(for: query)) } catch { outcome = .failure(error) }
            var processed: ProcessedArtwork?
            if case .success(let bytes?) = outcome {
                processed = await Task.detached(priority: .utility) { ArtworkProcessor.process(bytes) }.value
            }
            self?.finishCatalogLookup(key: key, title: track.title, outcome: outcome, processed: processed)
        }
        return nil
    }

    private func finishCatalogLookup(key: String, title: String, outcome: Result<Data?, any Error>, processed: ProcessedArtwork?) {
        switch outcome {
        case .failure(let error):
            catalogArtwork[key] = .missing(retryAt: now().addingTimeInterval(Self.catalogRetryAfterFailure))
            record("catalogue artwork lookup failed for \(title): \(error)", logged: "catalogue artwork lookup failed: \(Self.brief(error))")
        case .success(nil):
            catalogArtwork[key] = .missing(retryAt: now().addingTimeInterval(Self.catalogRetryAfterNoMatch))
            record("no catalogue artwork matches \(title)", logged: "no catalogue artwork matches <song>")
        case .success(.some(let bytes)):
            guard let processed else {
                catalogArtwork[key] = .missing(retryAt: now().addingTimeInterval(Self.catalogRetryAfterNoMatch))
                record("catalogue artwork for \(title) could not be decoded (\(bytes.count) bytes)",
                       logged: "catalogue artwork for <song> could not be decoded (\(bytes.count) bytes)")
                return
            }
            catalogArtwork[key] = .found(processed)
            artworkByID[processed.artworkID] = processed
            record("catalogue artwork \(processed.artworkID.prefix(12))… for \(title): \(bytes.count) bytes → \(processed.descriptor.byteCount) byte JPEG",
                   logged: "catalogue artwork \(processed.artworkID.prefix(12))… for <song>: \(bytes.count) bytes → \(processed.descriptor.byteCount) byte JPEG")
            if snapshot?.track?.trackID == key { monitor.requestRead(.poll) }
        }
    }

    private func serveArtwork(_ id: String) async {
        guard let art = artworkByID[id] else {
            await send(.error(ProtocolError(.artworkUnavailable, message: id)))
            return
        }
        do {
            try await transport.uploadArtwork(art.image, descriptor: art.descriptor)
            uploadedArtwork.insert(id)
            await send(.artwork(art.descriptor))
        } catch {
            record("artwork upload failed: \(error)", logged: "artwork upload failed: \(Self.brief(error))")
        }
    }

    /// Uploads the artwork a state names before the state goes out. iOS gives
    /// the phone's extension about a second after each update, and a fetch
    /// that waits on an upload the relay asked for only then ran out of time:
    /// the image never arrived (seen on an iPhone, 11 Nov 2026).
    private func uploadAhead(_ message: PlaybackMessage) async {
        guard connection.phase == .connected, let id = message.track?.artworkID,
              !uploadedArtwork.contains(id), let art = artworkByID[id] else { return }
        let transport = self.transport
        let image = art.image, descriptor = art.descriptor
        let outcome = await Self.waitAtMost(Self.uploadAheadLimit) { () -> String? in
            do {
                try await transport.uploadArtwork(image, descriptor: descriptor)
                return nil
            } catch {
                return String(describing: error)
            }
        }
        switch outcome {
        case .some(nil):
            if uploadedArtwork.count > 64 { uploadedArtwork.removeAll() }
            uploadedArtwork.insert(id)
            await send(.artwork(descriptor))
        case .some(let error?):
            // Its text can carry the relay's address: left out of the system log.
            record("artwork upload failed: \(error)", logged: "artwork upload failed")
        case nil:
            record("artwork upload still going after \(Self.uploadAheadLimit); sending the state anyway")
        }
    }

    /// `work`'s result, or nil once `limit` passes; the work carries on.
    static func waitAtMost<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async -> T) async -> T? {
        let pending = OSAllocatedUnfairLock<CheckedContinuation<T?, Never>?>(initialState: nil)
        let settle: @Sendable (T?) -> Void = { value in
            let waiting = pending.withLock { continuation -> CheckedContinuation<T?, Never>? in
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: value)
        }
        return await withCheckedContinuation { continuation in
            pending.withLock { $0 = continuation }
            Task { settle(await work()) }
            Task {
                try? await Task.sleep(for: limit)
                settle(nil)
            }
        }
    }

    /// A newer Mac app the updater has found (16 December 2026), for the
    /// phone's "an update is available". Nil when there's none.
    public private(set) var availableUpdate: String?
    /// Whether the updater has said anything since launch, so a reconnect
    /// repeats it, and a first "none" clears what an older version reported.
    private var updaterReported = false

    /// The app's updater says what it found; the relay hears of any change.
    /// Before the relay is connected, the welcome says it instead (seen in the
    /// update test, 16 December 2026: the first check finishes before the
    /// socket is up, and the send failed).
    public func reportAvailableUpdate(_ version: String?) {
        guard !updaterReported || version != availableUpdate else { return }
        updaterReported = true
        availableUpdate = version
        guard connection.phase == .connected else { return }
        Task { [weak self] in
            await self?.serial { [weak self] in await self?.send(.updateStatus(available: version)) }
        }
    }

    private func send(_ frame: MacFrame) async {
        do {
            try await transport.send(frame)
        } catch {
            record("not sent (\(error)): \(frame.summary)", logged: "not sent (\(Self.brief(error))): \(frame.summary.prefix { $0 != " " })")
        }
    }

    private func connectionChanged(_ status: ConnectionStatus) {
        connection = status
        if status.phase != .connected { uploadedArtwork.removeAll() }
        if status.phase == .failed, let code = status.error?.code, code == .unauthorized || code == .pairingRevoked {
            pairedPhone = nil
            pairRequests.removeAll()
            record("relay refused this Mac's credential (\(code)); registering again")
            onCredentialsRejected?()
        }
        record("connection \(status.phase.rawValue)\(status.peerName.map { " to \($0)" } ?? "")",
               logged: "connection \(status.phase.rawValue)")
    }

    // MARK: Serial chain

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task { await previous?.value; await work() }
    }

    private func serial<T: Sendable>(_ work: @escaping @MainActor () async -> T) async -> T {
        let previous = tail
        let task = Task { await previous?.value; return await work() }
        tail = Task { _ = await task.value }
        return await task.value
    }

    /// Continue from iPhone's steps also go to the system log, for following
    /// one end to end: `log stream --predicate 'category == "hand-back"'`.
    /// Only steps and statuses, never what's playing.
    private static let handBackLog = Logger(subsystem: "com.alistairmerritt.MusicStandBy.Mac", category: "hand-back")

    /// Each read of Music's queue, for following what Continue on iPhone
    /// can take: `log stream --predicate 'category == "queue"'`. Counts only,
    /// never what's playing (added 15 Nov 2026).
    private static let queueLog = Logger(subsystem: "com.alistairmerritt.MusicStandBy.Mac", category: "queue")

    private static func logQueue(_ queue: RemoteQueue?, read duration: Duration) {
        let ms = Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
        guard let queue else {
            queueLog.log("read in \(ms, privacy: .public) ms: no answer from Music")
            return
        }
        let withID = queue.upNext.filter { $0.catalogID != nil }.count
        queueLog.log("read in \(ms, privacy: .public) ms: song \(queue.catalogID == nil ? "without" : "with", privacy: .public) a catalogue ID; Up Next \(queue.upNext.count, privacy: .public), \(withID, privacy: .public) with one; from \(queue.sourceSummary, privacy: .public); repeat \(queue.repeatMode?.rawValue ?? "-", privacy: .public)")
    }

    private func recordHandBack(_ text: String) {
        Self.handBackLog.log("\(text, privacy: .public)")
        remember(text)
    }

    /// Every event also goes to macOS's own log, for diagnosing everyday use
    /// (6 December 2026): `log stream --predicate 'category == "events"'`.
    /// Song titles, the phone's name and the relay's address stay out of it:
    /// an event that names one passes `logged`, the same text without it. macOS drops these lines after
    /// hours to days; nothing is kept by the app beyond the last 100 in memory.
    private static let eventLog = Logger(subsystem: "com.alistairmerritt.MusicStandBy.Mac", category: "events")

    private func record(_ text: String, logged: String? = nil) {
        Self.eventLog.log("\(logged ?? text, privacy: .public)")
        remember(text)
    }

    /// An error's domain and code: its full text can carry a URL, with a
    /// search term or the relay's address in it.
    private static func brief(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }

    private func remember(_ text: String) {
        eventCount += 1
        let event = CompanionEvent(id: eventCount, date: now(), text: text)
        events.append(event)
        if events.count > 100 { events.removeFirst(events.count - 100) }
        onEvent?(event)
    }
}

public struct CompanionEvent: Identifiable, Equatable, Sendable {
    public let id: Int
    public let date: Date
    public let text: String
}

extension MusicCommand {
    /// Nil for a kind that carries a value (`seek`, `setVolume`,
    /// `selectOutput`): those are `MusicController`'s own methods.
    public init?(_ kind: CommandKind) {
        switch kind {
        case .play: self = .play
        case .pause: self = .pause
        case .next: self = .next
        case .previous: self = .previous
        case .seek, .setVolume, .selectOutput, .playStation, .playQueueItem, .setShuffle, .setRepeat, .clearUpNext: return nil
        }
    }
}

extension RemoteCommand {
    /// `kind` and its value, for logs: "seek 120.5", "setVolume 0.40", "next".
    public var summary: String {
        switch kind {
        case .seek: "seek \(position.map { String(format: "%.1f", $0) } ?? "-")"
        case .setVolume: "setVolume \(level.map { String(format: "%.2f", $0) } ?? "-")"
        case .selectOutput: "selectOutput \(outputID ?? "-")"
        case .playStation:
            "playStation \(catalogID ?? "-")\(playlist != nil ? " in a playlist" : album != nil ? " in an album" : shuffledLibrary == true ? " in the library, shuffled" : station != nil ? " on a station" : "")\(repeatMode.map { ", repeat \($0)" } ?? "")"
        // The index, never the title: logs carry no names.
        case .playQueueItem: "playQueueItem \(queueIndex.map(String.init) ?? "-")"
        case .setShuffle: "setShuffle \(shuffle.map { $0 ? "on" : "off" } ?? "-")"
        case .setRepeat: "setRepeat \(repeatMode?.rawValue ?? "-")"
        case .clearUpNext: "clearUpNext"
        case .play, .pause, .next, .previous: kind.rawValue + (reason.map { " (\($0))" } ?? "")
        }
    }
}

/// A Continue from iPhone request, as the menu shows it.
/// The person's answer to the library question at the Mac.
public struct LibraryDialogAnswer: Equatable, Sendable {
    /// `.add` or `.station`.
    public var choice: HandBackLibraryChoice
    public var remember: Bool

    public init(choice: HandBackLibraryChoice, remember: Bool) {
        self.choice = choice
        self.remember = remember
    }
}

public struct HandBackProgress: Equatable, Sendable {
    public var id: UUID
    /// The latest word from the relay or the phone; nil until the first.
    public var status: HandBackStatus?
    /// Nothing final came within `Companion.handBackTimeout`.
    public var timedOut = false
    /// The playlist or album the phone asks about, with its library statuses.
    public var item: HandBackLibraryItem?
    /// What the request told the phone about the library: `add` or
    /// `station` once the person has answered the dialog.
    public var library: HandBackLibraryChoice?
    /// The library dialog is open for this request: the request has its
    /// answer from the phone, but the hand-over waits on the person.
    public var askingYou = false
    /// Nothing was sent because this Mac isn't connected to the relay: the
    /// Mac is the one that's offline, not the phone (14 December 2026).
    public var macOffline = false

    public init(id: UUID, status: HandBackStatus? = nil, timedOut: Bool = false, library: HandBackLibraryChoice? = nil,
                item: HandBackLibraryItem? = nil, askingYou: Bool = false, macOffline: Bool = false) {
        self.id = id
        self.status = status
        self.timedOut = timedOut
        self.library = library
        self.item = item
        self.askingYou = askingYou
        self.macOffline = macOffline
    }

    /// Still under way, for the menu: no answer yet, or the dialog is open.
    public var isWaiting: Bool { !isFinished || askingYou }

    /// No more is coming: an answer, or the wait ran out.
    public var isFinished: Bool { timedOut || (status?.isFinal ?? false) }

    /// One line for the menu and the Shortcuts action. Nil for a status this
    /// build doesn't know.
    public var message: String? {
        if macOffline { return "This Mac isn’t connected, so your iPhone couldn’t be asked. Check that this Mac is online." }
        if timedOut { return "Your iPhone didn’t answer. Try again." }
        if askingYou { return "Waiting for your choice…" }
        if library == .add, status == .working { return "Adding it to your library…" }
        switch status {
        case nil, .asked?: return "Asking your iPhone…"
        case .notified?: return "Answer the notification on your iPhone or Apple Watch."
        case .working?: return "Your iPhone is handing over…"
        case .done?: return "Continuing here…"
        case .nothingPlaying?: return "Nothing is playing on your iPhone."
        case .notInQueue?: return "The song on your iPhone isn’t in this Mac’s queue."
        case .failed?: return "Couldn’t continue here. Try again."
        case .unreachable?: return "Couldn’t reach your iPhone."
        case .needsLibraryChoice?: return "Choose whether to add it to your library, then try again."
        case .libraryAddFailed?: return "Couldn’t add it to your library."
        case .cancelled?: return "Cancelled. Nothing was moved."
        default: return nil
        }
    }
}

extension MacFrame {
    /// One line for logs.
    public var summary: String {
        switch self {
        case .hello(let hello): "hello \(hello.device.name)"
        case .state(let m): "state r\(m.revision) \(m.state.rawValue) \(m.track?.title ?? "-")"
        case .ack(let a): "ack \(a.commandID) \(a.accepted)"
        case .artwork(let a): "artwork \(a.artworkID.prefix(12))…"
        case .goodbye(let reason): "goodbye \(reason)"
        case .pairDecision(_, let approved): "pair-decision \(approved)"
        case .handBackRequest(let id, let library, _): "hand-back-request \(id)\(library.map { " library \($0)" } ?? "")"
        case .updateStatus(let available): "update-status \(available ?? "none")"
        case .error(let e): "error \(e.code)"
        case .unknown(let type): "unknown \(type)"
        }
    }
}
