import Foundation

/// The queue's controls (7 December 2026), as Apple Music's own queue has
/// them: tap a song to play it, Shuffle, Repeat, and Clear. Only for a Mac
/// that says it takes them (`MacUpNext.takesCommands`).
public enum QueueAction: Equatable, Sendable {
    /// Plays this Up Next song now. Music drops the songs above it.
    case play(MacUpNext.Row)
    case shuffle(Bool)
    case repeatMode(RepeatMode)
    case clear

    func command(issuedAt: Date) -> RemoteCommand {
        switch self {
        case .play(let row): .playQueueItem(at: row.position, title: row.song.title, catalogID: row.song.catalogID, issuedAt: issuedAt)
        case .shuffle(let on): .setShuffle(on, issuedAt: issuedAt)
        case .repeatMode(let mode): .setRepeat(mode, issuedAt: issuedAt)
        case .clear: .clearUpNext(issuedAt: issuedAt)
        }
    }

    /// Repeat's button goes round as Apple Music's does: off, all, one.
    public static func nextRepeat(after mode: RepeatMode) -> RepeatMode {
        switch mode {
        case .off: .all
        case .all: .one
        default: .off
        }
    }
}

/// Why a queue action didn't happen, for an alert.
public struct QueueFailure: Equatable, Sendable, Identifiable {
    public var id: String { title + message }
    public var title: String
    public var message: String

    init(_ action: QueueAction, code: ErrorCode?) {
        title = Self.title(for: action)
        message = switch code {
        case .queueChanged?: "It’s no longer in Up Next on your Mac."
        case .unavailable?: "Music on your Mac can’t change this for what’s playing now."
        case .musicNotRunning?: "Music isn’t open on your Mac."
        case .automationDenied?: "Second Chair on your Mac doesn’t have permission to control Music."
        case .macUnreachable?: "Your Mac didn’t respond. Try again."
        default: "Your Mac couldn’t do that just now. Try again."
        }
    }

    init(_ action: QueueAction, error: any Error) {
        switch error {
        case TransportError.commandRejected(let code): self.init(action, code: code)
        case TransportError.macUnreachable: self.init(action, code: .macUnreachable)
        case TransportError.notConnected: self.init(action, code: nil, message: "Your Mac isn’t connected.")
        case TransportError.timedOut, TransportError.network:
            self.init(action, code: nil, message: "Second Chair couldn’t reach its server. Check this \(ThisDevice.name) is online and try again.")
        default: self.init(action, code: nil)
        }
    }

    private init(_ action: QueueAction, code: ErrorCode?, message: String) {
        self.init(action, code: code)
        self.message = message
    }

    static func title(for action: QueueAction) -> String {
        switch action {
        case .play: "Couldn’t play that song"
        case .shuffle(let on): on ? "Couldn’t turn on shuffle" : "Couldn’t turn off shuffle"
        case .repeatMode: "Couldn’t change repeat"
        case .clear: "Couldn’t clear Up Next"
        }
    }
}

/// Why a tap on Play, Pause, Next or Previous did nothing, for an alert:
/// without one, a tap with no connection looked like a button that's broken.
/// Nil when there's nothing the person could do about it, as when the song
/// had changed by the time the tap arrived.
public struct TransportFailure: Equatable, Sendable {
    public var title: String
    public var message: String

    /// `mac`: which, by name, when there are several.
    init?(_ kind: CommandKind, error: any Error, mac: String?) {
        switch kind {
        case .play: title = "Couldn’t play"
        case .pause: title = "Couldn’t pause"
        case .next, .previous: title = "Couldn’t change the song"
        default: return nil
        }
        switch error {
        case TransportError.timedOut, TransportError.network:
            message = "Second Chair couldn’t reach its server. Check this \(ThisDevice.name) is online and try again."
        case TransportError.notConnected: message = "\(mac ?? "Your Mac") isn’t connected."
        case TransportError.macUnreachable, TransportError.commandRejected(.macUnreachable):
            message = "\(mac ?? "Your Mac") didn’t respond. Try again."
        case TransportError.commandRejected(.musicNotRunning): message = "Music isn’t open on \(mac ?? "your Mac")."
        case TransportError.commandRejected(.automationDenied):
            message = "Second Chair on \(mac ?? "your Mac") doesn’t have permission to control Music."
        default: return nil
        }
    }
}

/// A queue action sent to the Mac whose result its state doesn't show yet.
/// The queue shows it at once, as Apple Music does, until the Mac's state
/// agrees or `until` passes: then the Mac's state stands, whatever it says.
struct PendingQueueAction: Equatable, Sendable {
    var action: QueueAction
    var commandID: UUID
    /// The Mac's song, and its Up Next, when it was asked.
    var trackID: String
    var songsBefore: [QueuedTrack]
    var until: Date

    /// The Mac's queue as it will be once Music has done this.
    func applied(to upNext: MacUpNext) -> MacUpNext {
        var upNext = upNext
        switch action {
        case .shuffle(let on): upNext.isShuffled = on
        case .repeatMode(let mode): upNext.repeatMode = mode
        case .clear:
            // Autoplay's songs stay, as Music leaves them.
            if upNext.trackID == trackID {
                upNext.songs = Array(upNext.songs.dropFirst(upNext.autoplayFrom ?? upNext.songs.count))
                upNext.autoplayFrom = upNext.songs.isEmpty ? nil : 0
            }
        case .play(let row):
            if upNext.trackID == trackID, let place = upNext.rows.firstIndex(where: { $0.id == row.id }) {
                upNext.songs = Array(upNext.songs.dropFirst(place + 1))
                upNext.autoplayFrom = upNext.autoplayFrom.flatMap { $0 > place ? $0 - place - 1 : (upNext.songs.isEmpty ? nil : 0) }
            }
        }
        return upNext
    }

    /// True once the Mac's state shows this done, or can't any more.
    func isSettled(by upNext: MacUpNext?) -> Bool {
        guard let upNext else { return true }
        switch action {
        case .shuffle(let on): return upNext.isShuffled == on
        case .repeatMode(let mode): return upNext.repeatMode == mode
        // Autoplay may fill Up Next again at once, so any change will do.
        case .clear: return upNext.trackID != trackID || upNext.songs != songsBefore
        case .play: return upNext.trackID != trackID
        }
    }

    /// A newer press of the same button stands in for this one.
    func isReplaced(by newer: QueueAction) -> Bool {
        switch (action, newer) {
        case (.shuffle, .shuffle), (.repeatMode, .repeatMode): true
        default: false
        }
    }
}
