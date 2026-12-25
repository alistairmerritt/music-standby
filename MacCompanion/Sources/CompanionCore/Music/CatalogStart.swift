import Foundation
import StandByProtocol

/// An Apple Music album, in the order Music plays it: what's needed to start
/// one of its songs on a Mac whose library doesn't have it.
public struct CatalogAlbum: Equatable, Sendable {
    public struct Song: Equatable, Sendable {
        public var catalogID: String
        public var title: String
        public var duration: TimeInterval

        public init(catalogID: String, title: String, duration: TimeInterval) {
            self.catalogID = catalogID
            self.title = title
            self.duration = duration
        }
    }

    /// The catalogue's album ID: digits only.
    public var id: String
    public var songs: [Song]
    /// As Music names it too.
    public var title: String?

    public init(id: String, songs: [Song], title: String? = nil) {
        self.id = id
        self.songs = songs
        self.title = title
    }

    /// An album known only by one of its songs: Apple's lookup lists some
    /// without any (2 of about 30 in the charts, 25 December 2026). The songs
    /// before it are there without names, so it has its place.
    static func around(_ song: Song, at place: Int, id: String, title: String?) -> CatalogAlbum {
        CatalogAlbum(id: id, songs: Array(repeating: Song(catalogID: "", title: "", duration: 0), count: place) + [song], title: title)
    }
}

public protocol CatalogAlbumLookup: Sendable {
    /// The album this song belongs to. Nil when the catalogue doesn't have
    /// the song here, or didn't answer.
    func album(withSong catalogID: String) async -> CatalogAlbum?
    /// The same, telling the album's ID as soon as it's known: its songs take
    /// a second request.
    func album(withSong catalogID: String, found: @escaping @Sendable (String) async -> Void) async -> CatalogAlbum?
}

extension CatalogAlbumLookup {
    public func album(withSong catalogID: String, found: @escaping @Sendable (String) async -> Void) async -> CatalogAlbum? {
        await album(withSong: catalogID)
    }
}

/// Apple's public lookup, as `ITunesCatalogIDs` uses its search: the song, for
/// its album, then the album's songs. It sends the song's ID and nothing else.
public struct ITunesCatalogAlbums: CatalogAlbumLookup {
    private let country: String
    private let fetch: @Sendable (URL) async throws -> Data

    public init(country: String = Locale.current.region?.identifier ?? "US", fetch: (@Sendable (URL) async throws -> Data)? = nil) {
        self.country = country
        if let fetch {
            self.fetch = fetch
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 4
            configuration.waitsForConnectivity = false
            let session = URLSession(configuration: configuration)
            self.fetch = { url in
                let (data, response) = try await session.data(from: url)
                try ITunesCatalogArtwork.check(response)
                return data
            }
        }
    }

    private struct Answer: Decodable {
        struct Row: Decodable {
            var wrapperType: String?
            var kind: String?
            var trackId: Int?
            var collectionId: Int?
            var trackName: String?
            var collectionName: String?
            var trackTimeMillis: Int?
            var discNumber: Int?
            var trackNumber: Int?
            var isStreamable: Bool?
        }
        var results: [Row]
    }

    public func album(withSong catalogID: String) async -> CatalogAlbum? {
        await album(withSong: catalogID, found: { _ in })
    }

    public func album(withSong catalogID: String, found: @escaping @Sendable (String) async -> Void) async -> CatalogAlbum? {
        guard Self.isID(catalogID),
              let song = await rows(id: catalogID, songs: false)?.first(where: { $0.trackId.map(String.init) == catalogID }),
              song.isStreamable != false, let albumID = song.collectionId else { return nil }
        async let telling: Void = found(String(albumID))
        let answer = await rows(id: String(albumID), songs: true)
        await telling
        let songs = (answer ?? []).filter { $0.wrapperType == "track" && $0.kind == "song" && $0.isStreamable != false && $0.trackId != nil }
            .sorted { ($0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.discNumber ?? 1, $1.trackNumber ?? 0) }
            .map { CatalogAlbum.Song(catalogID: String($0.trackId!), title: $0.trackName ?? "", duration: Double($0.trackTimeMillis ?? 0) / 1000) }
        if songs.contains(where: { $0.catalogID == catalogID }) { return CatalogAlbum(id: String(albumID), songs: songs, title: song.collectionName) }
        // Listed without this song: no use. Listed with none, or not at all:
        // the song's own row says where it is, on a first disc.
        guard songs.isEmpty, song.discNumber ?? 1 == 1, let number = song.trackNumber, (1...200).contains(number), let name = song.trackName else { return nil }
        return .around(.init(catalogID: catalogID, title: name, duration: Double(song.trackTimeMillis ?? 0) / 1000),
                       at: number - 1, id: String(albumID), title: song.collectionName)
    }

    private func rows(id: String, songs: Bool) async -> [Answer.Row]? {
        guard let region = country.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: "https://itunes.apple.com/lookup?id=\(id)\(songs ? "&entity=song&limit=200" : "")&country=\(region)"),
              let data = try? await fetch(url) else { return nil }
        return try? JSONDecoder().decode(Answer.self, from: data).results
    }

    static func isID(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 20 && text.allSatisfy { $0.isASCII && $0.isNumber }
    }
}

/// Starts one exact Apple Music song that isn't in the library (24 December
/// 2026).
///
/// Music has no command for it: AppleScript plays library songs only, and a
/// song's link only shows it. Its station was used instead, and started with
/// another song about half the time. But with nothing loaded (after `stop`),
/// Music's `play` plays the page it shows. So: stop, open the song's album and
/// play, which starts the album's first song; then go to the song, check that
/// it is the song, and move to the phone's point. Whoever calls this keeps
/// Music silent until it returns.
///
/// The album is Music's queue afterwards, so it carries on from the song.
/// Whatever can't be confirmed is stopped, never left playing.
struct CatalogStart {
    enum Outcome: Equatable, Sendable {
        /// Playing the song asked for, from the point asked for.
        case playing(steps: Int)
        /// Music was stopped: it didn't get to the song. Never another song.
        case failed(String)
        /// Someone chose something else meanwhile. Stopped on the way, Music
        /// can still start what it was asked for last.
        case cancelled(onTheWay: Bool)
    }

    let controller: MusicController
    /// Goes straight to a song in Up Next; without it, one song at a time.
    let queue: (any MusicRemoteQueueing)?
    /// When to give up, before the phone does.
    let deadline: Date
    var now: @Sendable () -> Date = { Date() }
    var poll: Duration = .milliseconds(60)
    /// Each step as it happens, for the log: never a name.
    var trace: @Sendable (String) -> Void = { _ in }
    /// Music ignores `play` until the page is ready (0.5 to 4 s measured).
    var playAgainAfter: TimeInterval = 0.5
    /// The page is asked for again when it hasn't loaded by then.
    var openAgainAfter: TimeInterval = 4
    /// How long one skip may take to show (0.4 to 0.8 s measured).
    var stepWait: TimeInterval = 4

    /// How long to try: the phone waits 15 s from when it asked.
    static let allowance: TimeInterval = 13
    /// Longer when the phone says it waits longer (`waitsFor`), always giving
    /// up 2 s before it does: a start any later would have both playing. Rarely
    /// played music took 9 to 16 s (25 December 2026).
    static func allowance(phoneWaits: TimeInterval?) -> TimeInterval {
        guard let phoneWaits, phoneWaits.isFinite else { return allowance }
        return min(28, max(allowance, phoneWaits - 2))
    }
    /// With less than this left there's no point in stopping what plays now.
    static let leastTime: TimeInterval = 5

    /// How long a seek must hold to count.
    var holdsFor: TimeInterval = 0.8

    /// Songs one at a time takes too long past this many: about 1.7 s each on
    /// real Music, of the 13 there are.
    static let stepsAtMost = 5

    static func albumURL(id: String, region: String? = Locale.current.region?.identifier) -> String? {
        guard ITunesCatalogAlbums.isID(id) else { return nil }
        let storefront = (region ?? "us").lowercased().filter { $0.isASCII && $0.isLetter }
        return "music://music.apple.com/\(storefront.count == 2 ? storefront : "us")/album/\(id)"
    }

    /// The song's own station, only ever to unload live radio.
    static func stationURL(seededBy catalogID: String, region: String? = Locale.current.region?.identifier) -> String? {
        albumURL(id: catalogID, region: region)?.replacingOccurrences(of: "/album/", with: "/station/ra.")
    }

    /// The station the phone was playing, by its own ID.
    static func stationURL(_ place: StationPlace, region: String? = Locale.current.region?.identifier) -> String? {
        guard place.isValid else { return nil }
        return stationURL(seededBy: "0", region: region)?.replacingOccurrences(of: "/station/ra.0", with: "/station/\(place.id)")
    }

    /// Whether it's worth stopping what's loaded for: false when the song is
    /// too far into its album to be reached in time.
    static func canReach(_ index: Int, connected: Bool) -> Bool {
        connected ? index < PlaybackReach.jump : index <= stepsAtMost
    }

    private enum PlaybackReach { static let jump = 200 }

    /// Whether this can be one of the album's songs, started late.
    static func isLate(_ track: MusicTrack, from album: CatalogAlbum, title: String?) -> Bool {
        album.songs.contains { !$0.title.isEmpty && isSong(track, titles: [$0.title], duration: $0.duration) }
            || title.map { ITunesCatalogArtwork.normalized($0) == ITunesCatalogArtwork.normalized(track.title) } == true
            || album.title.map { ITunesCatalogArtwork.normalized($0) == ITunesCatalogArtwork.normalized(track.album) } == true
    }

    /// `pageOpened`: Music was asked for the album's page already, while it
    /// went on with what it was playing.
    func start(_ catalogID: String, title: String?, in album: CatalogAlbum, pageOpened: Bool = false, position: @escaping @Sendable () -> TimeInterval) async -> Outcome {
        guard let index = album.songs.firstIndex(where: { $0.catalogID == catalogID }), let url = Self.albumURL(id: album.id) else {
            return .failed("the song isn't in its album's list")
        }
        let wanted = album.songs[index]
        let titles = [wanted.title, title].compactMap { $0 }

        if Task.isCancelled { return .cancelled(onTheWay: false) }
        // Nothing loaded, or `play` would resume that instead of the page.
        guard await controller.perform(.stop) == .performed else { return .failed("Music didn't stop") }
        guard await wait(until: { $0.state == .stopped || $0.track == nil }, for: 2) != nil else { return await giveUp("Music didn't stop") }
        trace("stopped")
        var pageOpened = pageOpened
        // After live radio, `stop` leaves Music paused with nothing loaded, and
        // no page starts then, however often it's asked (25 December 2026).
        // Anything else loaded and stopped clears it: the song's station will do.
        if await wait(until: { $0.state == .stopped }, for: 1.2) == nil, await controller.glance().track == nil {
            trace("stuck after live radio")
            if let station = Self.stationURL(seededBy: catalogID) { _ = await controller.openLocation(station) }
            _ = await wait(until: { $0.track != nil }, for: 7)
            _ = await controller.perform(.stop)
            guard await wait(until: { $0.state == .stopped }, for: 2) != nil else { return await giveUp("Music didn't stop") }
            pageOpened = false
        }
        _ = await controller.setShuffle(false)
        if !pageOpened {
            guard case .performed = await controller.openLocation(url) else { return await giveUp("Music didn't open the album") }
        }
        var openedAt = now()

        // The album's first song, unheard: the companion has Music's volume at
        // 0 until this returns. `play` can come while Music still shows the
        // page before this one, and plays that: unload it and ask again.
        let inAlbum = { (track: MusicTrack) in
            Self.isSong(track, titles: titles, duration: wanted.duration)
                || album.songs.contains { !$0.title.isEmpty && Self.isSong(track, titles: [$0.title], duration: $0.duration) }
                || (album.songs.first?.title.isEmpty == true && album.title.map { ITunesCatalogArtwork.normalized($0) == ITunesCatalogArtwork.normalized(track.album) } == true)
        }
        var askedAt = Date.distantPast
        var first: MusicTrack?
        while first == nil {
            if let end = over() { return await giveUp(end) }
            if now().timeIntervalSince(openedAt) >= openAgainAfter {
                trace("open the album again")
                _ = await controller.openLocation(url)
                openedAt = now()
            }
            if now().timeIntervalSince(askedAt) >= playAgainAfter {
                if await controller.perform(.play) == .notRunning { return await giveUp("Music quit") }
                askedAt = now()
            }
            if let track = await controller.glance().track {
                if inAlbum(track) { first = track; break }
                _ = await controller.perform(.stop)
                askedAt = now()
            }
            try? await Task.sleep(for: poll)
        }
        guard let first else { return await giveUp("Music didn't start the album") }

        trace("the album is loaded")
        var steps = 0
        // Songs before it that can't be told from it: an album can have the
        // same recording twice.
        var alike = album.songs[..<index].filter { song in
            titles.contains { ITunesCatalogArtwork.normalized($0) == ITunesCatalogArtwork.normalized(song.title) }
                && abs(song.duration - wanted.duration) <= ITunesCatalogArtwork.durationTolerance
        }.count
        let isWanted = { (track: MusicTrack) in
            guard Self.isSong(track, titles: titles, duration: wanted.duration) else { return false }
            if alike > 0 { alike -= 1; return false }
            return true
        }
        let there = { (read: MusicSnapshot) in read.track.map { Self.isSong($0, titles: titles, duration: wanted.duration) } ?? false }
        if !isWanted(first) {
            var arrived = false
            var jump: QueueEditOutcome?
            if index > 0, let queue { jump = await queue.playUpNext(at: index - 1, title: wanted.title, catalogID: nil) }
            trace("jump to song \(index + 1): \(jump.map(String.init(describing:)) ?? "not connected")")
            if jump == .done {
                steps = 1
                // The jump is confirmed, so however slowly the song loads it's
                // waited for: a skip now would go past it. Only another song
                // that is really playing means the jump went elsewhere.
                var elsewhere: MusicTrack?
                let read = await wait(until: { read in
                    if there(read) { return true }
                    guard let track = read.track, track.title != first.title || track.trackID != first.trackID,
                          read.state == .playing, read.position > 0.3 else { elsewhere = nil; return false }
                    defer { elsewhere = track }
                    return elsewhere == track
                }, for: 30)   // the deadline comes first
                arrived = read.map(there) ?? false
                trace(arrived ? "there" : "not there: \(Self.gap(await controller.glance().track, wanted))")
            }
            // One at a time, each seen before the next: Music drops skips
            // sent faster than it moves.
            var current = first
            while !arrived {
                if let end = over() { return await giveUp(end) }
                guard steps <= Self.stepsAtMost + 1, case .performed = await controller.perform(.next) else { return await giveUp("the song wasn't found in the album") }
                steps += 1
                let last = current
                // While a song loads, its name and length can be the last
                // one's for a moment: only two reads alike count.
                guard let next = await settled(after: last) else { return await giveUp("Music didn't move to the next song") }
                current = next
                arrived = isWanted(current)
            }
        }
        if let end = over() { return await giveUp(at: there, end) }

        // A seek before a streamed song is under way is lost, so once it
        // moves. Music can miss the `play` too, so while it stays paused
        // it's asked again.
        var moving = false
        while !moving, over() == nil {
            if await controller.glance().state != .playing, await controller.perform(.play) == .notRunning { return await giveUp("Music quit") }
            moving = await wait(until: { $0.state == .playing && $0.position > 0 && there($0) }, for: 1.5) != nil
        }
        guard moving else { return await giveUp(at: there, "Music didn't play the song") }
        trace("the song is moving")
        var held = false
        // And one just after can be undone as it goes on loading (seen to
        // start again from 0:00), so until it has held for a moment.
        for _ in 0..<4 {
            let target = position()
            guard target > 1, wanted.duration <= 0 || target < wanted.duration - 2, over() == nil else { break }
            _ = await controller.seek(to: target)
            trace("seek")
            let near = { (read: MusicSnapshot) in abs(read.position - position()) <= 2 }
            guard await wait(until: near, for: 1) != nil else { continue }
            // Watched while it holds: this song, playing, and moving on. That
            // is the last word below as well, had once.
            var from: TimeInterval?
            var last: TimeInterval = 0
            var steady = true
            if await wait(until: { read in
                guard near(read) else { return true }
                steady = steady && there(read) && read.state == .playing
                from = from ?? read.position
                last = read.position
                return false
            }, for: holdsFor) == nil {
                held = steady && last - (from ?? last) >= 0.2
                break
            }
            trace("the seek didn't hold")
        }
        if held, over() == nil { return .playing(steps: steps) }
        // The last word is Music's: this song, and moving. After a seek into
        // what hasn't loaded, it can stop there, paused at the right point
        // (24 December 2026, with a real iPhone, which never heard it play).
        var before: TimeInterval?
        var asked = now()
        var replays = 0
        while over() == nil {
            let read = await controller.glance()
            guard there(read) else {
                // A moment's flicker while it loads, or another song.
                guard read.state != .notRunning, await wait(until: there, for: 1) != nil else { return await giveUp(at: there, "Music plays another song") }
                continue
            }
            if read.state == .playing {
                if let last = before, read.position - last >= 0.2, read.position - last < 5 { return .playing(steps: steps) }
                before = before.map { min($0, read.position) } ?? read.position
            } else {
                before = nil
                if now().timeIntervalSince(asked) >= 0.5 {
                    // More than that and it's someone here who keeps pausing it.
                    guard replays < 3 else { return await giveUp(at: there, "Music was paused here") }
                    replays += 1
                    trace("stopped short; play again")
                    _ = await controller.perform(.play)
                    asked = now()
                }
            }
            try? await Task.sleep(for: poll)
        }
        return await giveUp(at: there, over() ?? "out of time")
    }

    /// The same title and about the same length. Titles alone aren't enough:
    /// an album can have two songs of one name.
    static func isSong(_ track: MusicTrack, titles: [String], duration: TimeInterval) -> Bool {
        let mine = ITunesCatalogArtwork.normalized(track.title)
        guard titles.contains(where: { $0.compare(track.title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            || (!mine.isEmpty && ITunesCatalogArtwork.normalized($0) == mine) }) else { return false }
        return duration <= 0 || track.duration <= 0 || abs(track.duration - duration) <= ITunesCatalogArtwork.durationTolerance
    }

    /// How a song differs from the one wanted, without naming either.
    private static func gap(_ track: MusicTrack?, _ wanted: CatalogAlbum.Song) -> String {
        guard let track else { return "nothing loaded" }
        let same = ITunesCatalogArtwork.normalized(track.title) == ITunesCatalogArtwork.normalized(wanted.title)
        return "\(same ? "same" : "another") title, \(Int(track.duration)) s for \(Int(wanted.duration)) s"
    }

    private func over() -> String? {
        Task.isCancelled ? "cancelled" : now() >= deadline ? "out of time" : nil
    }

    /// The next song, once two reads in a row agree on it.
    private func settled(after last: MusicTrack) async -> MusicTrack? {
        var seen: MusicTrack?
        return await wait(until: { read in
            guard let track = read.track, track.title != last.title || track.trackID != last.trackID else { seen = nil; return false }
            defer { seen = track }
            return seen == track
        }, for: stepWait)?.track
    }

    private func wait(until done: (MusicSnapshot) -> Bool, for limit: TimeInterval) async -> MusicSnapshot? {
        let end = min(now().addingTimeInterval(limit), deadline)
        repeat {
            let read = await controller.glance()
            if done(read) { return read }
            if Task.isCancelled || read.state == .notRunning { return nil }
            try? await Task.sleep(for: poll)
        } while now() < end
        return nil
    }

    /// Never leaves Music playing a song nobody asked for, whether this ran
    /// out of time or was cancelled: the volume is about to come back.
    /// Cancelled at the song itself, it's left for whatever cancelled it, as a
    /// pause there should find it.
    private func giveUp(at there: ((MusicSnapshot) -> Bool)? = nil, _ reason: String) async -> Outcome {
        if Task.isCancelled, let there, await there(controller.glance()) { return .cancelled(onTheWay: false) }
        _ = await controller.perform(.stop)
        return Task.isCancelled ? .cancelled(onTheWay: true) : .failed(reason)
    }
}
