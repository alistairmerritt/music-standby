import Foundation
import Observation
import os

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
    /// Counting, the history and turning things off, in order. Nothing on
    /// it waits for the network.
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Sending, apart: a slow or hung request holds up nothing else.
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    /// Listens counted here and not yet handed to the submitter: kept when
    /// its copy of the ledger arrives, so none is lost in between.
    @ObservationIgnored private var unrecorded: [Listen] = []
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
    /// Writes `listening.json` off the main thread, in order. Shared, so a
    /// controller made later (a relaunch, in tests) reads what was written.
    static let disk = DispatchQueue(label: "com.alistairmerritt.MusicStandBy.listening", qos: .utility)

    public init(folder: URL, tokens: any ListeningTokenStore, http: any ListeningHTTP, defaults: UserDefaults = .standard,
                appVersion: String, now: @escaping @Sendable () -> Date = Date.init) {
        let settings = (defaults.data(forKey: Self.settingsKey)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
        let file = ListeningFile(url: folder.appendingPathComponent("listening.json"))
        let isActive = settings.historyOn || settings.listenBrainzUser != nil
        let contents = isActive ? Self.disk.sync { file.load() } : nil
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
        if !isActive { Self.disk.sync { try? file.erase() } }
        if isActive {
            if contents == nil, FileManager.default.fileExists(atPath: file.url.path) {
                listeningLog.error("listening.json couldn't be read: started afresh, with nothing waiting")
            }
            listeningLog.log("started: history \(settings.historyOn ? "on" : "off", privacy: .public), ListenBrainz \(settings.listenBrainzUser == nil ? "off" : "connected", privacy: .public), \(self.ledger.pending.count, privacy: .public) waiting")
        }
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
                sendSoon()
            } else {
                listeningLog.error("ListenBrainz: connected, but no token in the keychain")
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
        listeningLog.log("history turned \(on ? "on" : "off", privacy: .public)")
        if !on {
            // Off is gone: what was kept is deleted, as Settings says.
            enqueue { [weak self] in
                guard let self else { return }
                await eraseHistory()
            }
        }
        activityChanged()
    }

    public func setRetention(_ retention: ListeningHistory.Retention) {
        guard settings.retention != retention else { return }
        settings.retention = retention
        persist()
        listeningLog.log("keep songs for: \(String(describing: retention), privacy: .public)")
        pruneHistoryIfDue(force: true)
        historyChanges += 1
    }

    public func setSendsNowPlaying(_ on: Bool) {
        settings.sendsNowPlaying = on
        persist()
        listeningLog.log("show what's playing now: \(on ? "on" : "off", privacy: .public)")
    }

    /// The history, oldest first, without listens past their time.
    public func loadHistory() async -> [ListeningHistory.Entry] {
        guard settings.historyOn else { return [] }
        return await history.load(now: now(), retention: settings.retention)
    }

    /// After any listen being added: one counted a moment before isn't
    /// added back afterwards.
    public func clearHistory() async {
        enqueue { [weak self] in
            guard let self else { return }
            await eraseHistory()
        }
        await finish()
    }

    private func eraseHistory() async {
        do {
            try await history.erase()
            listeningLog.log("history deleted")
        } catch {
            listeningLog.error("history couldn't be deleted: \(error.localizedDescription, privacy: .public)")
        }
        historyChanges += 1
    }

    /// Checks the token with ListenBrainz, keeps it in the Keychain and
    /// starts sending. Listens heard before connecting aren't sent.
    public func connect(token: String) async -> ConnectResult {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        switch await ListenBrainz.check(token: token, http: http, appVersion: appVersion) {
        case .invalid:
            listeningLog.log("ListenBrainz: connect refused, token not recognised")
            return .invalid
        case .unreachable:
            listeningLog.log("ListenBrainz: connect couldn't reach ListenBrainz")
            return .unreachable
        case .valid(let name):
            do { try tokens.save(token) } catch {
                listeningLog.error("ListenBrainz: the token couldn't be saved in the keychain: \(error.localizedDescription, privacy: .public)")
                return .couldNotSave
            }
            if let old = submitter {
                // Nothing more goes with the old token, not even the rest
                // of a catch-up under way.
                await old.stop()
                adopt(await old.ledger)
            }
            retry?.cancel()
            // Listens waiting were for the account connected before; another
            // account doesn't get them.
            let switched = settings.listenBrainzUser.map { $0 != name } ?? false
            if switched {
                listeningLog.log("ListenBrainz: another account; \(self.ledger.pending.count, privacy: .public) waiting for the old one dropped")
                ledger.dropPending()
            }
            listeningLog.log("ListenBrainz: connected\(self.settings.listenBrainzUser == nil ? "" : " with a new token", privacy: .public)")
            settings.listenBrainzUser = name
            persist()
            startService(token: token)
            activityChanged()
            sendSoon()
            return .connected
        }
    }

    /// Forgets the token and the account. Listens waiting to be sent are
    /// dropped: they were for that account.
    public func disconnect() async {
        retry?.cancel()
        let old = submitter
        submitter = nil
        serviceGeneration += 1
        // Stops a catch-up under way: nothing more is sent once Disconnect
        // is confirmed. Every listen counted is in `ledger` already.
        await old?.stop()
        unrecorded = []
        listeningLog.log("ListenBrainz: disconnected; \(self.ledger.pending.count, privacy: .public) waiting dropped")
        ledger.dropPending()
        tokens.delete()
        settings.listenBrainzUser = nil
        // Asked for that account: another one starts with it off, as at
        // first (review, 6 December 2026).
        settings.sendsNowPlaying = false
        persist()
        service = .off
        activityChanged()
    }

    /// Quitting: the play in progress is saved, so a relaunch carries it
    /// on. Returns once it's written.
    public func saveNow() {
        saveIfDue(force: true)
        Self.disk.sync {}
    }

    /// Quitting: waits for a listen being recorded, and its history row,
    /// then saves. Nothing here waits for the network.
    public func finish() async {
        while let current = work {
            await current.value
            if work == current { break }
        }
        saveNow()
    }

    /// For tests: waits for counting, sending and saving under way.
    func settle() async {
        while true {
            let counting = work, sent = sending
            await counting?.value
            await sent?.value
            if work == counting, sending == sent { break }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            Self.disk.async { done.resume() }
        }
    }

    // MARK: Private

    private func activityChanged() {
        if !isActive {
            // Nothing on: nothing kept about what's playing either.
            tracker = ListenTracker()
            ledger = ListenLedger()
            unrecorded = []
            lastSaved = nil
            // In order after any save queued, and gone once this returns.
            let file = self.file
            Self.disk.sync { try? file.erase() }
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
        adopt(ledger)
        saveIfDue(force: true)
    }

    /// The submitter's copy of the ledger, with the listens counted since
    /// that it hasn't been given yet.
    private func adopt(_ submitted: ListenLedger) {
        var merged = submitted
        for listen in unrecorded { merged.add(listen) }
        ledger = merged
    }

    private func count(_ listen: Listen) {
        // Recorded now, before the play is saved as counted: a quit straight
        // after can't lose it (review, 6 December 2026). Kept to the last 14
        // days; with an account whose token is missing, listens wait for a
        // new one.
        let before = ledger.pending.count
        ledger.prune(now: now())
        if ledger.pending.count < before {
            listeningLog.log("dropped \(before - self.ledger.pending.count, privacy: .public) listens waiting over 14 days")
        }
        guard ledger.add(listen, queue: settings.listenBrainzUser != nil) else {
            listeningLog.log("a listen already counted was ignored")
            return
        }
        listeningLog.log("counted a listen: history \(self.settings.historyOn ? "yes" : "no", privacy: .public), ListenBrainz \(self.settings.listenBrainzUser == nil ? "no" : "yes", privacy: .public)")
        if submitter != nil { unrecorded.append(listen) }
        let keepsHistory = settings.historyOn
        let art = cover?.trackID == listen.track.trackID ? cover?.artwork : nil
        enqueue { [weak self] in
            guard let self else { return }
            if let submitter {
                await submitter.record(listen)
                sendSoon()
            }
            unrecorded.removeAll { $0.id == listen.id }
            if keepsHistory, settings.historyOn {
                do {
                    try await history.append(ListeningHistory.Entry(listen, artworkID: art?.artworkID), artwork: art?.image)
                } catch {
                    listeningLog.error("history couldn't keep a listen: \(error.localizedDescription, privacy: .public)")
                }
                historyChanges += 1
                pruneHistoryIfDue()
            }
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
        // "Sending…" while a request is out, so Settings shows it and
        // Disconnect warns that a listen on its way may still arrive
        // (review, 6 December 2026). Not with a token to replace, or before
        // a retry's time: then nothing goes.
        if !ledger.pending.isEmpty, service != .needsToken {
            if case .waiting(_, let until?) = service, until > now() {} else { service = .sending }
        }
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
            self?.sendSoon()
        }
    }

    /// Keep History For holds without the history being opened: listens past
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

    /// Forced on every change that matters. Otherwise only while a song
    /// plays, to keep its progress: paused, nothing is written.
    private func saveIfDue(force: Bool) {
        guard isActive else { return }
        let time = now()
        if !force {
            guard tracker.play?.wasPlaying == true else { return }
            if let lastSaved, time.timeIntervalSince(lastSaved) < Self.saveEvery { return }
        }
        lastSaved = time
        let contents = ListeningFile.Contents(ledger: ledger, play: tracker.play)
        let file = self.file
        Self.disk.async { try? file.save(contents) }
    }

    /// Sends what's waiting, after any send under way.
    private func sendSoon() {
        let previous = sending
        sending = Task { @MainActor [weak self] in
            await previous?.value
            await self?.flush()
        }
    }

    /// One thing at a time, in order: a listen is recorded before the next
    /// one, and the history is erased after any listen added before.
    private func enqueue(_ job: @escaping @MainActor () async -> Void) {
        let previous = work
        work = Task { @MainActor in
            await previous?.value
            await job()
        }
    }
}
