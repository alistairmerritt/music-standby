import Foundation

/// Continue on iPhone and Continue on Mac, apart from where the Mac's state
/// comes from. The app passes in its live view of the Mac. A Shortcuts
/// action, which runs without the app's connection, passes in the relay's
/// state as read at that moment (`MacRemote`). Moved out of `AppModel` on 12
/// November 2026, so both use the same steps.
/// Where a hand-over was started from, for the Lock Screen Record.
public enum HandoverSource: String, Sendable {
    case app = "the app"
    case widget = "a widget or control"
    case shortcuts = "Shortcuts"
    case macRequest = "the Mac’s Continue from iPhone"
    case unknown = "somewhere unknown"
}

@MainActor
public struct Handover {
    /// Called once, the moment the music moves: when it starts on the phone,
    /// or when the Mac is seen playing it. The rest of a hand-over (pausing
    /// the other side, a station to follow, a seek) carries on after it, so
    /// Home's animation lands with the sound rather than seconds later
    /// (23 November 2026).
    @MainActor final class Arrival {
        var call: (@MainActor () -> Void)?
        func fire() {
            let call = call
            self.call = nil
            call?()
        }
    }
    private let arrival = Arrival()
    /// When a hand-over must be done by, so a Shortcuts action finishes inside
    /// the time iOS gives it. Before 25 November 2026 one ran for 18 minutes in
    /// the car and Shortcuts said "an unknown error occurred".
    @MainActor final class Budget { var deadline: Date? }
    private let budget = Budget()
    /// Set when Continue on Mac met a playlist or album that isn't in the
    /// library, nobody could be asked, and the setting is Ask Every Time, so
    /// the song's station went instead and nothing was added (28 November
    /// 2026). The Shortcuts action says so in its answer.
    @MainActor final class LibraryNote {
        var keptOut = false
        var stationFollows = false
    }
    private let libraryNote = LibraryNote()
    /// Whether this hand-over may stop a different song playing where the
    /// music goes. Not from a widget or control, which can't ask first
    /// (14 December 2026): Home asks, Shortcuts' description says it does.
    @MainActor final class Replacing {
        var allowed = true
        /// How long to wait for the Mac to start a song, when it can be longer
        /// than `timeout` (`appPatience`).
        var patience: TimeInterval?
    }
    private let replacing = Replacing()
    /// One hand-over at a time across the app; tests pass their own.
    var gate: HandoverGate = .shared
    /// See `LibraryNote`.
    public var playedStationInsteadOfAdding: Bool { libraryNote.keptOut }
    /// The last Continue on Mac was from a station, which the Mac goes on
    /// with after the song. The Shortcuts action's result says so.
    public var stationFollows: Bool { libraryNote.stationFollows }
    /// Whether the Mac isn't connected to the relay, and why; nil while it is.
    /// Without it, Continue on iPhone plays the Mac's last song from where it
    /// stopped and asks the Mac nothing.
    var macAway: @MainActor () -> MacAway? = { nil }
    /// The Mac's last state, as known now.
    var latest: @MainActor () -> PlaybackMessage?
    /// Reads the Mac's state again, so `latest` has the newest.
    var refresh: @MainActor () async -> Void
    var send: @MainActor (RemoteCommand) async throws -> CommandAck
    var record: @MainActor (String) -> Void
    var now: @Sendable () -> Date
    var sleep: @Sendable (TimeInterval) async throws -> Void
    /// Where the Mac stopped when Continue on iPhone last took its song.
    var memory: HandoverMemory
    /// Where the widget's picture lives; tests pass their own.
    var widgetDefaults: UserDefaults = WidgetSnapshot.defaults
    /// The Mac this hand-over is with: what it can do is kept for it alone.
    var macID: @MainActor () -> String? = { nil }

    public init(
        latest: @escaping @MainActor () -> PlaybackMessage?,
        refresh: @escaping @MainActor () async -> Void,
        send: @escaping @MainActor (RemoteCommand) async throws -> CommandAck,
        record: @escaping @MainActor (String) -> Void,
        now: @escaping @Sendable () -> Date,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void,
        memory: HandoverMemory
    ) {
        self.latest = latest
        self.refresh = refresh
        self.send = send
        self.record = record
        self.now = now
        self.sleep = sleep
        self.memory = memory
    }

    /// Continue on iPhone: starts the Mac's song in this phone's Apple Music
    /// at the Mac's position, with the Mac's Up Next after it, and once it's
    /// playing here, pauses the Mac. Until then the Mac keeps playing, so a
    /// failure costs nothing.
    ///
    /// When the Mac hasn't moved since the last time (still paused on the
    /// song this phone took, where it stopped), it has nothing new, and
    /// Apple Music here, which has played on since, carries on instead.
    /// `within` caps the whole hand-over, in seconds: waits shorten to fit,
    /// and steps that only add something (a station to follow) are dropped.
    ///
    /// `expecting` (14 December 2026): the song the person was shown
    /// (Home, a widget), which is the song that moves, or nothing does
    /// (`songChanged`). It's checked against the Mac's newest state once
    /// this hand-over has the gate, just before anything starts. With it,
    /// the Mac's song always continues: a Mac untouched since the last
    /// hand-over doesn't resume Apple Music here instead, which could be
    /// another song. Without it (Shortcuts, Control Centre), as before.
    ///
    /// Only one hand-over runs at a time (`HandoverGate`): another one
    /// running makes this one `busy`, with nothing moved.
    ///
    /// `mayReplace` false (a widget or control, 14 December 2026): Apple
    /// Music here playing a different song makes this `wouldReplace`, with
    /// nothing moved, rather than stop it unasked.
    public func continueOnPhone(with player: any PhoneMusicPlaying, timeout: TimeInterval = 10,
                                within: TimeInterval? = nil,
                                from source: HandoverSource = .unknown,
                                expecting expected: ListeningTrack? = nil,
                                mayReplace: Bool = true,
                                arrived: (@MainActor () -> Void)? = nil) async -> ContinueOutcome {
        guard gate.enter("Continue on iPhone from \(source.rawValue)") else {
            LockScreenRecord.add("Continue on iPhone from \(source.rawValue): busy, \(gate.running ?? "another hand-over") is running; nothing moved",
                                 at: now(), in: widgetDefaults)
            return .busy
        }
        defer { gate.leave() }
        arrival.call = arrived
        budget.deadline = within.map { now().addingTimeInterval($0) }
        replacing.allowed = mayReplace
        defer {
            arrival.call = nil
            budget.deadline = nil
            replacing.allowed = true
        }
        let started = now()
        let outcome = await performContinueOnPhone(with: player, timeout: timeout, expected: expected)
        // Every hand-over, with where it came from (23 November 2026: six ran in
        // three minutes, and nothing said who started them).
        LockScreenRecord.add("Continue on iPhone from \(source.rawValue): \(outcome) in \(Self.seconds(since: started, now: now()))",
                             at: now(), in: widgetDefaults)
        // The widget shows the song as on the iPhone, with Continue on Mac.
        switch outcome {
        case .continued, .macStillPlaying, .resumedHere, .alreadyPlayingHere, .continuedWithoutMac:
            WidgetSnapshot.markOnIPhone(true, in: widgetDefaults)
        // The Mac moved on and plays its own song: not on the iPhone.
        case .unavailable, .notAllowed, .didNotStart, .busy, .songChanged, .continuedMacMovedOn, .wouldReplace: break
        }
        return outcome
    }

    static func seconds(since start: Date, now: Date) -> String {
        String(format: "%.1f s", now.timeIntervalSince(start))
    }

    /// `cap`, or less if the hand-over's time is running out. Never below
    /// `floor`, so a last step still gets a fair try.
    private func remaining(_ cap: TimeInterval, floor: TimeInterval = 0) -> TimeInterval {
        guard let deadline = budget.deadline else { return cap }
        return max(floor, min(cap, deadline.timeIntervalSince(now())))
    }

    /// Whether the hand-over has a time limit.
    private var isBudgeted: Bool { budget.deadline != nil }

    /// `work`'s answer, or nil once `seconds` pass. For a step that waits on
    /// the network and can't be told to stop; it carries on unseen.
    private static func answer<T: Sendable>(within seconds: TimeInterval, _ work: @escaping @MainActor () async -> T?) async -> T? {
        guard seconds > 0 else { return nil }
        return await withCheckedContinuation { continuation in
            let once = Once()
            Task { @MainActor in
                let value = await work()
                if once.claim() { continuation.resume(returning: value) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                if once.claim() { continuation.resume(returning: nil) }
            }
        }
    }

    @MainActor private final class Once {
        private var claimed = false
        func claim() -> Bool {
            defer { claimed = true }
            return !claimed
        }
    }

    /// The Mac's next songs, with catalogue IDs found here for those the Mac
    /// has none for: it has them only for songs in its library. On 25
    /// November 2026 a Mac playing an Apple Music playlist had IDs for 9 of
    /// its 18 next songs, and the phone queued only those 9. The searches
    /// start with the hand-over and run while the Mac's playlist is tried.
    @MainActor final class UpNextLookup {
        private let upNext: [QueuedTrack]
        private var found: [Int: String] = [:]
        private var searches: Task<Void, Never>?
        /// How many songs it looks up.
        let asked: Int
        var foundCount: Int { found.count }
        /// How many next songs the Mac sent.
        var count: Int { upNext.count }

        init(_ upNext: [QueuedTrack], with player: any PhoneMusicPlaying) {
            self.upNext = upNext
            let missing = upNext.indices.filter { upNext[$0].catalogID == nil }
            asked = missing.count
            guard !missing.isEmpty else { return }
            let each = missing.map { index in
                let song = upNext[index]
                return Task { @MainActor [weak self] in
                    let candidates = await player.searchCatalog(title: song.title, artist: song.artist)
                    guard let id = CatalogCandidate.best(title: song.title, artist: song.artist, duration: song.duration,
                                                         in: candidates)?.id else { return }
                    self?.found[index] = id
                }
            }
            searches = Task { for search in each { await search.value } }
        }

        /// The next songs' catalogue IDs in order, from the one `after` the
        /// first few on, once the searches end or `seconds` pass. A song not
        /// found by then is left out.
        func catalogIDs(within seconds: TimeInterval, after skipped: Int = 0) async -> [String] {
            if let searches {
                _ = await Handover.answer(within: seconds) {
                    await searches.value
                    return true
                }
            }
            return upNext.indices.dropFirst(skipped).compactMap { upNext[$0].catalogID ?? found[$0] }
        }
    }

    /// How long the Mac's queue may wait for the next songs to be found here.
    /// A search took about a second on 25 November 2026.
    static let upNextLookupWait: TimeInterval = 3
    /// What a hand-over with a time limit keeps for the song to start.
    static let startReserve: TimeInterval = 4

    private func performContinueOnPhone(with player: any PhoneMusicPlaying, timeout: TimeInterval,
                                        expected: ListeningTrack?) async -> ContinueOutcome {
        guard let message = latest(), let track = message.track else { return .unavailable }
        // The song shown is the song that moves: checked here, with the gate
        // held, as close to starting as the Mac's state allows.
        if let expected, !ListeningTrack(track).isSameSong(as: expected) {
            record("Continue on iPhone: the Mac has moved on from \(expected.title) to \(track.title); nothing moved")
            return .songChanged
        }
        let resumesUntouched = expected == nil
        let away = macAway()
        if let away { record("Continue on iPhone: the Mac isn't connected (\(away.rawValue)); its last song from where it stopped") }
        let found: String?
        if isBudgeted, track.catalogID == nil {
            found = await Self.answer(within: remaining(8)) { [self] in await catalogID(for: track, with: player) }
        } else {
            found = await catalogID(for: track, with: player)
        }
        guard let catalogID = found else {
            record("Continue on iPhone: \(track.title) isn't in the Apple Music catalogue")
            return .unavailable
        }
        if resumesUntouched, let mark = memory.load(), mark.isUntouched(by: message, at: now()), let here = player.nowPlaying() {
            if here.isPlaying {
                record("Continue on iPhone: already playing here; nothing new on the Mac since it was continued")
                return .alreadyPlayingHere
            }
            player.resume()
            // Only once it plays (14 December 2026): a resume that doesn't
            // take isn't a hand-over.
            guard await isPlayingHere(player) else {
                record("Continue on iPhone: Apple Music here didn't resume")
                return .didNotStart
            }
            record("Continue on iPhone: resumed Apple Music here; nothing new on the Mac since it was continued")
            return .resumedHere
        }
        if !replacing.allowed, let here = player.nowPlaying(), here.isPlaying,
           here.track.map({ ListeningTrack(track).isSameSong(as: $0) }) != true {
            record("Continue on iPhone: Apple Music here plays \(here.title ?? "another song"), and nobody could be asked before replacing it; nothing moved")
            return .wouldReplace
        }
        guard await player.requestAccess() else {
            record("Continue on iPhone: no access to Apple Music")
            return .notAllowed
        }
        let upNext = UpNextLookup(Array((message.upNext ?? []).prefix(PlaybackMessage.upNextLimit)), with: player)
        let position: @MainActor () -> TimeInterval = { [latest, now] in
            let at: TimeInterval
            if let current = latest(), current.track?.catalogID == catalogID {
                at = current.elapsed(at: now())
            } else {
                at = message.elapsed(at: Date())
            }
            // A Mac that went away while playing has no newer state, and its
            // position runs on: past the song's end, start it from the top.
            return track.duration > 0 && at >= track.duration - 2 ? 0 : at
        }
        let wait = remaining(min(timeout, Self.playlistStartWait), floor: 2)
        // What the Mac plays from, itself, rather than the next 25 of its
        // songs (17 November 2026): a library playlist or album, in order or
        // shuffled; the whole library shuffled; or Apple Music outside the
        // library, found through recently played.
        if let place = message.playlist, place.isValid {
            if let played = await player.play(catalogID, in: place, position: position, timeout: wait) {
                memory.savePlaylist(played)
                memory.saveAlbum(nil)
                record("Continue on iPhone: the Mac's playlist plays here, from song \(played.index + 1) of \(played.count)\(played.isShuffled ? ", shuffled" : "")")
                return await finishContinuing(catalogID, songsAfter: played.isShuffled ? played.count - 1 : played.count - played.index - 1,
                                              from: "the playlist", moved: message, with: player)
            }
            record("Continue on iPhone: the Mac's playlist isn't here with the song; its next songs instead")
        } else if let album = message.album, album.isValid {
            if let played = await player.play(catalogID, inAlbum: album, position: position, timeout: wait) {
                memory.savePlaylist(nil)
                memory.saveAlbum(played)
                record("Continue on iPhone: the Mac's album plays here, from song \(played.index + 1) of \(played.count)\(played.isShuffled ? ", shuffled" : "")")
                return await finishContinuing(catalogID, songsAfter: played.isShuffled ? played.count - 1 : played.count - played.index - 1,
                                              from: "the album", moved: message, with: player)
            }
            record("Continue on iPhone: the Mac's album isn't here with the song; its next songs instead")
        } else if message.shuffledLibrary == true {
            if await player.playShuffledLibrary(from: catalogID, position: position, timeout: wait) {
                memory.savePlaylist(nil)
                memory.saveAlbum(nil)
                record("Continue on iPhone: the song plays here, then the library shuffled")
                return await finishContinuing(catalogID, songsAfter: Self.stationBelow, from: "the library", moved: message,
                                              with: player)
            }
            record("Continue on iPhone: the song isn't in the library here; the Mac's next songs instead")
        } else if message.fromAppleMusic == true, away == nil {
            // Not without the Mac: recently played can take a minute to list
            // what the Mac played, and the Mac's Up Next is there already.
            // A station on the Mac lists one song ahead; a playlist or album,
            // more. And recently played names the station the Mac played
            // before for a while after it starts another.
            let settled = message.appleMusicSince.map { now().timeIntervalSince($0) >= Self.recentlyPlayedLag } ?? true
            let allowStation = (message.upNext?.count ?? 0) <= 1 && settled
            switch await player.playFromAppleMusic(catalogID, title: track.title, artist: track.artist, position: position,
                                                   timeout: remaining(wait + Self.recentlyPlayedAllowance, floor: 2),
                                                   shuffled: message.shuffled == true, allowStation: allowStation,
                                                   following: message.upNext ?? [],
                                                   note: { [record] in record("Continue on iPhone: \($0)") }) {
            case .playlist(let played)?:
                memory.savePlaylist(nil)
                memory.saveAlbum(nil)
                record("Continue on iPhone: the Mac's Apple Music playlist plays here, from song \(played.index + 1) of \(played.count)")
                let left = played.count - played.index - 1
                return await finishContinuing(catalogID, songsAfter: played.isShuffled ? played.count - 1 : left,
                                              from: "the playlist", moved: message, with: player,
                                              then: played.isShuffled ? nil : theMacsSongs(after: left, of: "playlist", upNext, with: player))
            case .album(let played, _)?:
                memory.savePlaylist(nil)
                memory.saveAlbum(nil)
                record("Continue on iPhone: the Mac's Apple Music album plays here, from song \(played.index + 1) of \(played.count)")
                let left = played.count - played.index - 1
                return await finishContinuing(catalogID, songsAfter: played.isShuffled ? played.count - 1 : left,
                                              from: "the album", moved: message, with: player,
                                              then: played.isShuffled ? nil : theMacsSongs(after: left, of: "album", upNext, with: player))
            case .station?:
                memory.savePlaylist(nil)
                memory.saveAlbum(nil)
                record("Continue on iPhone: the song plays here, then the Mac's station")
                return await finishContinuing(catalogID, songsAfter: Self.stationBelow, from: "the station", moved: message, repeats: false,
                                              with: player)
            case nil:
                record("Continue on iPhone: Apple Music doesn't list what the Mac plays from yet; its next songs instead")
            }
        }
        memory.savePlaylist(nil)
        memory.saveAlbum(nil)
        let next = await upNext.catalogIDs(within: max(0, remaining(Self.upNextLookupWait + Self.startReserve) - Self.startReserve))
        if upNext.asked > 0 {
            record("Continue on iPhone: found \(upNext.foundCount) of the \(upNext.asked) next songs the Mac has no catalogue ID for")
        }
        let queue = [catalogID] + next
        let before = player.nowPlaying()
        let started = await player.play(catalogIDs: queue, position: position, timeout: remaining(timeout, floor: 3))
        guard started else {
            // Apple Music passes over a song it can't play and starts the
            // next of the queue: one nobody asked for, beside the Mac
            // (seen on an iPad, 23 December 2026).
            if let here = player.nowPlaying(), here.isPlaying, let id = here.catalogID, next.contains(id),
               before?.isPlaying != true || before?.catalogID != id {
                player.pause()
                record("Continue on iPhone: Apple Music passed over the song and started the one after; paused")
            }
            record("Continue on iPhone: Apple Music didn't start \(message.track?.title ?? "the song")")
            return .didNotStart
        }
        memory.saveQueued(Array(queue))
        return await finishContinuing(catalogID, songsAfter: queue.count - 1, from: "the Mac", moved: message, with: player)
    }

    /// How much longer Apple Music's recently played may take to answer.
    static let recentlyPlayedAllowance: TimeInterval = 3
    /// How long recently played may take to list what the Mac started: 25–40
    /// s for a station on 17 November 2026.
    static let recentlyPlayedLag: TimeInterval = 60

    /// Once the song plays here: repeat as on the Mac, the Mac paused, then
    /// `then` (which says how many songs it added after the queue), and a
    /// station from the song when few songs are left to play.
    /// `moved`: the Mac's state the song was taken from, to check the Mac
    /// against before it's paused.
    private func finishContinuing(_ catalogID: String, songsAfter queued: Int, from source: String, moved: PlaybackMessage,
                                  repeats: Bool = true, with player: any PhoneMusicPlaying,
                                  then addMore: (@MainActor () async -> Int)? = nil) async -> ContinueOutcome {
        let repeatMode = repeats ? moved.repeatMode : nil
        // The song plays here now: that's the moment the music moved.
        arrival.fire()
        if source != "the Mac" { memory.saveQueued(nil) }
        if let repeatMode { player.setRepeat(repeatMode) }
        let outcome = await pauseMac(for: catalogID, songsAfter: queued, moved: moved)
        var songsAfter = queued
        if let addMore, repeatMode != .all, repeatMode != .one {
            if isBudgeted {
                // Only adds to what plays later: skipped when time is short.
                let left = remaining(6)
                if left >= 1, let added = await Self.answer(within: left, { await addMore() }) { songsAfter += added }
            } else {
                songsAfter += await addMore()
            }
        }
        if songsAfter < Self.stationBelow, repeatMode != .all, repeatMode != .one {
            if isBudgeted {
                // Only adds to what plays later: skipped when time is short.
                let left = remaining(6)
                if left >= 1 {
                    let added: Bool? = await Self.answer(within: left) { [self] in
                        await followWithStation(seededBy: catalogID, songsAfter: songsAfter, from: source, with: player)
                        return true
                    }
                    if added == nil { record("Continue on iPhone: no time left to add a station") }
                }
            } else {
                await followWithStation(seededBy: catalogID, songsAfter: songsAfter, from: source, with: player)
            }
        }
        return outcome
    }

    /// The Mac's next songs that come after an Apple Music playlist or album,
    /// played here in order, runs out: `inList` of them are in the list, and
    /// the rest go after it here, in the Mac's order. On 26 November 2026 the
    /// Mac was two songs from the end of an album, with 20 of Autoplay's
    /// after them. Nil when the list has all the Mac's next songs.
    private func theMacsSongs(after inList: Int, of kind: String, _ upNext: UpNextLookup,
                              with player: any PhoneMusicPlaying) -> (@MainActor () async -> Int)? {
        guard inList >= 0, upNext.count > inList else { return nil }
        return { [self] in
            let more = await upNext.catalogIDs(within: remaining(Self.upNextLookupWait), after: inList)
            guard !more.isEmpty else { return 0 }
            let added = await player.appendSongs(more)
            record(added > 0 ? "Continue on iPhone: then the Mac's next \(added) song\(added == 1 ? "" : "s"), after the \(kind)"
                             : "Continue on iPhone: couldn't add the Mac's songs after the \(kind)")
            return added
        }
    }

    /// The Mac's catalogue ID, or, when the Mac has none, the phone's own
    /// Apple Music search. The Mac looks songs outside the library up in
    /// Apple's public search, which doesn't have some (Daniel Caesar's
    /// "Japanese Denim", 16 November 2026, only covers); the phone's Apple
    /// Music catalogue does.
    private func catalogID(for track: TrackMetadata, with player: any PhoneMusicPlaying) async -> String? {
        if let id = track.catalogID { return id }
        guard await player.requestAccess() else { return nil }
        let candidates = await player.searchCatalog(title: track.title, artist: track.artist)
        let found = CatalogCandidate.best(title: track.title, artist: track.artist, duration: track.duration, in: candidates)
        record(found == nil ? "Continue on iPhone: no catalogue match here for \(track.title)" : "Continue on iPhone: found \(track.title) in the catalogue here")
        return found?.id
    }

    /// How long the Mac's playlist may take to start here before Continue on
    /// iPhone takes the Mac's next songs instead. It started in 0.16 s on
    /// 17 November 2026.
    static let playlistStartWait: TimeInterval = 6

    /// With fewer songs than this to come on the Mac, a station made from
    /// the song follows them here. A station on the Mac lists only its next
    /// song, so the phone stopped after it (seen 15 November 2026, from a
    /// CarPlay automation); an album can be ending too. The Mac can't say
    /// which station it plays (neither AppleScript nor Music's remote
    /// protocol names it), so this is Apple Music's station for the song.
    static let stationBelow = 3

    private func followWithStation(seededBy catalogID: String, songsAfter: Int, from source: String = "the Mac",
                                   with player: any PhoneMusicPlaying) async {
        let result = await player.appendStation(seededBy: catalogID)
        switch result {
        case .added: record("Continue on iPhone: \(songsAfter) song\(songsAfter == 1 ? "" : "s") from \(source), then a station from the song")
        case .noStation: record("Continue on iPhone: Apple Music has no station for the song")
        case .failed(let reason): record("Continue on iPhone: couldn't add a station (\(reason))")
        }
    }

    /// Once the song plays here: the Mac pauses, and learns from the
    /// command's reason that the phone has its music.
    ///
    /// Only the music that moved (14 December 2026): the Mac's newest state
    /// is read just before, and a Mac that has moved on to another song of
    /// the person's own meanwhile plays on (`continuedMacMovedOn`). Its own
    /// queue playing on into the next song is still the music that moved.
    private func pauseMac(for catalogID: String, songsAfter: Int, moved: PlaybackMessage) async -> ContinueOutcome {
        // Nothing to pause: the Mac isn't there. Its music stopped when it
        // went to sleep, or it's gone; it learns nothing, and plays nothing.
        if let away = macAway() {
            remember(catalogID)
            record("Continue on iPhone: playing here; the Mac isn't connected (\(away.rawValue)), so it wasn't asked to pause")
            return .continuedWithoutMac(away)
        }
        // Never long: both play until the pause lands.
        _ = await Self.answer(within: remaining(Self.recheckWait)) { [self] in
            await refresh()
            return true
        }
        if let current = latest(), !Self.isStill(moved, current: current, at: now()) {
            memory.save(nil)
            record("Continue on iPhone: playing here; the Mac moved on to \(current.track?.title ?? "another song") meanwhile, so it wasn't paused")
            return .continuedMacMovedOn
        }
        // The pause goes to a paused Mac too: its reason is how the Mac learns
        // the phone has its music, to offer Continue from iPhone, and Music
        // ignores a pause while paused. Only a playing Mac is worth a retry.
        guard latest()?.state == .playing else {
            let ack = try? await send(RemoteCommand(kind: .pause, issuedAt: now(), reason: .continueOnPhone))
            remember(catalogID)
            record("Continue on iPhone: playing here; the Mac was already paused\(ack?.accepted == true ? " and knows" : "")")
            return .continued
        }
        // Once more after a second if the first try fails: the Mac can be busy
        // just then, as when headphones follow the music to the phone.
        for attempt in 1...2 {
            do {
                // The reason tells the Mac the phone has its music, so it
                // offers Continue from iPhone.
                let ack = try await send(RemoteCommand(kind: .pause, issuedAt: now(), reason: .continueOnPhone))
                if ack.accepted {
                    remember(catalogID)
                    record("Continue on iPhone: playing here with \(songsAfter) songs after it; the Mac is paused")
                    return .continued
                }
                record("Continue on iPhone: the Mac refused to pause (\(ack.error?.code.rawValue ?? "no reason")), try \(attempt)")
            } catch {
                record("Continue on iPhone: couldn't pause the Mac (\(error.localizedDescription)), try \(attempt)")
            }
            if attempt == 1 {
                guard remaining(3) >= 3 else { break }
                try? await sleep(1)
            }
        }
        return .macStillPlaying
    }

    /// Where the Mac stopped for this phone: its position run on to now, as
    /// the pause has only just landed.
    private func remember(_ catalogID: String) {
        guard let current = latest(), current.track?.catalogID == catalogID else { return memory.save(nil) }
        memory.save(HandoverMark(catalogID: catalogID, position: current.elapsed(at: now()), takenAt: now()))
    }

    /// How long a hand-over waits to read the Mac again before pausing it;
    /// past that, the newest state it has decides.
    static let recheckWait: TimeInterval = 2

    /// Whether the Mac still plays the music taken from it in `moved`: the
    /// same song, or nothing at all (a pause then changes nothing), or the
    /// next song of its queue once that one had time to end by itself.
    static func isStill(_ moved: PlaybackMessage, current: PlaybackMessage, at now: Date) -> Bool {
        guard let song = moved.track, let playing = current.track else { return true }
        if playing.id == song.id || ListeningTrack(playing).isSameSong(as: ListeningTrack(song)) { return true }
        guard moved.state == .playing, song.duration > 0, moved.elapsed(at: now) >= song.duration - seekTolerance,
              let next = moved.upNext?.first else { return false }
        return Self.isSame(next, as: playing)
    }

    /// A song of the Mac's Up Next and the song the Mac plays: by catalogue
    /// ID when both have one, else by title and artist.
    static func isSame(_ queued: QueuedTrack, as track: TrackMetadata) -> Bool {
        if let mine = queued.catalogID, let theirs = track.catalogID { return mine == theirs }
        return queued.title == track.title && queued.artist == track.artist
    }

    /// Whether Apple Music here plays, once asked to: at once, or within a
    /// couple of seconds.
    private func isPlayingHere(_ player: any PhoneMusicPlaying) async -> Bool {
        for attempt in 0..<8 {
            if player.nowPlaying()?.isPlaying == true { return true }
            if attempt < 7 { try? await sleep(0.25) }
        }
        return false
    }

    /// How many songs ahead in the Mac's queue this catalogue ID is: 0 for
    /// the Mac's current song, 1 for the first of its Up Next. Nil when the
    /// Mac's last state doesn't have it.
    public func macQueuePosition(of catalogID: String?) -> Int? {
        guard let catalogID, let message = latest() else { return nil }
        let queue = [message.track?.catalogID] + (message.upNext ?? []).map(\.catalogID)
        return queue.firstIndex(of: catalogID)
    }

    /// Continue on Mac: the reverse of Continue on iPhone. For a song in the
    /// Mac's queue (the round trip), the Mac skips ahead to it, seeks to where
    /// the phone is and plays; once its state shows that song playing, Apple
    /// Music here pauses. Only existing commands, so it works for songs
    /// outside the Mac's library too: it's Music's own queue. Any other
    /// song goes over as its station (`sendAsStation`).
    ///
    /// From 17 November 2026, a song goes with the library playlist the
    /// phone plays it from, when the phone can tell, unless it's at most
    /// `skipsAtMost` songs into the Mac's queue and that queue is the same
    /// playlist: the Mac plays the playlist from the song, which is quicker
    /// than many skips and carries on after the 25 songs it sent.
    ///
    /// From 28 November 2026, an Apple Music playlist or album that isn't in
    /// the library goes as the setting says: added, its song's station, or,
    /// set to Ask Every Time, as `askLibrary` answers, before anything moves.
    /// Without `askLibrary` (nobody to ask), Ask Every Time plays the song's
    /// station and adds nothing.
    ///
    /// `expecting` (14 December 2026): the iPhone song the person was
    /// shown, which is the song that moves, or nothing does (`songChanged`).
    /// Checked once this hand-over has the gate, and again after any
    /// question about the library, which can be open for a while.
    ///
    /// `mayReplace` false (a widget, 14 December 2026): a Mac playing a
    /// different song makes this `wouldReplace`, with nothing moved.
    public func sendBackToMac(with player: any PhoneMusicPlaying, timeout: TimeInterval = 10,
                              from source: HandoverSource = .unknown,
                              expecting expected: ListeningTrack? = nil,
                              mayReplace: Bool = true, patience: TimeInterval? = nil,
                              askLibrary: LibraryAsker? = nil,
                              arrived: (@MainActor () -> Void)? = nil) async -> SendBackOutcome {
        guard gate.enter("Continue on Mac from \(source.rawValue)") else {
            LockScreenRecord.add("Continue on Mac from \(source.rawValue): busy, \(gate.running ?? "another hand-over") is running; nothing moved",
                                 at: now(), in: widgetDefaults)
            return .busy
        }
        defer { gate.leave() }
        arrival.call = arrived
        replacing.allowed = mayReplace
        defer {
            arrival.call = nil
            replacing.allowed = true
        }
        libraryNote.keptOut = false
        libraryNote.stationFollows = false
        replacing.patience = patience ?? (source == .app ? Self.appPatience : nil)
        defer { replacing.patience = nil }
        let started = now()
        let outcome = await performSendBackToMac(with: player, timeout: timeout, ask: askLibrary, expected: expected)
        // Shortcuts shows no answer when a shortcut runs in its own app, so
        // the record (Diagnostics) says why a playlist or album didn't go
        // (28 November 2026).
        let why = libraryNote.keptOut ? "; the song’s station, as the playlist or album isn’t in the library and nobody could be asked (Ask Every Time)" : ""
        LockScreenRecord.add("Continue on Mac from \(source.rawValue): \(outcome) in \(Self.seconds(since: started, now: now()))\(why)",
                             at: now(), in: widgetDefaults)
        switch outcome {
        case .sentBack, .sentKeptHere: WidgetSnapshot.markOnIPhone(false, in: widgetDefaults)
        default: break
        }
        return outcome
    }

    /// The person's answer, carried into the hand-over started again after
    /// they gave it, for the same playlist or album only.
    struct LibraryDecided: Equatable {
        var key: String
        var add: Bool
    }
    /// Questions in one hand-over at most, should the music keep moving to
    /// another playlist or album while each is open.
    static let libraryAsksAtMost = 3

    private func performSendBackToMac(with player: any PhoneMusicPlaying, timeout: TimeInterval, ask: LibraryAsker?,
                                      expected: ListeningTrack?,
                                      decided: LibraryDecided? = nil, asks: Int = 0) async -> SendBackOutcome {
        // Playing or paused here: a paused song is still the phone's to hand on.
        guard let here = player.nowPlaying(), let catalogID = here.catalogID else { return .nothingPlayingHere }
        if let expected, !here.isSong(expected) {
            record("Send back to Mac: Apple Music here has moved on from \(expected.title) to \(here.title ?? "another song"); nothing moved")
            return .songChanged
        }
        if !replacing.allowed, macAway() == nil, let mac = latest(), mac.state == .playing, let theirs = mac.track,
           here.track.map({ ListeningTrack(theirs).isSameSong(as: $0) }) != true {
            record("Send back to Mac: the Mac plays \(theirs.title), and nobody could be asked before replacing it; nothing moved")
            return .wouldReplace
        }
        let started = now()
        let ahead = macQueuePosition(of: catalogID)
        // A song from the Mac's Up Next that Continue on iPhone queued here
        // comes from no playlist, album or station: don't look for one.
        let fromMacUpNext = memory.loadQueued()?.contains(catalogID) == true
        var place = fromMacUpNext ? nil : await player.playlistPlace(remembered: memory.loadPlaylist())
        // Not from a playlist: perhaps an album (17 November 2026).
        var album = place == nil && !fromMacUpNext ? await player.albumPlace(remembered: memory.loadAlbum()) : nil
        // Neither in the library: Apple Music's own, or the library shuffled.
        let lookFurther = place == nil && album == nil && !fromMacUpNext
        let appleMusic = lookFurther ? await player.appleMusicSource() : nil
        let shuffledLibrary = lookFurther && appleMusic == nil ? await player.isShufflingLibrary() : false
        if fromMacUpNext { record("Send back to Mac: the song is from the Mac's Up Next, queued here by Continue on iPhone") }
        // The Mac's own queue when it's the phone's source (the round trip)
        // or the phone has none; else the phone's, even for a song the Mac
        // has, as when the Mac plays the song's station.
        let mac = latest()
        let sameAsTheMac: Bool
        if let place {
            sameAsTheMac = mac?.playlist?.name == place.name
        } else if let album {
            sameAsTheMac = mac?.track?.album == album.title || mac?.album?.title == album.title
        } else if appleMusic != nil {
            sameAsTheMac = mac?.fromAppleMusic == true
        } else if shuffledLibrary {
            sameAsTheMac = mac?.shuffledLibrary == true
        } else {
            sameAsTheMac = true
        }
        let hasSource = place != nil || album != nil || appleMusic != nil || shuffledLibrary
        if let ahead, !hasSource || (ahead <= Self.skipsAtMost && sameAsTheMac) {
            return await skipMacAhead(ahead, to: catalogID, here: here, since: started, with: player, timeout: timeout)
        }
        var station: StationPlace?
        var allowance = Self.stationStartAllowance
        switch appleMusic {
        case .playlist(var online)?:
            switch await libraryStep(.playlist(online), .init(kind: .playlist, name: online.name), song: catalogID, player: player,
                                     ask: ask, decided: decided, asks: asks) {
            case .inLibrary:
                place = online
                record("Send back to Mac: the phone's Apple Music playlist is in the library already, from song \(online.index + 1) of \(online.count)")
            case .added:
                online.addedToLibrary = true
                place = online
                allowance += PlaylistPlace.librarySyncWait
                record("Send back to Mac: the phone's Apple Music playlist, added to the library, from song \(online.index + 1) of \(online.count)")
            case .station:
                record("Send back to Mac: the phone's Apple Music playlist isn't in the library; the song's station instead")
            case .again(let answer):
                return await again(answer, with: player, timeout: timeout, ask: ask, expected: expected, asks: asks + 1)
            case .retry(let answer):
                return await again(answer, with: player, timeout: timeout, ask: ask, expected: expected, asks: asks)
            case .stop(let outcome):
                return outcome
            }
        case .album(var online, let id)?:
            switch await libraryStep(.album(online, id: id), .init(kind: .album, name: online.title), song: catalogID, player: player,
                                     ask: ask, decided: decided, asks: asks) {
            case .inLibrary:
                album = online
                record("Send back to Mac: the phone's Apple Music album is in the library already, from song \(online.index + 1) of \(online.count)")
            case .added:
                online.addedToLibrary = true
                album = online
                allowance += PlaylistPlace.librarySyncWait
                record("Send back to Mac: the phone's Apple Music album, added to the library, from song \(online.index + 1) of \(online.count)")
            case .station:
                record("Send back to Mac: the phone's Apple Music album isn't in the library; the song's station instead")
            case .again(let answer):
                return await again(answer, with: player, timeout: timeout, ask: ask, expected: expected, asks: asks + 1)
            case .retry(let answer):
                return await again(answer, with: player, timeout: timeout, ask: ask, expected: expected, asks: asks)
            case .stop(let outcome):
                return outcome
            }
        case .station(let found)?:
            station = found
            record("Send back to Mac: the phone's station, which starts on another song on the Mac")
        case nil:
            if let place {
                record("Send back to Mac: the phone's playlist, from song \(place.index + 1) of \(place.count)\(place.isShuffled ? ", shuffled" : "")")
            } else if let album {
                record("Send back to Mac: the phone's album, from song \(album.index + 1) of \(album.count)\(album.isShuffled ? ", shuffled here; in order on the Mac" : "")")
            } else if shuffledLibrary {
                record("Send back to Mac: the song, then the library shuffled")
            }
        }
        return await sendAsStation(here, since: started, catalogID: catalogID, playlist: place, album: album, station: station,
                                   shuffledLibrary: shuffledLibrary ? true : nil, repeatMode: player.repeatMode(), with: player,
                                   timeout: timeout + allowance)
    }

    /// Songs the Mac may skip through to reach the phone's song, rather than
    /// start the phone's playlist from it.
    static let skipsAtMost = 2

    enum LibraryStep {
        /// The library has it already (`isInLibrary`): send it, with nothing
        /// added or asked, whatever the setting, which is for what isn't there.
        case inLibrary
        /// Added to the library just now: send it, and let the Mac wait for it.
        case added
        /// Send the song's station; nothing was added.
        case station
        /// The person answered: start the hand-over again, so it goes from
        /// where the phone is now, with whatever it plays now.
        case again(LibraryDecided)
        /// As `again`, answering a failed add (Try Again, or the station):
        /// not counted against `libraryAsksAtMost`, as the person can always cancel.
        case retry(LibraryDecided)
        case stop(SendBackOutcome)
    }

    /// Whether an Apple Music playlist or album goes to the Mac (added to the
    /// library first) or its song's station does. Nothing has moved yet, so
    /// asking costs nothing but time: the phone plays on meanwhile.
    private func libraryStep(_ source: AppleMusicSource, _ question: LibraryQuestion, song catalogID: String, player: any PhoneMusicPlaying,
                             ask: LibraryAsker?, decided: LibraryDecided?, asks: Int) async -> LibraryStep {
        let what = question.kind == .playlist ? "playlist" : "album"
        // Played from Apple Music, a playlist the library already has looks
        // like any other (device test 9, 28 November 2026). Only this branch
        // pays for the look, never an ordinary hand-over.
        if await player.isInLibrary(source, song: catalogID) { return .inLibrary }
        // Every Apple Music source goes through the setting, even one whose
        // ID looks like the library's (`l.…`, `pl.u-…`): it came from
        // recently played, which isn't proof it's in the library (another
        // person's shared playlist is `pl.u-…` too). As before 28 November
        // 2026, when the switch decided for these the same way.
        let wantsAdd: Bool
        if let decided, decided.key == source.libraryKey {
            wantsAdd = decided.add
        } else {
            switch memory.libraryPreference() {
            case .add: wantsAdd = true
            case .station: wantsAdd = false
            case .ask:
                guard let ask else {
                    libraryNote.keptOut = true
                    record("Send back to Mac: nobody to ask about adding the \(what) to the library (Ask Every Time); the song's station, nothing added")
                    return .station
                }
                guard asks < Self.libraryAsksAtMost else {
                    record("Send back to Mac: the music kept changing while asked about the library; stopped")
                    return .stop(.cancelled)
                }
                if decided != nil { record("Send back to Mac: the phone now plays another \(what); asking again") }
                return answered(await ask(question), for: source, what: what)
            }
        }
        guard wantsAdd else { return .station }
        if await player.addToLibrary(source) { return .added }
        record("Send back to Mac: couldn't add the \(what) to the library\(player.libraryAddFailure().map { " (\($0))" } ?? "")")
        guard let ask else {
            // A saved Add to Library, with nobody to ask (Shortcuts, a widget):
            // carrying on matters more than the playlist, as before. Not a
            // `LibraryNote`: the setting is already Add to Library.
            record("Send back to Mac: nobody to ask; the song's station instead")
            return .station
        }
        var failed = question
        failed.addFailed = true
        switch await ask(failed) {
        case .askTheMac: return .stop(.libraryAddFailed)
        case let answer:
            let step = answered(answer, for: source, what: what)
            if case .again(let decided) = step { return .retry(decided) }
            return step
        }
    }

    /// After an answer, which may have taken a while: the Mac may have gone
    /// meanwhile, and nothing should be added for a Mac that can't play it.
    private func again(_ answer: LibraryDecided, with player: any PhoneMusicPlaying, timeout: TimeInterval,
                       ask: LibraryAsker?, expected: ListeningTrack?, asks: Int) async -> SendBackOutcome {
        await refresh()
        if let away = macAway() {
            record("Send back to Mac: the Mac went away (\(away)) while asked about the library; nothing moved")
            return .macRefused
        }
        return await performSendBackToMac(with: player, timeout: timeout, ask: ask, expected: expected, decided: answer, asks: asks)
    }

    private func answered(_ answer: LibraryAnswer, for source: AppleMusicSource, what: String) -> LibraryStep {
        switch answer {
        case .add(let remember):
            if remember { memory.saveLibraryPreference(.add) }
            record("Send back to Mac: asked; Add & Continue\(remember ? ", from now on" : "")")
            return .again(LibraryDecided(key: source.libraryKey, add: true))
        case .station(let remember):
            if remember { memory.saveLibraryPreference(.station) }
            record("Send back to Mac: asked; Play Song Station Instead\(remember ? ", from now on" : "")")
            return .again(LibraryDecided(key: source.libraryKey, add: false))
        case .cancel:
            record("Send back to Mac: asked about the library; cancelled, nothing moved")
            return .stop(.cancelled)
        case .askTheMac:
            record("Send back to Mac: the \(what) isn't in the library; the Mac asks what to do")
            return .stop(.needsLibraryChoice)
        }
    }

    /// The round trip: the Mac skips ahead in its own queue to the phone's song.
    private func skipMacAhead(_ ahead: Int, to catalogID: String, here: PhoneNowPlaying, since started: Date,
                              with player: any PhoneMusicPlaying, timeout: TimeInterval) async -> SendBackOutcome {
        for _ in 0..<ahead {
            guard await step(RemoteCommand(kind: .next, issuedAt: now())) else { return .macRefused }
        }
        // Where the phone is now, plus about the time the seek takes to land.
        let position = self.position(of: here, since: started, with: player) + 0.3
        guard await step(.seek(to: position, issuedAt: now())), await step(RemoteCommand(kind: .play, issuedAt: now())) else {
            return .macRefused
        }
        let deadline = now().addingTimeInterval(timeout)
        var isLast = false
        while !isLast {
            // One look after the wait too: see `sendAsStation`.
            isLast = now() >= deadline || Task.isCancelled
            await refresh()
            if let current = latest(), current.state == .playing, current.track?.catalogID == catalogID {
                arrival.fire()
                // Headphones following the music to the Mac may have paused it already.
                let kept = pauseHere(here, since: started, with: player)
                // The Mac has the music again: the next Continue on iPhone takes it.
                memory.save(nil)
                record("Send back to Mac: playing on the Mac \(ahead) song\(ahead == 1 ? "" : "s") on\(kept ? "" : "; Apple Music here is paused")")
                return kept ? .sentKeptHere : .sentBack
            }
            if !isLast { try? await sleep(0.5) }
        }
        record("Send back to Mac: the Mac didn't start the song in \(Int(timeout)) s")
        return .macDidNotStart
    }

    /// A station takes longer to start than a skip in the queue.
    static let stationStartAllowance: TimeInterval = 5
    /// How long the app itself waits for the Mac to start a song: Music took
    /// 9 to 16 s over rarely played ones (25 December 2026), and the phone plays
    /// on meanwhile. Not for Shortcuts or widgets, which iOS ends at 30 s.
    public static let appPatience: TimeInterval = 25
    /// For the Shortcuts action, `spent` seconds into it: up to 20 s, while all
    /// of it stays under the half a minute Shortcuts gives.
    public static func shortcutPatience(after spent: TimeInterval) -> TimeInterval? {
        let left = min(20, 26 - spent)
        return left > 15 ? left : nil
    }
    /// How long after giving up the Mac may still be told so.
    static let callOffLimit: TimeInterval = 5

    /// Whether this Mac can be told to give a hand-over up. Its answer says so;
    /// when that came too late to be heard, what it said before stands.
    private func canCallOff(_ ack: CommandAck) -> Bool {
        let key = "macCallsOff." + (macID() ?? "")
        // `stepAck` makes one up, at revision 0, when no answer came.
        guard ack.revision > 0 else { return widgetDefaults.bool(forKey: key) }
        widgetDefaults.set(ack.canCallOff == true, forKey: key)
        return ack.canCallOff == true
    }

    /// Tells the Mac the phone plays on. On its own: this can be the last thing
    /// iOS lets the app do, after the hand-over itself was cancelled.
    private func callOff(_ handOver: UUID) async {
        let command = RemoteCommand.callOff(handOver, issuedAt: now())
        let told = await Task { [send] in (try? await send(command))?.accepted == true }.value
        record("Send back to Mac: called off\(told ? "" : ", though the Mac didn't confirm")")
    }

    /// Continue on Mac for a song the Mac's queue doesn't have, as once the
    /// phone has played past it (a station after the Mac's songs, seen 15
    /// November 2026). Music on the Mac can't be told to play a catalogue
    /// song outside the library, but it plays the song's station, which
    /// usually starts with the song (2 of 3 tried). Then the Mac seeks to
    /// where the phone is; otherwise it plays on from the station's first
    /// song. Either way Apple Music here pauses once the Mac plays.
    ///
    /// With `playlist`, a Mac connected to Music that has it plays the
    /// playlist from the song instead, which starts with the song every
    /// time; an older Mac, or one without the playlist, plays the station.
    ///
    /// What the Mac then plays must be what was asked (14 December 2026):
    /// the song, or a station or list that starts on another song, never
    /// the Mac's own queue moving on or another library playlist or album.
    /// Anything else, and Apple Music here plays on (`macPlaysOther`).
    private func sendAsStation(_ here: PhoneNowPlaying, since started: Date, catalogID: String, playlist: PlaylistPlace? = nil,
                               album: AlbumPlace? = nil, station: StationPlace? = nil, shuffledLibrary: Bool? = nil,
                               repeatMode: RepeatMode? = nil, with player: any PhoneMusicPlaying,
                               timeout: TimeInterval) async -> SendBackOutcome {
        let patience = replacing.patience
        let timeout = max(timeout, patience ?? 0)
        let before = latest()
        // Where the phone is and the song's title, so the Mac can seek itself
        // the moment Music starts the song (16 November 2026).
        let nowPlaying = player.nowPlaying()
        let stillTheSong = nowPlaying.map { Self.isSameSong(here, $0) } ?? false
        let position = stillTheSong ? nowPlaying?.position ?? here.position : self.position(of: here, since: started, with: player)
        // A paused phone isn't moving on, so the Mac mustn't add the time
        // since `issuedAt` (it overshot to 10 s instead of 6.5 s in the 19
        // November 2026 soak test).
        let paused = (stillTheSong ? nowPlaying?.isPlaying ?? here.isPlaying : here.isPlaying) == false
        let command = RemoteCommand.playStation(seededBy: catalogID, position: position, title: here.title, playlist: playlist,
                                                album: album, station: station, shuffledLibrary: shuffledLibrary, repeatMode: repeatMode,
                                                positionIsPaused: paused ? true : nil, waitsFor: patience == nil ? nil : timeout,
                                                issuedAt: now())
        let sent = command.id
        guard let ack = await stepAck(command) else { return .macRefused }
        libraryNote.stationFollows = ack.stationFollows == true
        // The Mac started its library at this song (16 December 2026): only
        // this song counts, never one that "starts elsewhere" as a station can.
        let onlyThisSong = ack.startedAtTheSong == true
        let mayCallOff = canCallOff(ack)
        let deadline = now().addingTimeInterval(timeout)
        var other: TrackMetadata?
        var isLast = false
        while !isLast {
            // Always one look after the wait: iOS can hold the app up past its
            // end, and the Mac may have started meanwhile (25 December 2026, on
            // an iPhone: both played, and the app said the Mac hadn't started).
            isLast = now() >= deadline
            if Task.isCancelled { break }
            await refresh()
            if let current = latest(), current.state == .playing, let track = current.track,
               current.revision > (before?.revision ?? 0), track.id != before?.track?.id || track.catalogID == catalogID {
                // By catalogue ID, or as the same recording: the Mac looks an
                // ID up by name, and can find the song on another release.
                let sameTitle = here.title.map { track.title.caseInsensitiveCompare($0) == .orderedSame } == true
                let sameLength = here.duration.map { abs($0 - track.duration) <= ListeningTrack.lengthTolerance } ?? false
                let sameSong = track.catalogID == catalogID || (sameTitle && (track.catalogID == nil || sameLength))
                if !sameSong, !onlyThisSong, Self.startsElsewhere(current, before: before, playlist: playlist, album: album) {
                    // A Mac app from before 24 December 2026 plays the song's
                    // station, which can begin with another song. That was
                    // taken for the hand-over; it isn't one. Stopped there,
                    // and it plays on here.
                    record("Send back to Mac: the Mac started another song; paused there, and Apple Music here plays on")
                    _ = await stepAck(RemoteCommand(kind: .pause, issuedAt: now()))
                    return .macRefused
                }
                if sameSong {
                    arrival.fire()
                    // Paused first, then the Mac's point is checked: a slow Mac
                    // lands a few seconds off, and both played for up to 6 s
                    // meanwhile (25 December 2026, on a locked iPhone).
                    let point = self.position(of: here, since: started, with: player), at = now()
                    let moving = player.nowPlaying()?.isPlaying ?? here.isPlaying
                    let kept = pauseHere(here, since: started, with: player)
                    await seekIfTheMacMissed(point, at: at, moving: moving, saysWhenThere: mayCallOff)
                    memory.save(nil)
                    let what = playlist != nil ? "the song in its playlist" : album != nil ? "the song in its album"
                        : shuffledLibrary == true ? "the song, then the library shuffled" : "the song"
                    record("Send back to Mac: \(what) plays on the Mac from the same point\(kept ? "" : "; Apple Music here is paused")")
                    return kept ? .sentKeptHere : .sentBack
                }
                if other?.id != track.id {
                    other = track
                    record("Send back to Mac: the Mac plays \(track.title), which is neither the song nor where it was asked to play from; waiting")
                }
            } else if let current = latest(), current.state != .playing || current.track?.id != other?.id {
                other = nil
            }
            // Another song chosen here while the Mac was still finding this
            // one: that choice is newer. Without this, the Mac started the old
            // song over it. An older Mac can't be told.
            if mayCallOff, !isLast, !Self.isStill(here, since: started, current: player.nowPlaying(), at: now()) {
                record("Send back to Mac: another song was chosen here meanwhile")
                await callOff(sent)
                return .songChanged
            }
            if !isLast { try? await sleep(0.5) }
        }
        // Nothing the Mac does from here on can be heard of: it mustn't start,
        // or go on. Not long after, when it would be about what's newer.
        if mayCallOff, now() < deadline.addingTimeInterval(Self.callOffLimit) { await callOff(sent) }
        if let other, latest()?.state == .playing, latest()?.track?.id == other.id {
            record("Send back to Mac: the Mac plays \(other.title), not what was asked, after \(Int(timeout)) s; Apple Music here plays on")
            return .macPlaysOther
        }
        record("Send back to Mac: the Mac didn't start the song's station in \(Int(timeout)) s")
        return .macDidNotStart
    }

    /// Whether a song other than the phone's, new on the Mac, is where it
    /// was asked to play from: a station, or the playlist or album, which
    /// can start on another song. Not when it's what the Mac's own queue
    /// had next while it played, nor a library playlist or album that's
    /// neither the one asked for nor the one it had (14 December 2026).
    static func startsElsewhere(_ current: PlaybackMessage, before: PlaybackMessage?, playlist: PlaylistPlace?,
                                album: AlbumPlace?) -> Bool {
        guard let track = current.track else { return false }
        if before?.state == .playing, let next = before?.upNext?.first, isSame(next, as: track) { return false }
        if let list = current.playlist?.name, list != playlist?.name, list != before?.playlist?.name { return false }
        if let title = current.album?.title, title != album?.title, title != before?.album?.title { return false }
        // The playlist or album asked for, but another of its songs: Music was
        // told to start at the song, so this is the wrong song, not a station
        // starting elsewhere (16 December 2026: a wrong album index started a
        // neighbour, and the hand-over was reported done).
        if let playlist, current.playlist?.name == playlist.name { return false }
        // The album by its place, or by the song's own album for a Mac that
        // doesn't name the place: a station rarely starts on a neighbour, and
        // in doubt the phone plays on rather than pausing.
        if let album, current.album?.title == album.title
            || track.album.compare(album.title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame { return false }
        return true
    }

    /// Apple Music here, the same song as `moved`: by catalogue ID when
    /// both have one, else as the listening state tells songs apart.
    static func isSameSong(_ moved: PhoneNowPlaying, _ current: PhoneNowPlaying) -> Bool {
        if let mine = moved.catalogID, let theirs = current.catalogID { return mine == theirs }
        guard let song = moved.track else { return false }
        return current.isSong(song)
    }

    /// Whether Apple Music here still plays the music that moved (14
    /// December 2026): the same song, or nothing, or the next song once the
    /// moved one had time to end by itself. Another song, sooner, is the
    /// person's own choice.
    static func isStill(_ moved: PhoneNowPlaying, since started: Date, current: PhoneNowPlaying?, at now: Date) -> Bool {
        guard let current, current.track != nil || current.catalogID != nil else { return true }
        if isSameSong(moved, current) { return true }
        guard moved.isPlaying, let duration = moved.duration, duration > 0 else { return false }
        return moved.position + now.timeIntervalSince(started) >= duration - seekTolerance
    }

    /// Pauses Apple Music here once the Mac has the music, unless it moved
    /// on to another song of the person's own meanwhile: that plays on
    /// (14 December 2026). True when it was left playing.
    private func pauseHere(_ moved: PhoneNowPlaying, since started: Date, with player: any PhoneMusicPlaying) -> Bool {
        guard let current = player.nowPlaying(), current.isPlaying else { return false }
        guard Self.isStill(moved, since: started, current: current, at: now()) else {
            record("Send back to Mac: Apple Music here moved on to \(current.title ?? "another song") meanwhile, so it plays on")
            return true
        }
        player.pause()
        return false
    }

    /// Where the moved song is here now: Apple Music's position while it
    /// still plays that song, else where it would be by now.
    private func position(of moved: PhoneNowPlaying, since started: Date, with player: any PhoneMusicPlaying) -> TimeInterval {
        if let current = player.nowPlaying(), Self.isSameSong(moved, current) { return current.position }
        return moved.position + (moved.isPlaying ? now().timeIntervalSince(started) : 0)
    }

    /// How far the Mac may be from the phone and still count as there.
    static let seekTolerance: TimeInterval = 3

    /// The Mac seeks itself once the station starts with the song. A Mac
    /// from before 16 November 2026 doesn't, and a seek can go astray, so
    /// give its seek a moment to show, then seek from here if it's still off.
    ///
    /// `point`: where the phone was `at` that moment. `saysWhenThere`: a Mac app
    /// from 25 December 2026 on tells of the song only once it has moved to the
    /// point, so there's nothing to wait for.
    private func seekIfTheMacMissed(_ point: TimeInterval, at: Date, moving: Bool, saysWhenThere: Bool) async {
        func target() -> TimeInterval { point + (moving ? now().timeIntervalSince(at) : 0) }
        // Six looks, 3 s: an older Mac app says where it is after its seek.
        let looks = saysWhenThere ? 1 : 6
        for attempt in 0..<looks {
            if let mac = latest(), abs(mac.elapsed(at: now()) - target()) <= Self.seekTolerance { return }
            if attempt < looks - 1 {
                try? await sleep(0.5)
                await refresh()
            }
        }
        record("Send back to Mac: the Mac didn't seek to the phone's point; seeking from here")
        // Plus about the time the seek takes to land.
        _ = await step(.seek(to: target() + 0.3, issuedAt: now()))
    }

    /// False only when the Mac says no. A reply that doesn't come in time
    /// isn't a no: the relay waits 1.2 s for the Mac, Music can take longer
    /// (as while headphones move back to the Mac), and the step usually
    /// happens anyway. The Mac's state decides afterwards.
    private func step(_ command: RemoteCommand) async -> Bool {
        await stepAck(command) != nil
    }

    /// As `step`, with the Mac's answer: nil when refused. With no answer at
    /// all, an acceptance that says nothing more, so the hand-over carries on.
    private func stepAck(_ command: RemoteCommand) async -> CommandAck? {
        do {
            let ack = try await send(command)
            if !ack.accepted { record("Send back to Mac: \(command.kind.rawValue) refused (\(ack.error?.code.rawValue ?? "no reason"))") }
            return ack.accepted ? ack : nil
        } catch TransportError.commandRejected(let code) {
            record("Send back to Mac: \(command.kind.rawValue) refused (\(code.rawValue))")
            return nil
        } catch {
            record("Send back to Mac: no answer to \(command.kind.rawValue) (\(error.localizedDescription)); carrying on")
            return .accepted(command.id, revision: 0)
        }
    }
}
