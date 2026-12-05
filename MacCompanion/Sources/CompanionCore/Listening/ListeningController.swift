import Foundation
import Observation

/// What the companion tells listening about each read of Music.
@MainActor
public protocol ListeningObserver: AnyObject {
    /// Every good read, with the song's Apple Music ID and artwork when known.
    func observe(_ snapshot: MusicSnapshot, catalogID: String?, artwork: ProcessedArtwork?)
    /// Continue on Mac is about to start music handed back from the iPhone.
    func handoverBegins(at date: Date)
}

/// Listening on this Mac (6 December 2026): the private history and
/// ListenBrainz, each off unless turned on, and each without the other.
///
/// While both are off, the companion doesn't call this at all
/// (`Companion.listening` is nil): nothing is read, counted, saved or sent.
/// Only songs this Mac played count (`ListenTracker`): not what the iPhone
/// plays after Continue on iPhone, which iOS gives no way to watch.
@MainActor
@Observable
public final class ListeningController: ListeningObserver {
    public struct Settings: Codable, Equatable, Sendable {
        public var historyOn = false
        public var retention: ListeningHistory.Retention = .year
        /// The ListenBrainz account connected, by its user name.
        public var listenBrainzUser: String?
        /// Show each song on the ListenBrainz profile as it starts. Off by
        /// default: it says what's playing this minute, publicly.
        public var sendsNowPlaying = false

        public init() {}

        /// Each field as saved, or its default: a field added later, or one
        /// that can't be read, never turns the rest off.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            historyOn = (try? container.decodeIfPresent(Bool.self, forKey: .historyOn)) ?? false
            retention = (try? container.decodeIfPresent(ListeningHistory.Retention.self, forKey: .retention)) ?? .year
            listenBrainzUser = (try? container.decodeIfPresent(String.self, forKey: .listenBrainzUser)) ?? nil
            sendsNowPlaying = (try? container.decodeIfPresent(Bool.self, forKey: .sendsNowPlaying)) ?? false
        }
    }

    /// ListenBrainz, as Settings shows it.
    public enum Service: Equatable, Sendable {
        case off
        case upToDate
        case sending
        /// Listens waiting; tried again at `until` when known.
        case waiting(count: Int, until: Date?)
        /// The token no longer works (reset, or the account paused).
        case needsToken
    }

    public enum ConnectResult: Equatable, Sendable {
        case connected
        case invalid
        case unreachable
        case couldNotSave
    }

    public private(set) var settings: Settings
    public private(set) var service: Service = .off
    /// Listens counted for the account and not yet sent, in any state:
    /// Settings names them wherever they could be lost.
    public private(set) var waiting = 0
    /// Counts changes to the history, so an open window shows them.
    public private(set) var historyChanges = 0

    public var isActive: Bool { settings.historyOn || settings.listenBrainzUser != nil }

    @ObservationIgnored public let history: ListeningHistory
    @ObservationIgnored private var tracker: ListenTracker
    @ObservationIgnored private var ledger: ListenLedger {
        didSet { if waiting != ledger.pending.count { waiting = ledger.pending.count } }
    }
    @ObservationIgnored private var submitter: ScrobbleSubmitter?
    /// Which submitter's changes count: one replaced or disconnected may
    /// still finish a request.
    @ObservationIgnored private var serviceGeneration = 0
    @ObservationIgnored private let file: ListeningFile
    @ObservationIgnored private let tokens: any ListeningTokenStore
    @ObservationIgnored private let http: any ListeningHTTP
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let appVersion: String
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var lastSaved: Date?
    @ObservationIgnored private var lastPruned: Date?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private weak var companion: Companion?
    @ObservationIgnored private var lastNowPlaying: (trackID: String, at: Date)?
    /// The song now playing's artwork, for its cover in the history.
    @ObservationIgnored private var cover: (trackID: String, artwork: ProcessedArtwork)?

    static let settingsKey = "listening.settings"
    /// While a song plays on, the play in progress is saved this often.
    static let saveEvery: TimeInterval = 60
    /// A song resumed within this long isn't shown as playing now again.
    static let nowPlayingAgainAfter: TimeInterval = 300
    /// Listens past the time kept are dropped at launch, then this often.
    static let pruneEvery: TimeInterval = 86_400

    public init(folder: URL, tokens: any ListeningTokenStore, http: any ListeningHTTP, defaults: UserDefaults = .standard,
                appVersion: String, now: @escaping @Sendable () -> Date = Date.init) {
        let settings = (defaults.data(forKey: Self.settingsKey)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
        let file = ListeningFile(url: folder.appendingPathComponent("listening.json"))
        let isActive = settings.historyOn || settings.listenBrainzUser != nil
        let contents = isActive ? file.load() : nil
        self.settings = settings
        self.file = file
        self.history = ListeningHistory(folder: folder.appendingPathComponent("History", isDirectory: true))
        self.tokens = tokens
        self.http = http
        self.defaults = defaults
        self.appVersion = appVersion
        self.now = now
        ledger = contents?.ledger ?? ListenLedger()
        tracker = ListenTracker(restoring: contents?.play)
        waiting = ledger.pending.count
        if !isActive { try? file.erase() }
        // Off is gone: turning the history off deletes it in the background,
        // so a quit straight after could leave it. It goes now instead.
        let historyFolder = history.folder
        if !settings.historyOn, FileManager.default.fileExists(atPath: historyFolder.path) {
            try? FileManager.default.removeItem(at: historyFolder)
        }
        pruneHistoryIfDue(force: true)
        if settings.listenBrainzUser != nil {
            if let token = tokens.load() {
                startService(token: token)
                enqueue { [weak self] in await self?.flush() }
            } else {
                service = .needsToken
            }
        }
    }

    /// The companion calls `observe` only while something is on.
    public func attach(to companion: Companion) {
        self.companion = companion
        companion.listening = isActive ? self : nil
    }

    // MARK: ListeningObserver

    public func observe(_ snapshot: MusicSnapshot, catalogID: String?, artwork: ProcessedArtwork?) {
        guard isActive else { return }
        if let trackID = snapshot.track?.trackID {
            if let artwork { cover = (trackID, artwork) } else if cover?.trackID != trackID { cover = nil }
        }
        let before = tracker.play
        let events = tracker.observe(ListenTracker.Observation(snapshot, catalogID: catalogID))
        for event in events {
            switch event {
            case .nowPlaying(let track): sendNowPlaying(track)
            case .listened(let listen): count(listen)
            }
        }
        let after = tracker.play
        let changed = before?.track.trackID != after?.track.trackID || before?.startedAt != after?.startedAt
            || before?.wasPlaying != after?.wasPlaying || before?.counted != after?.counted
        saveIfDue(force: !events.isEmpty || changed)
    }

    public func handoverBegins(at date: Date) {
        guard isActive else { return }
        tracker.handoverBegins(at: date)
    }

    // MARK: Settings

    public func setHistory(_ on: Bool) {
        guard settings.historyOn != on else { return }
        settings.historyOn = on
        persist()
        if !on {
            // Off is gone: what was kept is deleted, as Settings says.
            enqueue { [weak self] in
                guard let self else { return }
                try? await history.erase()
                historyChanges += 1
            }
        }
        activityChanged()
    }

    public func setRetention(_ retention: ListeningHistory.Retention) {
        guard settings.retention != retention else { return }
        settings.retention = retention
        persist()
        pruneHistoryIfDue(force: true)
        historyChanges += 1
    }

    public func setSendsNowPlaying(_ on: Bool) {
        settings.sendsNowPlaying = on
        persist()
    }

    /// The history, oldest first, without listens past their time.
    public func loadHistory() async -> [ListeningHistory.Entry] {
        guard settings.historyOn else { return [] }
        return await history.load(now: now(), retention: settings.retention)
    }

    public func clearHistory() async {
        try? await history.erase()
        historyChanges += 1
    }

    /// Checks the token with ListenBrainz, keeps it in the Keychain and
    /// starts sending. Listens heard before connecting aren't sent.
    public func connect(token: String) async -> ConnectResult {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        switch await ListenBrainz.check(token: token, http: http, appVersion: appVersion) {
        case .invalid: return .invalid
        case .unreachable: return .unreachable
        case .valid(let name):
            do { try tokens.save(token) } catch { return .couldNotSave }
            if let submitter { ledger = await submitter.ledger }
            // Listens waiting were for the account connected before; another
            // account doesn't get them.
            if let previous = settings.listenBrainzUser, previous != name { ledger.dropPending() }
            settings.listenBrainzUser = name
            persist()
            startService(token: token)
            activityChanged()
            enqueue { [weak self] in await self?.flush() }
            return .connected
        }
    }

    /// Forgets the token and the account. Listens waiting to be sent are
    /// dropped: they were for that account.
    public func disconnect() async {
        retry?.cancel()
        if let submitter { ledger = await submitter.ledger }
        submitter = nil
        serviceGeneration += 1
        ledger.dropPending()
        tokens.delete()
        settings.listenBrainzUser = nil
        persist()
        service = .off
        activityChanged()
    }

    /// Quitting: the play in progress is saved, so a relaunch carries it on.
    public func saveNow() {
        saveIfDue(force: true)
    }

    /// For tests: waits for counting, saving and sending under way.
    func settle() async {
        while let current = work {
            await current.value
            if work == current { break }
        }
    }

    // MARK: Private

    private func activityChanged() {
        if !isActive {
            // Nothing on: nothing kept about what's playing either.
            tracker = ListenTracker()
            ledger = ListenLedger()
            lastSaved = nil
            try? file.erase()
        } else {
            saveIfDue(force: true)
        }
        companion?.listening = isActive ? self : nil
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: Self.settingsKey) }
    }

    private func startService(token: String) {
        serviceGeneration += 1
        let generation = serviceGeneration
        let provider = ListenBrainz(token: token, http: http, appVersion: appVersion, now: now)
        submitter = ScrobbleSubmitter(provider: provider, ledger: ledger, now: now) { [weak self] ledger in
            Task { @MainActor in self?.submitterChanged(ledger, generation: generation) }
        }
        service = ledger.pending.isEmpty ? .upToDate : .waiting(count: ledger.pending.count, until: nil)
    }

    private func submitterChanged(_ ledger: ListenLedger, generation: Int) {
        guard generation == serviceGeneration else { return }
        self.ledger = ledger
        saveIfDue(force: true)
    }

    private func count(_ listen: Listen) {
        let keepsHistory = settings.historyOn
        let art = cover?.trackID == listen.track.trackID ? cover?.artwork : nil
        enqueue { [weak self] in
            guard let self else { return }
            let added: Bool
            if let submitter {
                added = await submitter.record(listen)
            } else {
                // The submitter prunes its own; without one, this keeps the
                // record of what was counted to the last 14 days. With an
                // account whose token is missing, listens wait for a new one.
                ledger.prune(now: now())
                added = ledger.add(listen, queue: settings.listenBrainzUser != nil)
                saveIfDue(force: true)
            }
            guard added else { return }
            if keepsHistory, settings.historyOn {
                try? await history.append(ListeningHistory.Entry(listen, artworkID: art?.artworkID), artwork: art?.image)
                historyChanges += 1
                pruneHistoryIfDue()
            }
            await flush()
        }
    }

    private func sendNowPlaying(_ track: ListenTrack) {
        guard settings.sendsNowPlaying, let submitter else { return }
        if let last = lastNowPlaying, last.trackID == track.trackID, now().timeIntervalSince(last.at) < Self.nowPlayingAgainAfter { return }
        lastNowPlaying = (track.trackID, now())
        Task { await submitter.nowPlaying(track) }
    }

    private func flush() async {
        guard let submitter else { return }
        let generation = serviceGeneration
        await submitter.flush()
        guard generation == serviceGeneration else { return }
        let count = await submitter.ledger.pending.count
        switch await submitter.status {
        case .idle: service = count == 0 ? .upToDate : .waiting(count: count, until: nil)
        case .sending: service = .sending
        case .waiting(let until):
            service = .waiting(count: count, until: until)
            retryAt(until)
        case .needsSignIn: service = .needsToken
        }
    }

    private func retryAt(_ date: Date) {
        retry?.cancel()
        let delay = max(1, date.timeIntervalSince(now()))
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.enqueue { [weak self] in await self?.flush() }
        }
    }

    /// Keep Songs For holds without the history being opened: listens past
    /// it are dropped at launch, on changing it, and once a day.
    private func pruneHistoryIfDue(force: Bool = false) {
        guard settings.historyOn, settings.retention.interval != nil else { return }
        let time = now()
        if !force, let lastPruned, time.timeIntervalSince(lastPruned) < Self.pruneEvery { return }
        lastPruned = time
        let retention = settings.retention
        enqueue { [weak self] in
            await self?.history.prune(now: time, retention: retention)
        }
    }

    private func saveIfDue(force: Bool) {
        guard isActive else { return }
        let time = now()
        if !force, let lastSaved, time.timeIntervalSince(lastSaved) < Self.saveEvery { return }
        lastSaved = time
        try? file.save(ListeningFile.Contents(ledger: ledger, play: tracker.play))
    }

    /// One thing at a time, in order: a listen is counted before the next
    /// one, and sending never overlaps itself.
    private func enqueue(_ job: @escaping @MainActor () async -> Void) {
        let previous = work
        work = Task { @MainActor in
            await previous?.value
            await job()
        }
    }
}
