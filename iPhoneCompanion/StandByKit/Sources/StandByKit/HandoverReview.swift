import Foundation
import Observation

/// A widget's Continue that would replace a different song, waiting for
/// Home to ask about it (14 December 2026). Home asks once it shows that
/// hand-over with that song; a request it can't match soon lapses, and
/// Home is left as it is, with nothing moved.
@MainActor @Observable
public final class HandoverReview {
    public static let shared = HandoverReview()

    public struct Request: Equatable, Sendable {
        public var action: ContinueAction
        public var song: ListeningTrack?
        public var at: Date
    }

    public private(set) var pending: Request?
    /// Long enough for Home to read both devices after the app opens.
    public static let lapse: TimeInterval = 15

    public init() {}

    public func ask(_ destination: ListeningDevice, song: ListeningTrack?, at now: Date = Date()) {
        pending = Request(action: destination == .iPhone ? .macToPhone : .phoneToMac, song: song, at: now)
    }

    /// The action to ask about now, if Home shows it with the widget's song
    /// and it still replaces a song; taken once. Nil while Home catches up.
    public func take(shown: ListeningTrack?, options: ContinueOptions, now: Date = Date()) -> ContinueAction? {
        guard let request = pending else { return nil }
        guard now.timeIntervalSince(request.at) < Self.lapse else {
            pending = nil
            return nil
        }
        guard options.actions.contains(request.action), options.isEnabled(request.action),
              options.confirmations[request.action] != nil,
              request.song.map({ song in shown.map { $0.isSameSong(as: song) } == true }) ?? true else { return nil }
        pending = nil
        return request.action
    }
}
