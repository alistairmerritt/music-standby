import Foundation

/// The app's handle on the system Now Playing session. The app target implements
/// it over `NowPlaying`; tests use a double.
@MainActor
public protocol RemoteSessionControlling: AnyObject {
    var isActive: Bool { get }
    var isSystemPrimary: Bool { get }
    var sessionID: String? { get }
    /// The last failure to start or update the session. Nil once one succeeds.
    var lastError: String? { get }
    /// The last refusal of the primary slot. Separate because a session the
    /// system won't promote is still a working session.
    var lastPrimaryError: String? { get }

    /// Starts or updates the session, then asks to be the system's primary
    /// player unless `requestingPrimary` is false.
    func activate(with attributes: MacPlaybackAttributes, requestingPrimary: Bool) async
    func publish(_ attributes: MacPlaybackAttributes) async
    func deactivate() async
    func requestPrimary() async
    func observePushToStartTokens(registrar: any PushTokenRegistrar) async
    /// Takes hold of a session the system kept from an earlier run of the
    /// app, without changing it, so it can be ended. Does nothing while a
    /// session is held.
    func adoptExisting() async
}

extension RemoteSessionControlling {
    public func adoptExisting() async {}

    public func activate(with attributes: MacPlaybackAttributes) async {
        await activate(with: attributes, requestingPrimary: true)
    }
}

/// When a Now Playing session should end.
///
/// Music stopping or quitting on the Mac doesn't end it: the session stays,
/// showing the last track paused, because iOS shows only a session the app
/// asked for while open. It ends when the user stops showing it, unpairs, or
/// the relay has no session. A dropped socket is waited out.
public struct SessionLifecyclePolicy: Equatable, Sendable {
    /// How long a lost link may last before the session is treated as dead.
    /// Matches the relay proposal's 60 s. Chosen by judgement, not measured.
    public var reconnectGrace: TimeInterval

    public init(reconnectGrace: TimeInterval = 60) {
        self.reconnectGrace = reconnectGrace
    }

    public enum Decision: Equatable, Sendable {
        case keep
        case startGrace
        case cancelGrace
        case end(SessionEndReason)
    }

    public func decision(from previous: ConnectionState, to next: ConnectionState) -> Decision {
        switch next {
        case .connected, .macOffline:
            // The relay answered, and it owns the session's lifetime from here.
            return .cancelGrace
        case .connecting:
            return .keep
        case .reconnecting, .failed:
            // Already counting down from the first failure: don't restart the clock.
            switch previous {
            case .reconnecting, .failed: return .keep
            default: return .startGrace
            }
        case .disconnected:
            return previous == .disconnected ? .keep : .end(.macDisconnected)
        }
    }
}

/// Whether Second Chair asks iOS to make the Mac's player the system's own
/// (14 December 2026, from review: the iPhone's volume buttons).
///
/// The system's player owns the iPhone's volume buttons. While it's the
/// Mac's, they set Music's volume on the Mac through the session's volume
/// capability; while it's Apple Music here, they set this iPhone's own. iOS
/// lets an app ask for the slot only while it's in front, and offers no way
/// to give it back, so Second Chair asks only while the Mac's session is the
/// one Home shows first. Opening the other device's card changes nothing.
public enum SystemPlayerClaim {
    /// - Parameters:
    ///   - lead: The session Home shows first; nil when Home hasn't said.
    ///   - phonePlays: Apple Music here is playing, read now.
    ///   - macPlays: The Mac's Music is playing.
    public static func asksForTheMac(lead: ListeningDevice?, phonePlays: Bool, macPlays: Bool) -> Bool {
        // Apple Music here playing over a paused Mac leads whatever Home last
        // said: its reading may be a moment old on coming to the front.
        if phonePlays && !macPlays { return false }
        return lead != .iPhone
    }
}
