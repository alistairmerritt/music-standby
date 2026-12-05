import Foundation
import StandByProtocol

/// Counts listens from what the Mac reads of Music, one read at a time
/// (5 December 2026). Pure: no clock, no I/O, so every case is a unit test.
///
/// Time heard is counted between two reads as the lesser of the time that
/// passed and how far the song moved, and only while it was playing. So a
/// pause counts nothing, a seek forward counts only the seconds it took,
/// and a Mac that slept with Music paused counts nothing for the night.
///
/// A play is counted once, the moment it's heard enough (`ListenRule`), and
/// stays counted if the song is then skipped. Going back to the start of a
/// counted song (Repeat One, or playing it again) begins a new play; going
/// back before it counted carries on the same one.
///
/// Only what this Mac saw counts (review, 6 December 2026): not the part
/// of a song the iPhone played between Continue on iPhone and Continue on
/// Mac, and not time while Second Chair wasn't running. Either would be a
/// guess from how far the song moved, which a seek or a pause unseen
/// would make wrong.
public struct ListenTracker: Sendable {
    public struct Observation: Equatable, Sendable {
        public var at: Date
        public var state: PlaybackState
        /// Seconds into the song at `at`.
        public var position: TimeInterval
        public var track: ListenTrack?

        public init(at: Date, state: PlaybackState, position: TimeInterval, track: ListenTrack?) {
            self.at = at
            self.state = state
            self.position = position
            self.track = track
        }

        public init(_ snapshot: MusicSnapshot, catalogID: String? = nil) {
            self.init(at: snapshot.capturedAt, state: snapshot.state, position: snapshot.position,
                      track: snapshot.track.map { ListenTrack($0, catalogID: catalogID) })
        }
    }

    public enum Event: Equatable, Sendable {
        /// A song began or resumed playing. Services show it as playing now;
        /// it's never queued or retried.
        case nowPlaying(ListenTrack)
        /// A play was heard enough to count.
        case listened(Listen)
    }

    /// The play in progress. Saved with the queue so a relaunch carries on
    /// rather than counting a song twice or losing what was heard.
    public struct Play: Codable, Equatable, Sendable {
        public var track: ListenTrack
        public var startedAt: Date
        public var heard: TimeInterval
        public var counted: Bool
        public var lastAt: Date
        public var lastPosition: TimeInterval
        public var wasPlaying: Bool
    }

    /// Going back to within this many seconds of the start is starting again.
    static let startWindow: TimeInterval = 10
    /// Continue on Mac starts the song, then seeks to where the iPhone was:
    /// reads near the start are skipped for this long, until the seek lands.
    static let handoverWait: TimeInterval = 10
    /// A handover that never turned into a read by then didn't happen.
    static let handoverExpiry: TimeInterval = 60

    public let rule: ListenRule
    /// After this long without a read, a play isn't carried on (a Mac that
    /// was off overnight): what comes next is a new play.
    public let staleAfter: TimeInterval
    public private(set) var play: Play?
    /// When Continue on Mac began, until a read shows it landed.
    private var handoverSince: Date?

    /// A saved play carries on after a relaunch (so it isn't counted twice),
    /// but as paused: the time Second Chair wasn't running isn't heard.
    public init(rule: ListenRule = .standard, staleAfter: TimeInterval = 6 * 3600, restoring play: Play? = nil) {
        self.rule = rule
        self.staleAfter = staleAfter
        self.play = play.map {
            var restored = $0
            restored.wasPlaying = false
            return restored
        }
    }

    /// Continue on Mac: the iPhone is handing music back. Music starts the
    /// song from the beginning, then seeks to where the iPhone was, so reads
    /// near the start are skipped until the seek lands: they're neither a
    /// replay nor where the music is. What the iPhone played isn't counted.
    /// Call it before Music is told to play.
    public mutating func handoverBegins(at date: Date) {
        handoverSince = date
    }

    public mutating func observe(_ o: Observation) -> [Event] {
        switch o.state {
        case .error:
            // A read that failed says nothing: the play carries on as it was.
            return []
        case .stopped, .notRunning, .automationDenied:
            if var current = play {
                current.wasPlaying = false
                current.lastAt = max(current.lastAt, o.at)
                play = current
            }
            return []
        case .playing, .paused:
            break
        }
        guard let track = o.track else { return [] }
        if let since = handoverSince {
            let waited = o.at.timeIntervalSince(since)
            // A read taken before the handover began, arriving late, says
            // nothing about it: it mustn't end the wait (review, 6 December).
            if waited < 0 { return [] }
            if waited > Self.handoverExpiry {
                handoverSince = nil
            } else if o.position <= Self.startWindow, waited < Self.handoverWait {
                // Music is playing from the start before seeking to the
                // iPhone's point: neither a replay nor where the music is.
                return []
            } else {
                handoverSince = nil
                // The music moved on the iPhone, unseen here: carry on the
                // play, if it's the same song, from where it is now.
                if var current = play, current.track.trackID == track.trackID {
                    current.wasPlaying = false
                    current.lastPosition = o.position
                    play = current
                }
            }
        }
        let isPlaying = o.state == .playing
        var events: [Event] = []

        let previous = play.flatMap { o.at.timeIntervalSince($0.lastAt) > staleAfter ? nil : $0 }
        let gap = previous.map { max(0, o.at.timeIntervalSince($0.lastAt)) }
        let credited = previous?.wasPlaying ?? false

        if var current = previous, current.track.trackID == track.trackID {
            let moved = o.position - current.lastPosition
            let backToStart = moved < 0 && o.position <= Self.startWindow
            if backToStart && current.counted {
                current = newPlay(track, at: o, heard: credited ? min(gap ?? 0, o.position) : 0)
                if isPlaying, track.isSubmittable { events.append(.nowPlaying(track)) }
            } else {
                if credited {
                    // Back, but not to the start: what's heard since the seek.
                    current.heard += max(0, min(gap ?? 0, moved >= 0 ? moved : o.position))
                }
                if isPlaying, !current.wasPlaying, track.isSubmittable { events.append(.nowPlaying(track)) }
                current.track = track
            }
            current.lastAt = max(current.lastAt, o.at)
            current.lastPosition = o.position
            current.wasPlaying = isPlaying
            play = current
        } else {
            // Another song, or the first read: what's heard of it is its
            // position, but only as much time as has passed while playing.
            let heard = credited ? min(o.position, gap ?? o.position) : 0
            play = newPlay(track, at: o, heard: max(0, heard))
            if isPlaying, track.isSubmittable { events.append(.nowPlaying(track)) }
        }

        if let listen = countIfHeard() { events.append(.listened(listen)) }
        return events
    }

    private func newPlay(_ track: ListenTrack, at o: Observation, heard: TimeInterval) -> Play {
        Play(track: track, startedAt: o.at.addingTimeInterval(-max(0, o.position)), heard: heard, counted: false,
             lastAt: o.at, lastPosition: o.position, wasPlaying: o.state == .playing)
    }

    private mutating func countIfHeard() -> Listen? {
        guard var current = play, !current.counted, current.track.isSubmittable,
              let threshold = rule.threshold(forDuration: current.track.duration), current.heard >= threshold else { return nil }
        current.counted = true
        play = current
        return Listen(track: current.track, startedAt: current.startedAt, heard: current.heard)
    }
}
