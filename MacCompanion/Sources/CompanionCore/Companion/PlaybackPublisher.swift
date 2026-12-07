import Foundation
import StandByProtocol

/// Turns Music snapshots into `PlaybackMessage`s: assigns revisions and
/// listening sessions, and decides which snapshots are worth sending.
public struct PlaybackPublisher: Sendable {
    public private(set) var revisions: RevisionCounter
    public private(set) var sessions = ListeningSessionTracker()
    /// The last message handed out for sending.
    public private(set) var lastSent: PlaybackMessage?
    /// A single failed read while playing or paused is held back rather than
    /// sent, so one AppleScript hiccup doesn't cost the phone two pushes.
    public var errorsToHold = 1
    private var heldErrors = 0
    /// Whether `lastSent` went out with a queue read of its own. An Up Next
    /// filled in later (`refreshingUpNext`) doesn't count: the context
    /// check then works exactly as it did before Up Next was re-sent, so a
    /// late read never brings a new revision or a push (review, 5 December
    /// 2026).
    private var lastSentHadQueueRead = false

    /// `resuming` is a listening session from before a restart. The first
    /// state keeps it only if Music is still playing, paused or briefly
    /// unreadable; a stop or quit in between ends it as usual.
    public init(revisions: RevisionCounter, resuming session: UUID? = nil) {
        self.revisions = revisions
        sessions = ListeningSessionTracker(current: session)
    }

    /// The newest revision handed out, or the seed before the first message.
    public var latestRevision: UInt64 { lastSent?.revision ?? revisions.current }

    /// Returns a message when the snapshot differs visibly from the last one
    /// sent, with a fresh revision. Returns nil for progress and repeats.
    /// `queue`, from Music's remote protocol, adds the catalogue ID and Up
    /// Next; Up Next alone never makes a message.
    public mutating func ingest(_ snapshot: MusicSnapshot, artworkID: String?, queue: RemoteQueue? = nil,
                                musicConnection: MusicConnection? = nil, makeSessionID: () -> UUID = UUID.init) -> PlaybackMessage? {
        if snapshot.state == .error, heldErrors < errorsToHold, let last = lastSent, last.state == .playing || last.state == .paused {
            heldErrors += 1
            return nil
        }
        if snapshot.state != .error { heldErrors = 0 }

        let session = sessions.update(for: snapshot.state, makeID: makeSessionID)
        var candidate = Self.message(for: snapshot, artworkID: artworkID, queue: queue, session: session, revision: latestRevision,
                                     musicConnection: musicConnection)
        // Since when the Mac plays from Apple Music outside its library: kept
        // while it goes on doing so (17 November 2026).
        if candidate.fromAppleMusic == true {
            candidate.appleMusicSince = lastSent?.fromAppleMusic == true ? lastSent?.appleMusicSince ?? candidate.capturedAt : candidate.capturedAt
        }
        guard candidate.hasVisibleChange(from: lastSent) || (lastSentHadQueueRead && Self.contextChanged(candidate, from: lastSent)) else {
            return nil
        }
        candidate.revision = revisions.next()
        lastSent = candidate
        lastSentHadQueueRead = candidate.upNext != nil
        return candidate
    }

    /// The last message again with Up Next from a fresher read of the same
    /// song, at the same revision, or nil when Up Next is unchanged or the
    /// message is about another song (5 December 2026). Up Next alone still
    /// isn't a visible change: an equal revision is stored by the relay
    /// without a push, and the phone's app reads it on its next poll, for
    /// its Up Next sheet and for Continue on iPhone. Also for a first read
    /// slower than `Companion.remoteWait`, whose state went out without Up
    /// Next. Only Up Next: shuffle, repeat and the source stay as they were
    /// sent, so Continue on iPhone chooses where to play from as before.
    ///
    /// Since 7 December 2026 the queue's controls go with the songs: where
    /// Autoplay begins, `queueControls`, `canShuffle` and `canRepeat`.
    /// Without them, a station song without a catalogue ID (read in 707 ms)
    /// had a queue without buttons. Shuffle and repeat still stay as sent.
    public mutating func refreshingUpNext(from queue: RemoteQueue, trackID: String) -> PlaybackMessage? {
        guard var message = lastSent, message.track?.id == trackID,
              message.upNext != queue.upNext || message.autoplayFrom != queue.autoplayFrom || message.queueControls != queue.queueControls
                || message.canShuffle != queue.canShuffle || message.canRepeat != queue.canRepeat else {
            return nil
        }
        message.upNext = queue.upNext
        message.autoplayFrom = queue.autoplayFrom
        message.queueControls = queue.queueControls
        message.canShuffle = queue.canShuffle
        message.canRepeat = queue.canRepeat
        lastSent = message
        return message
    }

    /// Shuffle, repeat or the source changed on the same song (17 November
    /// 2026): the phone needs it for Continue on iPhone. Only when both
    /// messages carry a queue read, so a slow read doesn't count.
    static func contextChanged(_ message: PlaybackMessage, from previous: PlaybackMessage?) -> Bool {
        guard let previous, message.track != nil, message.upNext != nil, previous.upNext != nil else { return false }
        return message.playlist?.name != previous.playlist?.name || message.playlist?.isShuffled != previous.playlist?.isShuffled
            || message.album?.title != previous.album?.title || message.album?.isShuffled != previous.album?.isShuffled
            || message.shuffledLibrary != previous.shuffledLibrary || message.fromAppleMusic != previous.fromAppleMusic
            || message.repeatMode != previous.repeatMode || message.shuffled != previous.shuffled
            // Unknown counts as able, as the phone takes it: a failed read isn't news.
            || (message.canShuffle ?? true) != (previous.canShuffle ?? true) || (message.canRepeat ?? true) != (previous.canRepeat ?? true)
    }

    static func message(for snapshot: MusicSnapshot, artworkID: String?, queue: RemoteQueue? = nil, session: UUID?,
                        revision: UInt64, musicConnection: MusicConnection? = nil) -> PlaybackMessage {
        let track = snapshot.track.map {
            TrackMetadata(id: $0.trackID, title: $0.title, artist: $0.artist, album: $0.album, duration: $0.duration, artworkID: artworkID,
                          catalogID: queue?.catalogID)
        }
        let canSkip = track != nil && (snapshot.state == .playing || snapshot.state == .paused)
        return PlaybackMessage(
            revision: revision, state: snapshot.state, elapsedTime: track == nil ? 0 : snapshot.position,
            capturedAt: StandByWire.wirePrecision(snapshot.capturedAt), track: track, canGoNext: canSkip, canGoPrevious: canSkip,
            listeningSessionID: session, detail: snapshot.detail,
            // No AirPlay devices: choosing one from the phone was dropped, and
            // the list only cost the phone pushes (23 November 2026).
            volume: snapshot.volume.map { Double($0) / 100 }, outputs: nil,
            upNext: track == nil ? nil : queue?.upNext, musicConnection: musicConnection,
            playlist: track == nil ? nil : queue?.playlist, album: track == nil ? nil : queue?.album,
            shuffledLibrary: track == nil ? nil : queue?.shuffledLibrary, fromAppleMusic: track == nil ? nil : queue?.fromAppleMusic,
            repeatMode: track == nil ? nil : queue?.repeatMode, shuffled: track == nil ? nil : queue?.shuffled,
            queueControls: track == nil ? nil : queue?.queueControls, autoplayFrom: track == nil ? nil : queue?.autoplayFrom,
            canShuffle: track == nil ? nil : queue?.canShuffle, canRepeat: track == nil ? nil : queue?.canRepeat)
    }
}
