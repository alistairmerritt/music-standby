import CoreGraphics
import Foundation
import ImageIO
import StandByProtocol
import UniformTypeIdentifiers
@testable import CompanionCore

/// A tiny Music.app behind the `MusicScriptRunning` seam. It answers the same
/// scripts with the same text format, and its commands behave as the spike
/// verified: skipping while paused stays paused, skips reset position to 0.
final class FakeMusic: MusicScriptRunning, @unchecked Sendable {
    struct Track {
        var title: String
        var artist: String
        var album: String
        var duration: Double
        var pid: String
        var artwork: Data?
    }

    private let lock = NSLock()
    private var _running = true
    private var _state = "paused"
    private var _index = 0
    private var _position = 10.0
    private var _denied = false
    private var _nextFailure: (Int, String)?
    private var _quitDuringNextScript = false
    private var _staleReadsAfterSkip = 0
    private var _staleReadsLeft = 0
    private var _previousIndex: Int?
    private var _scripts: [MusicScript] = []
    private var _openedLocations: [String] = []
    var openedLocations: [String] { lock.withLock { _openedLocations } }
    private var _volume = 100
    private var _volumeUpTakes: TimeInterval = 0
    /// Turning the volume up again takes real Music a few tenths of a second.
    func takeOverVolumeUp(_ seconds: TimeInterval) { lock.withLock { _volumeUpTakes = seconds } }
    /// As Music does while a song is still loading: says yes, does nothing.
    private var _skipsToDrop = 0
    func dropSkips(_ count: Int) { lock.withLock { _skipsToDrop = count } }
    private var _shuffle = false
    var shuffle: Bool { lock.withLock { _shuffle } }
    private var _repeatMode: RepeatMode = .off
    var repeatMode: RepeatMode { lock.withLock { _repeatMode } }
    /// Music's AirPlay devices: name, kind text, selected, available, network address.
    private var _outputs: [(name: String, kind: String, selected: Bool, available: Bool, address: String?)] = [
        ("Test Mac", "computer", true, true, nil),
        ("Study HomePod", "HomePod", false, true, "f2:b6:61:a7:54:f9"),
        ("Bedroom Apple TV", "Apple TV", false, false, "12:89:91:41:fe:be"),
    ]
    /// What's queued: `tracks` is replaced when a page is played.
    private(set) var tracks: [Track]
    /// Apple Music pages by ID. With nothing loaded, `play` plays the page
    /// shown, from its first song, once it's ready (measured 24 December 2026).
    private var _pages: [String: [Track]] = [:]
    private var _shown: [Track]?
    private var _playsIgnored = 0
    private var _streaming = false
    private var _stopsAfterSeek = false
    /// The next seek goes where nothing has loaded: Music stops there.
    func stopAfterSeek() { lock.withLock { _stopsAfterSeek = true } }
    private var _stalePage: [Track]?
    func showFirst(_ page: [Track]) { lock.withLock { _stalePage = page } }
    private var _stationRepeats = false
    /// The next station opens with the song that's playing.
    func stationRepeatsTheSong() { lock.withLock { _stationRepeats = true } }
    private var _live = false
    private var _stuck = false
    /// Live radio, playing. After it, `stop` leaves Music paused with nothing
    /// loaded and no page plays, until something else has (25 December 2026).
    func playLiveRadio() { lock.withLock { _live = true; _state = "playing" } }
    private var _heard: [String] = []
    func addPage(_ id: String, _ songs: [Track], playsIgnored: Int = 1) { lock.withLock { _pages[id] = songs; _playsIgnored = playsIgnored } }
    /// Titles that played with the volume up: what someone would hear.
    var heard: [String] { lock.withLock { _heard } }

    init(tracks: [Track] = FakeMusic.standardTracks, state: String = "paused") {
        self.tracks = tracks
        _state = state
    }

    var playerState: String { lock.withLock { _state } }

    static let standardTracks = [
        Track(title: "Glasshouse Avenue", artist: "The Marram Grass", album: "The Marram Grass", duration: 473.114, pid: "542CEB17C137B39E", artwork: png(side: 800)),
        Track(title: "Notquiteyet", artist: "Ivo Marsh", album: "Notquiteyet", duration: 240.5, pid: "542CEB17C137B3A5", artwork: nil),
        Track(title: "Paper Orchard", artist: "The Weatherboards", album: "Paper Orchard", duration: 214, pid: "542CEB17C137B3AC", artwork: png(side: 300)),
    ]

    var running: Bool {
        get { lock.withLock { _running } }
        set { lock.withLock { _running = newValue } }
    }
    var state: String {
        get { lock.withLock { _state } }
        set { lock.withLock { _state = newValue } }
    }
    var denied: Bool {
        get { lock.withLock { _denied } }
        set { lock.withLock { _denied = newValue } }
    }
    var position: Double {
        get { lock.withLock { _position } }
        set { lock.withLock { _position = newValue } }
    }
    var volume: Int {
        get { lock.withLock { _volume } }
        set { lock.withLock { _volume = newValue } }
    }
    /// Names of the devices Music is playing to.
    var selectedOutputs: [String] { lock.withLock { _outputs.filter(\.selected).map(\.name) } }
    var scripts: [MusicScript] { lock.withLock { _scripts } }
    var commands: [MusicCommand] {
        scripts.compactMap { if case .command(let c) = $0 { c } else { nil } }
    }
    var current: Track { lock.withLock { tracks[_index] } }

    func failNext(code: Int, message: String) { lock.withLock { _nextFailure = (code, message) } }
    /// As Music does when a remote's `playspec` starts a playlist: the next
    /// song, from its start, playing.
    func startNextSong() {
        lock.withLock {
            _previousIndex = _index
            _index = (_index + 1) % tracks.count
            _position = 0
            _state = "playing"
            noteHeard()
        }
    }
    func quitDuringNextScript() { lock.withLock { _quitDuringNextScript = true } }
    /// Music's habit seen on 11 Nov 2026: right after a skip, the artwork read
    /// returns the previous track's image under the new track's persistent ID.
    func returnPreviousArtworkAfterSkip(reads: Int) { lock.withLock { _staleReadsAfterSkip = reads } }

    /// What `MusicController` uses as its process check.
    var processCheck: @Sendable () -> Bool { { [unowned self] in self.running } }

    func run(_ script: MusicScript) -> ScriptOutput {
        if case .setVolume(let level) = script, level > 0 { Thread.sleep(forTimeInterval: lock.withLock { _volumeUpTakes }) }
        return lock.withLock {
            _scripts.append(script)
            if _quitDuringNextScript {
                _quitDuringNextScript = false
                _running = false
                return .failure(code: -600, message: "Application isn’t running.")
            }
            guard _running else { return .notRunning }
            if _denied { return .failure(code: -1743, message: "Not authorized to send Apple events to Music.") }
            if let (code, message) = _nextFailure {
                _nextFailure = nil
                return .failure(code: code, message: message)
            }
            switch script {
            case .snapshot, .glance:
                defer { if _streaming, _state == "playing" { _position += 0.06 } }
                return .value(.text(snapshotText()))
            case .artwork:
                guard !_stuck, _state != "stopped" else { return .value(.text("NO_TRACK")) }
                let track = tracks[_index]
                if _staleReadsLeft > 0, let previous = _previousIndex, let stale = tracks[previous].artwork {
                    _staleReadsLeft -= 1
                    return .value(.list([.text(track.pid), .data(stale, type: "PNGf")]))
                }
                guard let art = track.artwork else { return .value(.list([.text(track.pid)])) }
                return .value(.list([.text(track.pid), .data(art, type: "PNGf")]))
            case .command(let command):
                apply(command)
                return .value(.text("ok"))
            case .seek(let seconds):
                guard _state != "stopped" else { return .failure(code: -1728, message: "Can’t set player position.") }
                // Music loses a seek in a streamed song that hasn't started moving.
                if _streaming, _position == 0 { return .value(.text("ok")) }
                _position = min(max(0, seconds), tracks[_index].duration)
                if _stopsAfterSeek { _stopsAfterSeek = false; _state = "paused" }
                return .value(.text("ok"))
            case .setVolume(let level):
                _volume = min(100, max(0, level))
                noteHeard()
                return .value(.text("ok"))
            case .setShuffle(let on):
                _shuffle = on
                return .value(.text("ok"))
            case .setRepeat(let mode):
                _repeatMode = mode
                return .value(.text("ok"))
            case .selectOutput(let id):
                guard let index = _outputs.firstIndex(where: { AudioOutput.makeID(networkAddress: $0.address, name: $0.name) == id }) else {
                    return .value(.text("NOT_FOUND"))
                }
                for i in _outputs.indices { _outputs[i].selected = i == index }
                return .value(.text("ok"))
            case .openLocation(let url):
                // A station's link plays, as Music does, from the start of
                // its first song: here the next track. Anything else only shows.
                _openedLocations.append(url)
                if url.contains("/station/") {
                    (_live, _stuck) = (false, false)
                    if _stationRepeats { _stationRepeats = false } else { _index = (_index + 1) % tracks.count }
                    _position = 0
                    _state = "playing"
                } else {
                    _shown = _pages.first { url.hasSuffix("/\($0.key)") }?.value
                }
                return .value(.text("ok"))
            }
        }
    }

    private var outputsText: String {
        _outputs.map { o in
            [o.name, o.kind, o.selected ? "true" : "false", o.available ? "true" : "false", o.address ?? "missing value"]
                .joined(separator: MusicScript.outputFieldSeparator) + MusicScript.outputSeparator
        }.joined()
    }

    private func snapshotText() -> String {
        guard _state != "stopped", !_stuck else {
            return [_stuck ? "paused" : "stopped", "0", "", "", "", "", "0", "", "0", "", "0", String(_volume), outputsText].joined(separator: SnapshotParser.separator)
        }
        let t = tracks[_index]
        return [_state, String(_position), t.title, t.artist, t.album, "", String(t.duration), t.pid, "86657", "URL track",
                t.artwork == nil ? "0" : "1", String(_volume), outputsText].joined(separator: SnapshotParser.separator)
    }

    /// Playing, and loud enough to hear.
    private func noteHeard() {
        if _state == "playing", _volume > 0, _heard.last != tracks[_index].title { _heard.append(tracks[_index].title) }
    }

    private func apply(_ command: MusicCommand) {
        defer { noteHeard() }
        if _stuck { return }
        if command == .stop, _live { (_live, _stuck, _state) = (false, true, "paused"); return }
        switch command {
        case .play:
            if _state != "stopped" {
                _state = "playing"
            } else if let page = _shown {
                if _playsIgnored > 0 { _playsIgnored -= 1; return }
                // The page before, still showing.
                if let stale = _stalePage { _stalePage = nil; (tracks, _index, _position, _state) = (stale, 0, 0, "playing"); return }
                (tracks, _index, _position, _state, _streaming) = (page, 0, 0, "playing", true)
            }
        case .stop: _state = "stopped"
        case .pause: if _state == "playing" { _state = "paused" }
        case .playPause: _state = _state == "playing" ? "paused" : "playing"
        case .next:
            if _skipsToDrop > 0 { _skipsToDrop -= 1; break }
            _previousIndex = _index
            _staleReadsLeft = _staleReadsAfterSkip
            _index = (_index + 1) % tracks.count
            _position = 0
        case .previous:
            _previousIndex = _index
            _staleReadsLeft = _staleReadsAfterSkip
            _index = (_index + tracks.count - 1) % tracks.count
            _position = 0
        }
    }

    /// A solid-colour PNG, encoded by ImageIO like Music's own artwork.
    static func png(side: Int) -> Data {
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }
}
