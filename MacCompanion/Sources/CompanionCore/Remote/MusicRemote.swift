import Foundation
import Network
import os
import StandByProtocol

/// The companion paired with Music as a remote, the way Apple's iTunes Remote
/// app pairs: the GUID the companion gave Music, and the Bonjour name of
/// Music's `_touch-able._tcp` service that paired with it.
public struct MusicRemotePairing: Codable, Equatable, Sendable {
    public var guid: String
    public var serviceName: String

    public init(guid: String, serviceName: String) {
        self.guid = guid
        self.serviceName = serviceName
    }
}

/// What Music's remote protocol adds to AppleScript: the current song's Apple
/// Music catalogue ID, Up Next, and where the song plays from (17 November
/// 2026): a library playlist or album, in order or shuffled, the whole
/// library shuffled, or Apple Music outside the library. At most one of
/// `playlist`, `album`, `shuffledLibrary` and `fromAppleMusic` is set.
public struct RemoteQueue: Equatable, Sendable {
    public var catalogID: String?
    public var upNext: [QueuedTrack]
    public var playlist: PlaylistPlace?
    public var album: AlbumPlace?
    public var shuffledLibrary: Bool?
    public var fromAppleMusic: Bool?
    public var repeatMode: RepeatMode?
    /// Music's shuffle. Sent with `fromAppleMusic` until 7 December 2026,
    /// with any source since.
    public var shuffled: Bool?
    /// True when the remote that read this takes the queue's commands
    /// (`MusicRemoteQueueing`): the phone then shows its controls.
    public var queueControls: Bool?
    /// Where Autoplay's songs begin in `upNext`, from 0. Nil when none of
    /// them are in it.
    public var autoplayFrom: Int?
    /// False when Music won't change its shuffle or repeat for what's
    /// playing, as in Autoplay (`caas` and `caar`, 7 December 2026).
    public var canShuffle: Bool?
    public var canRepeat: Bool?

    public init(catalogID: String?, upNext: [QueuedTrack], playlist: PlaylistPlace? = nil, album: AlbumPlace? = nil,
                shuffledLibrary: Bool? = nil, fromAppleMusic: Bool? = nil, repeatMode: RepeatMode? = nil, shuffled: Bool? = nil,
                queueControls: Bool? = nil, autoplayFrom: Int? = nil, canShuffle: Bool? = nil, canRepeat: Bool? = nil) {
        self.catalogID = catalogID
        self.upNext = upNext
        self.playlist = playlist
        self.album = album
        self.shuffledLibrary = shuffledLibrary
        self.fromAppleMusic = fromAppleMusic
        self.repeatMode = repeatMode
        self.shuffled = shuffled
        self.queueControls = queueControls
        self.autoplayFrom = autoplayFrom
        self.canShuffle = canShuffle
        self.canRepeat = canRepeat
    }

    /// What a hand-over carries apart from the songs: where they come from,
    /// shuffle and repeat. With whether Music will change those two, for
    /// the queue's buttons.
    public var context: [String] {
        [playlist.map { "\($0.name)|\($0.isShuffled)" } ?? "-", album.map { "\($0.title)|\($0.isShuffled)" } ?? "-",
         "\(shuffledLibrary == true)", "\(fromAppleMusic == true)", repeatMode?.rawValue ?? "-", "\(shuffled == true)",
         "\(canShuffle ?? true)", "\(canRepeat ?? true)"]
    }

    /// Where the song plays from, for the queue log: never a name.
    public var sourceSummary: String {
        if let playlist { return "a playlist\(playlist.isShuffled ? ", shuffled" : ""), song \(playlist.index + 1) of \(playlist.count)" }
        if let album { return "an album\(album.isShuffled ? ", shuffled" : ""), song \(album.index + 1) of \(album.count)" }
        if shuffledLibrary == true { return "the library, shuffled" }
        if fromAppleMusic == true { return "Apple Music, outside the library" }
        return "nothing named"
    }
}

/// Continue on Mac's other half: Music plays a library playlist from one of
/// its songs, as Apple's Remote app does, so a playlist started on the
/// iPhone carries on here instead of becoming the song's station.
public protocol MusicRemotePlaying: Sendable {
    func play(_ catalogID: String, in place: PlaylistPlace) async -> PlaylistPlayOutcome
    /// Plays the library album that has this song, on from it in album
    /// order. `beforeStart` runs just before Music is told, only once the
    /// album is found: the companion turns shuffle off there.
    func playAlbum(_ catalogID: String, in place: AlbumPlace, beforeStart: @escaping @Sendable () async -> Void) async -> PlaylistPlayOutcome
    /// Plays this library song with the library around it, so that turning
    /// shuffle on afterwards shuffles the whole library and keeps the song:
    /// Music's `cue` over the song's album, from the song, plays in the
    /// library's context ("Library" is then the current playlist, seen 17
    /// November 2026). `beforeStart` turns shuffle off first, or Music
    /// would start on another song. `.notHere` when the library hasn't the song.
    func playInLibrary(_ catalogID: String, beforeStart: @escaping @Sendable () async -> Void) async -> PlaylistPlayOutcome
    /// Music's persistent IDs (16 hex digits, upper case) for the songs with
    /// this catalogue ID, from the last read of Music's table: how Continue
    /// on Mac checks that the song it asked for is the one that started,
    /// rather than going by its title (16 December 2026). Empty when unknown.
    func persistentIDs(forCatalogID catalogID: String) async -> Set<String>
}

extension MusicRemotePlaying {
    public func playAlbum(_ catalogID: String, in place: AlbumPlace, beforeStart: @escaping @Sendable () async -> Void) async -> PlaylistPlayOutcome {
        .failed("this remote can't play an album")
    }
    public func playInLibrary(_ catalogID: String, beforeStart: @escaping @Sendable () async -> Void) async -> PlaylistPlayOutcome {
        .failed("this remote can't play from the library")
    }
    public func persistentIDs(forCatalogID catalogID: String) async -> Set<String> { [] }
}

/// The queue's controls (7 December 2026): play a song from Up Next, as
/// tapping it in Music does, and clear Up Next. Shuffle and repeat go by
/// AppleScript, as for a hand-over.
public protocol MusicRemoteQueueing: Sendable {
    /// Plays the song the phone showed at `index` of Up Next (from 0). Music
    /// is read first: a song that has moved since is found again by its
    /// title and catalogue ID. Music drops the songs above it from Up Next.
    func playUpNext(at index: Int, title: String, catalogID: String?) async -> QueueEditOutcome
    /// Empties Up Next. The song playing carries on.
    func clearUpNext() async -> QueueEditOutcome
    /// Whether Music will change its shuffle and repeat now, read afresh;
    /// nil when it can't say. In Autoplay it takes the change and does
    /// nothing (7 December 2026).
    func modesAvailable() async -> (shuffle: Bool?, repeating: Bool?)
}

public enum QueueEditOutcome: Equatable, Sendable {
    case done
    /// Up Next no longer has the song.
    case changed
    /// Music shouldn't be asked: Clear would end a station.
    case unavailable
    /// Music couldn't be reached, or refused.
    case failed(String)
}

public enum PlaylistPlayOutcome: Equatable, Sendable {
    /// Music plays the playlist from the song, which is at this place (from 0).
    case played(index: Int)
    /// No playlist of that name in this library has the song.
    case notHere
    /// Music couldn't be reached, or refused.
    case failed(String)
}

public protocol MusicRemoteReading: Sendable {
    /// The current song's catalogue ID (by its persistent ID), and Up Next.
    /// Nil when Music can't be reached or has forgotten the pairing.
    func queue(current track: MusicTrack?) async -> RemoteQueue?
    /// True once Music has answered that it no longer knows this pairing
    /// (Forget All Remotes, or a changed library): connect again.
    var isForgottenByMusic: Bool { get async }
    /// Music's own now-playing artwork, when Music is still playing this
    /// track. Nil when it isn't, has none, or can't be reached.
    func artwork(for track: MusicTrack) async -> Data?
}

extension MusicRemoteReading {
    public func artwork(for track: MusicTrack) async -> Data? { nil }
    public var isForgottenByMusic: Bool { get async { false } }
}

public enum MusicRemoteStatus: Equatable, Sendable {
    case unknown, connected, unreachable
    /// Music answered 503 to the pairing: "Forget All Remotes" was used, or
    /// Music's library changed. Pair again.
    case unpaired
}

/// HTTP to Music on this Mac. A seam for tests.
public protocol LocalHTTP: Sendable {
    func get(port: Int, path: String) async throws -> (status: Int, body: Data)
}

public struct URLSessionLocalHTTP: LocalHTTP {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 4
        configuration.httpAdditionalHeaders = ["Viewer-Only-Client": "1", "User-Agent": "Remote/1021"]
        session = URLSession(configuration: configuration)
    }

    public func get(port: Int, path: String) async throws -> (status: Int, body: Data) {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { throw URLError(.badURL) }
        let (data, response) = try await session.data(from: url)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }
}

/// Reads Music's Up Next and catalogue IDs over DACP. Verified against Music
/// on macOS 27 on 12 November 2026 with a test remote: every one of 12,679
/// library songs carried a catalogue ID (`aeSI`, `com.apple.itunes.itms-songid`)
/// that Apple's lookup confirmed, and `mper` equals AppleScript's persistent ID.
///
/// Its actions, from 17 November 2026, are for Continue on Mac: `play(_:in:)`
/// starts a library playlist from a song (`playspec`), and `playAlbum` and
/// `playInLibrary` start a library album from one (`cue`). Everything else
/// only reads: it never skips or changes volume.
public actor MusicRemoteClient: MusicRemoteReading, MusicRemotePlaying, MusicRemoteQueueing {
    public static let libraryRefreshInterval: TimeInterval = 60

    private let pairing: MusicRemotePairing
    private let http: any LocalHTTP
    private let locate: @Sendable (String) async -> Int?
    private let now: @Sendable () -> Date
    private var port: Int?
    private var session: UInt64?
    private var catalogByPersistentID: [String: String] = [:]
    private var catalogByItemID: [UInt64: String] = [:]
    /// Each item number's title when the table was read: Music renumbers
    /// its songs when it restarts, so a title that differs means a stale table.
    private var nameByItemID: [UInt64: String] = [:]
    /// Catalogue ID → the album (`asai`) its library song is on.
    private var albumByCatalog: [String: UInt64] = [:]
    private var libraryReadAt: Date?
    /// The library's `miid`: `playspec` names the database by it.
    private var databaseID: UInt64?
    private var playlists: [UInt64: RemotePlaylist] = [:]
    private var playlistsReadAt: Date?
    private var songsByPlaylist: [UInt64: PlaylistSongs] = [:]
    private var songsByAlbum: [UInt64: AlbumSongs] = [:]
    public private(set) var status: MusicRemoteStatus = .unknown
    public var isForgottenByMusic: Bool { status == .unpaired }

    public init(pairing: MusicRemotePairing, http: any LocalHTTP = URLSessionLocalHTTP(),
                locate: @escaping @Sendable (String) async -> Int? = { await MusicRemoteLocator.port(serviceName: $0) },
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.pairing = pairing
        self.http = http
        self.locate = locate
        self.now = now
    }

    private enum Failure: Error { case unpaired, unreachable }

    public func queue(current track: MusicTrack?) async -> RemoteQueue? {
        let persistentID = track?.persistentID?.uppercased()
        do {
            if catalogByItemID.isEmpty || (persistentID.map { catalogByPersistentID[$0] == nil } ?? false) {
                try await refreshLibrary()
            }
            var body = try await get("/ctrl-int/1/playqueue-contents?span=\(PlaybackMessage.upNextLimit)")
            status = .connected
            // Music numbers its songs afresh when it restarts, so a table read
            // before then names other songs: the album's neighbours, the
            // artist's other songs (1 December 2026, Music restarted at 09:56
            // and the table was from 29 November). Read the library again,
            // within the once-a-minute limit, and Up Next with it.
            if needsLibraryRead(for: body), let readAt = libraryReadAt,
               now().timeIntervalSince(readAt) >= Self.libraryRefreshInterval {
                try await refreshLibrary()
                body = try await get("/ctrl-int/1/playqueue-contents?span=\(PlaybackMessage.upNextLimit)")
            }
            let catalogID = persistentID.flatMap { catalogByPersistentID[$0] }
            let upNext = upNext(from: body)
            var queue = RemoteQueue(catalogID: catalogID, upNext: upNext)
            // Best effort: without these, Continue on iPhone takes Up Next's songs.
            let modes = try? await playModes()
            queue.repeatMode = modes?.repeatMode
            switch try? await source(current: catalogID, artist: track?.artist, upNext: queueSpecs(from: body), entries: upNext,
                                     shuffled: modes?.shuffled ?? false) {
            case .playlist(let place)?: queue.playlist = place
            case .album(let place)?: queue.album = place
            case .shuffledLibrary?: queue.shuffledLibrary = true
            case .appleMusic?: queue.fromAppleMusic = true
            case .unknown?, nil: break
            }
            // Whatever the source, since the queue's Shuffle button shows it
            // (7 December 2026). Before, only with `fromAppleMusic`: the
            // phone's hand-over still reads it only then.
            queue.shuffled = modes?.shuffled
            queue.canShuffle = modes?.canShuffle
            queue.canRepeat = modes?.canRepeat
            queue.queueControls = true
            queue.autoplayFrom = Self.autoplayFrom(in: queueSections(in: body), upNext: upNext.count)
            return queue
        } catch Failure.unpaired {
            status = .unpaired
        } catch {
            status = .unreachable
            port = nil
            session = nil
        }
        return nil
    }

    public func persistentIDs(forCatalogID catalogID: String) async -> Set<String> {
        Set(catalogByPersistentID.filter { $0.value == catalogID }.keys)
    }

    /// `nowplayingartwork` at 600 px, after checking Music's now-playing title
    /// and artist are the track's, so a skip in between can't hand over the
    /// wrong cover. Measured 12 Nov 2026 on a song streamed from Apple Music,
    /// not in the library: AppleScript had no artwork, this had Music's 600 px
    /// cover (a 488 KB PNG) in 97 ms.
    public func artwork(for track: MusicTrack) async -> Data? {
        do {
            let status = DMAPNode.parse(try await get("/ctrl-int/1/playstatusupdate?revision-number=1"))
            func same(_ tag: String, _ value: String) -> Bool {
                status.first(tag).map { $0.string.compare(value, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame } ?? false
            }
            guard same("cann", track.title), same("cana", track.artist) else { return nil }
            let image = try await get("/ctrl-int/1/nowplayingartwork?mw=600&mh=600")
            return image.isEmpty ? nil : image
        } catch {
            return nil
        }
    }

    /// Persistent ID → catalogue ID for the whole library: about 0.3 s for
    /// 12,679 songs. At most once a minute, so a song Music doesn't know
    /// (the radio, say) doesn't cost a library read each time.
    private func refreshLibrary() async throws {
        if let readAt = libraryReadAt, now().timeIntervalSince(readAt) < Self.libraryRefreshInterval { return }
        libraryReadAt = now()
        let databases = DMAPNode.parse(try await get("/databases"))
        guard let database = databases.first("mlcl")?.first("miid")?.integer else { throw Failure.unreachable }
        databaseID = database
        let meta = "dmap.itemid,dmap.itemname,dmap.persistentid,com.apple.itunes.itms-songid,daap.songalbumid"
        let items = DMAPNode.parse(try await get("/databases/\(database)/items?type=music&meta=\(meta)"))
        var byPersistentID: [String: String] = [:]
        var byItemID: [UInt64: String] = [:]
        var names: [UInt64: String] = [:]
        var albums: [String: UInt64] = [:]
        for item in items.first("mlcl")?.all("mlit") ?? [] {
            guard let catalog = item.all("aeSI").first?.integer, catalog != 0 else { continue }
            if let persistent = item.all("mper").first?.integer {
                byPersistentID[String(format: "%016llX", persistent)] = String(catalog)
            }
            if let id = item.all("miid").first?.integer {
                byItemID[id] = String(catalog)
                if let name = item.all("minm").first?.string { names[id] = name }
            }
            if let album = item.all("asai").first?.integer, album != 0 { albums[String(catalog)] = album }
        }
        catalogByPersistentID = byPersistentID
        catalogByItemID = byItemID
        nameByItemID = names
        albumByCatalog = albums
    }

    /// Up Next's songs, each with its item number and the title Music
    /// gives it there.
    private func queueItems(in body: Data) -> [(entry: DMAPNode, item: UInt64, title: String)] {
        let items = (DMAPNode.parse(body).first("mlcl")?.all("mlit") ?? []).compactMap { entry -> (entry: DMAPNode, item: UInt64, title: String)? in
            guard let spec = entry.all("ceQs").first?.value, spec.count == 16 else { return nil }
            return (entry, spec.suffix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }, entry.all("ceQn").first?.string ?? "")
        }
        // Only as many as Up Next's sections count. With a station's next
        // song cleared, Music listed the song playing as an item outside
        // every section (7 December 2026), and the phone showed it as next.
        let sections = queueSections(in: body)
        guard !sections.isEmpty else { return items }
        let counted = sections.filter { ![Self.historySection, Self.currentSection].contains($0.key) }.reduce(0) { $0 + Int(clamping: $1.count) }
        return Array(items.prefix(counted))
    }

    /// The table's catalogue ID for an Up Next song, unless the table names
    /// that item number differently: then it's another song now.
    private func catalogID(item: UInt64, title: String) -> String? {
        guard let catalog = catalogByItemID[item] else { return nil }
        if let name = nameByItemID[item], name != title { return nil }
        return catalog
    }

    /// True when the table names an Up Next song's item number differently:
    /// Music has renumbered its songs since. A song missing from the table
    /// doesn't count: Apple Music's songs outside the library never are.
    func needsLibraryRead(for body: Data) -> Bool {
        queueItems(in: body).prefix(PlaybackMessage.upNextLimit).contains { found in
            nameByItemID[found.item].map { $0 != found.title } ?? false
        }
    }

    /// Where each Up Next song comes from, in order: its playlist and its
    /// place there (`ceQs`, as `upNext(from:)` reads it).
    func queueSpecs(from body: Data) -> [QueueSpec] {
        (DMAPNode.parse(body).first("mlcl")?.all("mlit") ?? []).compactMap { entry in
            guard let spec = entry.all("ceQs").first?.value, spec.count == 16 else { return nil }
            func word(_ i: Int) -> UInt64 { spec.dropFirst(i * 4).prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
            return QueueSpec(playlist: word(1), playlistItem: word(2), item: word(3))
        }
    }

    // MARK: Where the song plays from (17 November 2026)

    enum QueueSource: Equatable {
        case playlist(PlaylistPlace), album(AlbumPlace), shuffledLibrary, appleMusic, unknown
    }

    /// Music's shuffle (`cash`) and repeat (`carp`: 0 off, 1 one, 2 all),
    /// and whether it will change them (`caas` and `caar`).
    private func playModes() async throws -> PlayModes {
        Self.playModes(in: DMAPNode.parse(try await get("/ctrl-int/1/playstatusupdate?revision-number=1")))
    }

    public func modesAvailable() async -> (shuffle: Bool?, repeating: Bool?) {
        guard let modes = try? await playModes() else { return (nil, nil) }
        return (modes.canShuffle, modes.canRepeat)
    }

    struct PlayModes: Equatable {
        var shuffled: Bool
        var repeatMode: RepeatMode?
        var canShuffle: Bool?
        var canRepeat: Bool?
    }

    /// `caas` and `caar` look like the shuffle and repeat states Music
    /// offers, a bit each, with 1 for off. They were 2 and 6 with a playlist
    /// or album, and 1 and 1 in Autoplay, where Music took `set shuffle
    /// enabled`, `set song repeat` and `dacp.shufflestate` and changed
    /// nothing (7 December 2026). Any state besides off means it can.
    static func playModes(in status: [DMAPNode]) -> PlayModes {
        let repeatMode: RepeatMode? = switch status.first("carp")?.integer {
        case 0?: .off
        case 1?: .one
        case 2?: .all
        default: nil
        }
        return PlayModes(shuffled: (status.first("cash")?.integer ?? 0) != 0, repeatMode: repeatMode,
                         canShuffle: status.first("caas")?.integer.map { $0 & ~1 != 0 },
                         canRepeat: status.first("caar")?.integer.map { $0 & ~1 != 0 })
    }

    /// Where the current song plays from. Music doesn't say (`canp` names
    /// no playlist), but each Up Next song carries its playlist (seen 17
    /// November 2026):
    /// - a library playlist names itself, in order or shuffled;
    /// - an album played from the library, and the whole library shuffled,
    ///   both name the library itself (62) or Music's "Music" list, so the
    ///   songs tell them apart;
    /// - an Apple Music playlist or album outside the library, and a
    ///   station, name none (0).
    /// Songs added with Play Next can make it `.unknown`, which is safe:
    /// Continue on iPhone then takes Up Next's songs, as before.
    func source(current catalogID: String?, artist: String?, upNext specs: [QueueSpec], entries: [QueuedTrack],
                shuffled: Bool) async throws -> QueueSource {
        guard let first = specs.first else { return .unknown }
        if specs.allSatisfy({ $0.playlist == 0 }) { return .appleMusic }
        guard let catalogID, first.playlist != 0, let container = try await knownPlaylist(first.playlist) else { return .unknown }
        if container.isOwn {
            if !shuffled { return try await playlistPlace(current: catalogID, upNext: specs).map(QueueSource.playlist) ?? .unknown }
            return try await shuffledPlaylistPlace(current: catalogID, in: container, upNext: specs).map(QueueSource.playlist) ?? .unknown
        }
        guard container.isLibrary, specs.prefix(Self.inOrderCheck).allSatisfy({ $0.playlist == container.id }) else { return .unknown }
        if let album = try await albumPlace(current: catalogID, upNext: specs, shuffled: shuffled) { return .album(album) }
        guard shuffled else { return .unknown }   // the library in order, as Songs lists it: Up Next covers it
        // An artist or genre shuffled from the library looks the same to
        // Music; the whole library won't give one artist several times running.
        func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let artists = entries.prefix(Self.inOrderCheck).map { fold($0.artist) }
        if artists.count >= 2, let artist, artists.allSatisfy({ $0 == fold(artist) }) { return .unknown }
        return .shuffledLibrary
    }

    /// A library playlist played shuffled: Up Next's first songs all come
    /// from it, in no order, and it has the current song.
    private func shuffledPlaylistPlace(current catalogID: String, in playlist: RemotePlaylist,
                                       upNext specs: [QueueSpec]) async throws -> PlaylistPlace? {
        guard specs.prefix(Self.inOrderCheck).allSatisfy({ $0.playlist == playlist.id }) else { return nil }
        let songs = try await readSongs(in: playlist, maxAge: Self.playlistRefreshInterval)
        guard let index = songs.catalogIDs.firstIndex(of: catalogID) else { return nil }
        return PlaylistPlace(name: playlist.name, count: songs.playlistItems.count, index: index, shuffled: true)
    }

    /// The library album the song plays from: Up Next is the rest of it by
    /// disc and track (in order), or its first songs are all from it
    /// (shuffled). Nil for the library in order or shuffled.
    private func albumPlace(current catalogID: String, upNext specs: [QueueSpec], shuffled: Bool) async throws -> AlbumPlace? {
        guard let album = albumByCatalog[catalogID] else { return nil }
        let songs = try await albumSongs(album)
        guard let index = songs.catalogIDs.firstIndex(of: catalogID) else { return nil }
        let checked = Array(specs.prefix(Self.inOrderCheck))
        if shuffled {
            // Two songs running from one album of a whole library is no accident.
            guard checked.count >= min(2, songs.items.count - 1), checked.count >= 1,
                  checked.allSatisfy({ songs.items.contains($0.item) }) else { return nil }
        } else {
            var matched = 0
            for (offset, spec) in checked.enumerated() {
                let place = index + 1 + offset
                guard place < songs.items.count else { break }   // past the album's end
                guard songs.items[place] == spec.item else { return nil }
                matched += 1
            }
            guard matched >= 1 else { return nil }
        }
        return AlbumPlace(title: songs.title, artist: songs.artist, count: songs.items.count, index: index,
                          shuffled: shuffled ? true : nil)
    }

    /// One album's library songs, by disc, then track, as `cue` counts them.
    ///
    /// Read from the library's own list, not Music's whole database. The
    /// database also holds Apple Music songs that aren't in the library, some
    /// of them on the library's albums (191 of 2,222 albums, found on 15
    /// December 2026), while `cue` counts only the library's songs. Counted
    /// over the database, a song after one of those got the wrong index, and
    /// Continue on Mac started the album on another song: seen twice on a
    /// real Mac on 16 December 2026.
    private func albumSongs(_ album: UInt64) async throws -> AlbumSongs {
        if let cached = songsByAlbum[album], now().timeIntervalSince(cached.readAt) <= Self.playlistRefreshInterval { return cached }
        let database = try await libraryDatabase()
        let meta = "dmap.itemid,dmap.itemname,daap.songalbum,daap.songartist,daap.songalbumartist,daap.songdiscnumber,daap.songtracknumber,com.apple.itunes.itms-songid"
        let scope = try await albumList().map { "/databases/\(database)/containers/\($0)/items" } ?? "/databases/\(database)/items"
        let list = DMAPNode.parse(try await get("\(scope)?type=music&query='daap.songalbumid:\(album)'&meta=\(meta)"))
        struct Row {
            var disc: UInt64, track: UInt64, name: String, item: UInt64, album: String, artist: String?, catalogID: String?
        }
        var rows: [Row] = []
        for item in list.first("mlcl")?.all("mlit") ?? [] {
            let albumArtist = item.all("asaa").first?.string ?? ""
            let catalog = item.all("aeSI").first?.integer ?? 0
            rows.append(Row(disc: item.all("asdn").first?.integer ?? 0, track: item.all("astn").first?.integer ?? 0,
                            name: item.all("minm").first?.string ?? "", item: item.all("miid").first?.integer ?? 0,
                            album: item.all("asal").first?.string ?? "",
                            artist: albumArtist.isEmpty ? item.all("asar").first?.string : albumArtist,
                            catalogID: catalog == 0 ? nil : String(catalog)))
        }
        rows.sort { ($0.disc, $0.track, $0.name) < ($1.disc, $1.track, $1.name) }
        let songs = AlbumSongs(items: rows.map { $0.item }, catalogIDs: rows.map { $0.catalogID }, title: rows.first?.album ?? "",
                               artist: rows.first?.artist, readAt: now())
        songsByAlbum[album] = songs
        return songs
    }

    // MARK: Playlists (17 November 2026)

    /// How long a read of the playlists, or of one playlist's songs, is
    /// trusted. Either read takes a few milliseconds (5 ms for 102
    /// playlists, 1 ms for 123 songs, on 17 November 2026).
    static let playlistRefreshInterval: TimeInterval = 30

    /// The playlist `current` plays from, when Up Next is the rest of it in
    /// order. Music doesn't say which playlist the current song comes from
    /// (`canp` names none), but each Up Next song carries its playlist and
    /// place, so: the first Up Next song's playlist, when the song before it
    /// there is `current` and the next few follow in order. Shuffled, or
    /// with songs added by Play Next, they don't, and it's nil.
    func playlistPlace(current catalogID: String?, upNext specs: [QueueSpec]) async throws -> PlaylistPlace? {
        guard let catalogID, let first = specs.first, first.playlist != 0 else { return nil }
        guard let playlist = try await knownPlaylist(first.playlist), playlist.isOwn else { return nil }
        var songs = try await readSongs(in: playlist, maxAge: Self.playlistRefreshInterval)
        if !songs.playlistItems.contains(first.playlistItem) { songs = try await readSongs(in: playlist, maxAge: 0) }
        guard let next = songs.playlistItems.firstIndex(of: first.playlistItem), next >= 1,
              songs.catalogIDs[next - 1] == catalogID else { return nil }
        for (offset, spec) in specs.prefix(Self.inOrderCheck).enumerated() {
            let place = next + offset
            // Past the playlist's end, Autoplay's songs follow (a six-song playlist, 17 November 2026).
            guard place < songs.playlistItems.count else { break }
            guard spec.playlist == playlist.id, songs.playlistItems[place] == spec.playlistItem else { return nil }
        }
        return PlaylistPlace(name: playlist.name, count: songs.playlistItems.count, index: next - 1)
    }

    /// How many Up Next songs must follow the playlist's order.
    static let inOrderCheck = 3

    /// Plays `place`'s playlist from the song: the playlist here with that
    /// name (the same size first) that has the song, at `place.index` or
    /// else the closest place. Music then plays the playlist on from it.
    /// The quotes in `playspec` must go as they are: Music answers `%27`
    /// with 500 (17 November 2026).
    public func play(_ catalogID: String, in place: PlaylistPlace) async -> PlaylistPlayOutcome {
        guard place.isValid else { return .notHere }
        do {
            let database = try await libraryDatabase()
            var candidates = try await playlists(named: place.name, maxAge: Self.playlistRefreshInterval)
            if candidates.isEmpty { candidates = try await playlists(named: place.name, maxAge: 0) }
            for playlist in candidates.sorted(by: { abs($0.count - place.count) < abs($1.count - place.count) }) {
                var songs = try await readSongs(in: playlist, maxAge: Self.playlistRefreshInterval)
                var index = place.locate(catalogID, in: songs.catalogIDs)
                if index == nil, now().timeIntervalSince(songs.readAt) > 1 {
                    songs = try await readSongs(in: playlist, maxAge: 0)
                    index = place.locate(catalogID, in: songs.catalogIDs)
                }
                guard let index else { continue }
                let answer = try await control("/ctrl-int/1/playspec?database-spec='dmap.itemid:\(database)'"
                    + "&container-spec='dmap.persistentid:0x\(String(playlist.persistentID, radix: 16))'"
                    + "&container-item-spec='dmap.containeritemid:\(songs.playlistItems[index])'")
                status = .connected
                guard answer == 200 || answer == 204 else { return .failed("Music answered playspec with \(answer)") }
                return .played(index: index)
            }
            return .notHere
        } catch Failure.unpaired {
            status = .unpaired
            return .failed("Music has forgotten this remote")
        } catch {
            status = .unreachable
            port = nil
            session = nil
            return .failed("Music's remote protocol didn't answer")
        }
    }

    // MARK: Albums (17 November 2026)

    /// Plays the library album with this song on from it, in album order:
    /// Music's `cue` over the album's songs, which counts them by disc, then
    /// track. Music's own listing of the album comes in another order, so
    /// the place is worked out here. Shuffle must be off, or Music draws from
    /// the whole library: `beforeStart` sees to that. The quotes go as they
    /// are, as for `playspec`. Seen on 17 November 2026: track 10 of a
    /// one-disc album, and disc 2 track 10 of a two-disc one as index 20.
    public func playAlbum(_ catalogID: String, in place: AlbumPlace,
                          beforeStart: @escaping @Sendable () async -> Void) async -> PlaylistPlayOutcome {
        guard place.isValid else { return .notHere }
        do {
            if albumByCatalog[catalogID] == nil {
                libraryReadAt = nil   // a song added since the last read
                try await refreshLibrary()
            }
            guard let album = albumByCatalog[catalogID] else { return .notHere }
            songsByAlbum[album] = nil   // songs may have been added with the album
            let ids = try await albumSongs(album).catalogIDs
            guard let index = ids.indices.filter({ ids[$0] == catalogID }).min(by: { abs($0 - place.index) < abs($1 - place.index) }) else {
                return .notHere
            }
            return try await cue(album: album, at: index, beforeStart: beforeStart)
        } catch Failure.unpaired {
            status = .unpaired
            return .failed("Music has forgotten this remote")
        } catch {
            status = .unreachable
            port = nil
            session = nil
            return .failed("Music's remote protocol didn't answer")
        }
    }

    public func playInLibrary(_ catalogID: String, beforeStart: @escaping @Sendable () async -> Void) async -> PlaylistPlayOutcome {
        guard !catalogID.isEmpty else { return .notHere }
        do {
            if albumByCatalog[catalogID] == nil {
                libraryReadAt = nil
                try await refreshLibrary()
            }
            guard let album = albumByCatalog[catalogID], let index = try await albumSongs(album).catalogIDs.firstIndex(of: catalogID) else {
                return .notHere
            }
            return try await cue(album: album, at: index, beforeStart: beforeStart)
        } catch Failure.unpaired {
            status = .unpaired
            return .failed("Music has forgotten this remote")
        } catch {
            status = .unreachable
            port = nil
            session = nil
            return .failed("Music's remote protocol didn't answer")
        }
    }

    private func cue(album: UInt64, at index: Int, beforeStart: @escaping @Sendable () async -> Void) async throws -> PlaylistPlayOutcome {
        await beforeStart()
        _ = try await control("/ctrl-int/1/cue?command=clear")
        let answer = try await control("/ctrl-int/1/cue?command=play&query='daap.songalbumid:\(album)'&index=\(index)&sort=album")
        status = .connected
        guard answer == 200 || answer == 204 else { return .failed("Music answered cue with \(answer)") }
        return .played(index: index)
    }

    // MARK: The queue's controls (7 December 2026)

    private static let editLog = Logger(subsystem: "com.alistairmerritt.MusicStandBy.Mac", category: "queue")

    public func playUpNext(at index: Int, title: String, catalogID: String?) async -> QueueEditOutcome {
        do {
            // Catalogue IDs tell apart songs of the same name. The companion's
            // queue reads have usually read the library already.
            if catalogByItemID.isEmpty { try await refreshLibrary() }
            // Far enough to see it: a long album's songs go past what the phone shows.
            let span = max(PlaybackMessage.upNextLimit, index + 10)
            let body = try await get("/ctrl-int/1/playqueue-contents?span=\(span)")
            status = .connected
            let songs = upNext(from: body, limit: span)
            guard let place = Self.locate(title: title, catalogID: catalogID, near: index, in: songs) else {
                // Never the title. Once on 7 December 2026 a tap on Autoplay's
                // first song was refused, and the next one wasn't.
                let named = songs.filter { $0.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }.count
                Self.editLog.log("playnow: place \(index, privacy: .public) not found among \(songs.count, privacy: .public); \(named, privacy: .public) of that name, another catalogue ID")
                return .changed
            }
            let answer = try await control("/ctrl-int/1/playqueue-edit?command=playnow&index=\(place + Self.playNowFirst)")
            guard answer == 200 || answer == 204 else { return .failed("Music answered playnow with \(answer)") }
            return .done
        } catch Failure.unpaired {
            status = .unpaired
            return .failed("Music has forgotten this remote")
        } catch {
            status = .unreachable
            port = nil
            session = nil
            return .failed("Music's remote protocol didn't answer")
        }
    }

    public func clearUpNext() async -> QueueEditOutcome {
        do {
            let body = try await get("/ctrl-int/1/playqueue-contents?span=\(PlaybackMessage.upNextLimit)")
            status = .connected
            let sections = queueSections(in: body)
            if Self.isStation(sections, canShuffle: try? await playModes().canShuffle) { return .unavailable }
            for section in sections where Self.clearable(section.key) {
                let answer = try await control("/ctrl-int/1/playqueue-edit?command=clear&mode=0x\(String(format: "%08x", section.key))")
                guard answer == 200 || answer == 204 else { return .failed("Music answered clear with \(answer)") }
            }
            return .done
        } catch Failure.unpaired {
            status = .unpaired
            return .failed("Music has forgotten this remote")
        } catch {
            status = .unreachable
            port = nil
            session = nil
            return .failed("Music's remote protocol didn't answer")
        }
    }

    /// `playnow`'s index for Up Next's first song: Music counts Up Next
    /// from 1, with or without a song loaded (7 December 2026).
    static let playNowFirst = 1

    /// One of Up Next's sections, as `playqueue-contents` heads them (`ceQS`):
    /// its key, where it starts and how many songs it has. Seen on 7
    /// December 2026: `hist` (played), `curr` (the song loaded), `main`
    /// (what plays next) and `auto` (Autoplay's songs).
    struct QueueSection: Equatable, Sendable {
        var key: UInt64
        var start: UInt64
        var count: UInt64
    }

    static let historySection: UInt64 = 0x6869_7374   // hist
    static let currentSection: UInt64 = 0x6375_7272   // curr
    static let autoplaySection: UInt64 = 0x6175_746F  // auto

    func queueSections(in body: Data) -> [QueueSection] {
        (DMAPNode.parse(body).first("mlcl")?.all("ceQS") ?? []).flatMap { $0.all("mlit") }.compactMap { header in
            guard let key = header.all("ceQk").first?.integer else { return nil }
            return QueueSection(key: key, start: header.all("ceQi").first?.integer ?? 0, count: header.all("ceQm").first?.integer ?? 0)
        }
    }

    /// `playqueue-edit?command=clear&mode=<key>` empties that section, and
    /// the song loaded stays, paused or playing (7 December 2026, on `main`).
    /// Not the history, the song loaded or Autoplay: Music's own Clear leaves
    /// Autoplay, and Music tops it up again at once.
    /// A station keeps its next song in Up Next's own section (`main`), and
    /// clearing it ends the station when the song playing does: Next did
    /// nothing, then Music stopped (7 December 2026). Music won't shuffle a
    /// station, as in Autoplay, but a station has no Autoplay section.
    static func isStation(_ sections: [QueueSection], canShuffle: Bool?) -> Bool {
        canShuffle == false && !sections.contains { $0.key == autoplaySection } && sections.contains { clearable($0.key) }
    }

    static func clearable(_ key: UInt64) -> Bool {
        ![historySection, currentSection, autoplaySection].contains(key)
    }

    /// Where Autoplay begins in Up Next: after the songs of the sections
    /// before it. Nil without Autoplay's songs in the part read.
    static func autoplayFrom(in sections: [QueueSection], upNext count: Int) -> Int? {
        guard sections.contains(where: { $0.key == autoplaySection }) else { return nil }
        let before = sections.filter { clearable($0.key) }.reduce(0) { $0 + Int(clamping: $1.count) }
        return before < count ? before : nil
    }

    /// Where the song the phone showed at `index` is in Up Next now: still
    /// there, or the nearest place with the same song (a song that ends in
    /// between moves the rest up by one), or nil when it has gone. The same
    /// title, ignoring case and accents, and the same catalogue ID when both
    /// have one.
    static func locate(title: String, catalogID: String?, near index: Int, in songs: [QueuedTrack]) -> Int? {
        func same(_ song: QueuedTrack) -> Bool {
            guard song.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame else { return false }
            if let catalogID, let other = song.catalogID { return catalogID == other }
            return true
        }
        return songs.indices.filter { same(songs[$0]) }.min { abs($0 - index) < abs($1 - index) }
    }

    private func libraryDatabase() async throws -> UInt64 {
        if let databaseID { return databaseID }
        let databases = DMAPNode.parse(try await get("/databases"))
        guard let id = databases.first("mlcl")?.first("miid")?.integer else { throw Failure.unreachable }
        databaseID = id
        return id
    }

    private func refreshPlaylists(maxAge: TimeInterval) async throws {
        if let readAt = playlistsReadAt, now().timeIntervalSince(readAt) <= maxAge, maxAge > 0 { return }
        let database = try await libraryDatabase()
        let meta = "dmap.itemid,dmap.itemname,dmap.persistentid,dmap.itemcount,daap.baseplaylist,com.apple.itunes.special-playlist"
        let list = DMAPNode.parse(try await get("/databases/\(database)/containers?meta=\(meta)"))
        var found: [UInt64: RemotePlaylist] = [:]
        for item in list.first("mlcl")?.all("mlit") ?? [] {
            guard let id = item.all("miid").first?.integer, let persistentID = item.all("mper").first?.integer else { continue }
            // The library itself (`abpl`) and Music's own lists (`aePS`, such as "Music") aren't playlists here.
            // An album plays from the "Music" list (`aePS` 6), and the whole library from either (17 November 2026).
            let special = item.all("aePS").first?.integer ?? 0
            let isLibrary = (item.all("abpl").first?.integer ?? 0) != 0 || special == Self.musicList
            let isOwn = !isLibrary && special == 0
            found[id] = RemotePlaylist(id: id, persistentID: persistentID, name: item.all("minm").first?.string ?? "",
                                       count: Int(item.all("mimc").first?.integer ?? 0), isOwn: isOwn, isLibrary: isLibrary,
                                       special: special)
        }
        playlists = found
        playlistsReadAt = now()
    }

    /// Music's own "Music" list (`aePS`): all the library's music.
    static let musicList: UInt64 = 6

    /// The list an album's songs are counted in: Music's "Music" list, which
    /// a cue'd album plays from, or else the library itself (`abpl`). Both
    /// held exactly the library's songs on 16 December 2026. Nil when Music
    /// lists neither; the whole database is then the only place to look.
    private func albumList() async throws -> UInt64? {
        try await refreshPlaylists(maxAge: Self.playlistRefreshInterval)
        let lists = playlists.values.filter(\.isLibrary).sorted { $0.id < $1.id }
        return (lists.first { $0.special == Self.musicList } ?? lists.first { $0.special == 0 })?.id
    }

    private func knownPlaylist(_ id: UInt64) async throws -> RemotePlaylist? {
        try await refreshPlaylists(maxAge: Self.playlistRefreshInterval)
        if playlists[id] == nil { try await refreshPlaylists(maxAge: 0) }
        return playlists[id]
    }

    /// The library's playlists with this name: exactly, or else ignoring case and accents.
    private func playlists(named name: String, maxAge: TimeInterval) async throws -> [RemotePlaylist] {
        try await refreshPlaylists(maxAge: maxAge)
        let own = playlists.values.filter(\.isOwn)
        let exact = own.filter { $0.name == name }
        if !exact.isEmpty { return exact }
        return own.filter { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    private func readSongs(in playlist: RemotePlaylist, maxAge: TimeInterval) async throws -> PlaylistSongs {
        if let cached = songsByPlaylist[playlist.id], maxAge > 0, now().timeIntervalSince(cached.readAt) <= maxAge { return cached }
        let database = try await libraryDatabase()
        let meta = "dmap.containeritemid,com.apple.itunes.itms-songid"
        let list = DMAPNode.parse(try await get("/databases/\(database)/containers/\(playlist.id)/items?type=music&meta=\(meta)"))
        var songs = PlaylistSongs(playlistItems: [], catalogIDs: [], readAt: now())
        for item in list.first("mlcl")?.all("mlit") ?? [] {
            guard let playlistItem = item.all("mcti").first?.integer else { continue }
            songs.playlistItems.append(playlistItem)
            songs.catalogIDs.append(item.all("aeSI").first?.integer.flatMap { $0 == 0 ? nil : String($0) })
        }
        songsByPlaylist[playlist.id] = songs
        return songs
    }

    /// A command: Music answers 204 with nothing when it's done.
    private func control(_ path: String) async throws -> Int {
        for attempt in 0..<2 {
            let session = try await login()
            let (status, _) = try await raw("\(path)&session-id=\(session)")
            if status == 401, attempt == 0 { self.session = nil; continue }
            return status
        }
        throw Failure.unreachable
    }

    /// Up Next from `playqueue-contents`: its `mlit`s that name a song (a
    /// `ceQs` of database, container, container item and item, 4 bytes each).
    /// A song the table names differently gets no catalogue ID, and the
    /// phone finds it by title and artist, so it's never another song.
    func upNext(from body: Data, limit: Int = PlaybackMessage.upNextLimit) -> [QueuedTrack] {
        queueItems(in: body).map { found -> QueuedTrack in
            QueuedTrack(catalogID: catalogID(item: found.item, title: found.title),
                        title: found.title,
                        artist: found.entry.all("ceQr").first?.string ?? "",
                        album: found.entry.all("ceQa").first?.string,
                        duration: Double(found.entry.all("astm").first?.integer ?? 0) / 1000)
        }
        .prefix(limit).map { $0 }
    }

    /// A GET with the session, logging in first, and once again if Music
    /// has let the session go.
    private func get(_ path: String) async throws -> Data {
        for attempt in 0..<2 {
            let session = try await login()
            let separator = path.contains("?") ? "&" : "?"
            let (status, body) = try await raw("\(path)\(separator)session-id=\(session)")
            if status == 200 { return body }
            if status == 401 || status == 403, attempt == 0 { self.session = nil; continue }
            throw Failure.unreachable
        }
        throw Failure.unreachable
    }

    private func login() async throws -> UInt64 {
        if let session { return session }
        let (status, body) = try await raw("/login?pairing-guid=0x\(pairing.guid)")
        if status == 503 { throw Failure.unpaired }
        guard status == 200, let id = DMAPNode.parse(body).first("mlid")?.integer else { throw Failure.unreachable }
        session = id
        return id
    }

    private func raw(_ path: String) async throws -> (status: Int, body: Data) {
        if port == nil { port = await locate(pairing.serviceName) }
        guard let port else { throw Failure.unreachable }
        do {
            return try await http.get(port: port, path: path)
        } catch {
            self.port = nil
            throw Failure.unreachable
        }
    }
}

/// Where one Up Next song comes from: its playlist (`miid`; 0 for none),
/// its place there (`mcti`), and the song (`miid`).
struct QueueSpec: Equatable, Sendable {
    var playlist: UInt64
    var playlistItem: UInt64
    var item: UInt64
}

/// A playlist in Music's library, as its remote protocol lists it.
struct RemotePlaylist: Equatable, Sendable {
    var id: UInt64
    var persistentID: UInt64
    var name: String
    var count: Int
    /// A playlist of the person's own, not the library or one of Music's lists.
    var isOwn: Bool
    /// The library itself (`abpl`) or Music's "Music" list: what an album,
    /// or the whole library, plays from.
    var isLibrary: Bool = false
    /// Music's own kind of list (`aePS`), 0 for the library and playlists.
    var special: UInt64 = 0
}

/// One album's library songs by disc, then track: each one's item (`miid`)
/// and catalogue ID, with the album's title and artist.
struct AlbumSongs: Equatable, Sendable {
    var items: [UInt64]
    var catalogIDs: [String?]
    var title: String
    var artist: String?
    var readAt: Date
}

/// One playlist's songs in order: each one's place (`mcti`) and catalogue ID.
struct PlaylistSongs: Equatable, Sendable {
    var playlistItems: [UInt64]
    var catalogIDs: [String?]
    var readAt: Date
}

/// Finds Music's DACP port. Music advertises `_touch-able._tcp` once it has a
/// paired remote; the port changes when Music restarts.
public enum MusicRemoteLocator {
    public static func port(serviceName: String, timeout: Duration = .seconds(3)) async -> Int? {
        let queue = DispatchQueue(label: "MusicRemoteLocator")
        let browser = NWBrowser(for: .bonjour(type: "_touch-able._tcp", domain: "local."), using: .tcp)
        let found = OSAllocatedUnfairLock<CheckedContinuation<Int?, Never>?>(initialState: nil)
        let connection = OSAllocatedUnfairLock<NWConnection?>(initialState: nil)
        let finish: @Sendable (Int?) -> Void = { port in
            let waiting = found.withLock { continuation -> CheckedContinuation<Int?, Never>? in
                defer { continuation = nil }
                return continuation
            }
            browser.cancel()
            connection.withLock { $0?.cancel() }
            waiting?.resume(returning: port)
        }
        return await withCheckedContinuation { continuation in
            found.withLock { $0 = continuation }
            browser.browseResultsChangedHandler = { results, _ in
                guard let result = results.first(where: {
                    if case .service(let name, _, _, _) = $0.endpoint { return name == serviceName }
                    return false
                }) else { return }
                let probe = NWConnection(to: result.endpoint, using: .tcp)
                connection.withLock { $0?.cancel(); $0 = probe }
                probe.stateUpdateHandler = { state in
                    guard case .ready = state else { return }
                    if case .hostPort(_, let port)? = probe.currentPath?.remoteEndpoint { finish(Int(port.rawValue)) }
                }
                probe.start(queue: queue)
            }
            browser.start(queue: queue)
            Task {
                try? await Task.sleep(for: timeout)
                finish(nil)
            }
        }
    }
}
