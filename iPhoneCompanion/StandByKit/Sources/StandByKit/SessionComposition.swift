import Foundation

/// Where a hand-over started on Home just took the music (15 December 2026,
/// adaptive listening review §7). From the moment the music is seen to
/// start at the destination, Home shows it there, as Apple Music here and
/// the Mac's pause take a moment to report (Home went through three sets of
/// buttons in 1¼ s without it, 23 November 2026).
///
/// It's evidence-led: it begins only when the destination is seen playing,
/// a failure or a second hand-over ends it, and from then on it gives way
/// to anything reliable that says otherwise: a newer state from the Mac,
/// or a reading of Apple Music here that has held steady since. The window
/// is the most it lasts, not a promise that it worked.
public struct HandoverAssumption: Equatable, Sendable {
    /// Where the music went.
    public var destination: ListeningDevice
    /// The song that moved, as shown.
    public var track: ListeningTrack?
    /// When it was seen playing at the destination.
    public var landedAt: Date
    /// The Mac's revision then: a newer one is the Mac's own word since.
    public var macRevision: UInt64?

    /// Long enough for the Mac's state to come through the relay.
    public static let window: TimeInterval = 5

    public init(destination: ListeningDevice, track: ListeningTrack?, landedAt: Date, macRevision: UInt64?) {
        self.destination = destination
        self.track = track
        self.landedAt = landedAt
        self.macRevision = macRevision
    }

    /// Whether it still stands at `now`, given the Mac's latest state and
    /// Apple Music here (`phoneSteadyAt`: when a reading of it last held).
    public func holds(at now: Date, mac: SessionComposition.Mac?, phone: DeviceSession?, phoneSteadyAt: Date?) -> Bool {
        let age = now.timeIntervalSince(landedAt)
        guard age >= 0, age < Self.window else { return false }
        // The Mac's own word since it landed.
        if let mac, let revision = mac.revision, let landed = macRevision, revision > landed {
            switch destination {
            case .iPhone where mac.isPlaying: return false   // never paused, or played again
            case .mac where !mac.isPlaying: return false      // paused since
            default: break
            }
        }
        // Apple Music here, once a reading has held since it landed.
        if let steady = phoneSteadyAt, steady > landedAt {
            switch destination {
            case .iPhone:
                guard let phone, phone.isPlaying else { return false }   // paused, or nothing
                if let track, !phone.track.isSameSong(as: track) { return false }   // another song
            case .mac:
                if phone?.isPlaying == true { return false }   // playing here again
            }
        }
        return true
    }
}

/// Home's two sessions, put together from what it knows (15 December 2026,
/// review §8): the Mac's state, Apple Music here, a hand-over that has just
/// landed, and the moment after launch before the Mac's state is in.
public struct SessionComposition: Sendable {
    /// The Mac, as the relay last said.
    public struct Mac: Equatable, Sendable {
        public var track: ListeningTrack
        public var isPlaying: Bool
        public var revision: UInt64?
        public var freshness: DeviceFreshness
        public var activity: DeviceActivity?

        public init(track: ListeningTrack, isPlaying: Bool, revision: UInt64?, freshness: DeviceFreshness, activity: DeviceActivity?) {
            self.track = track
            self.isPlaying = isPlaying
            self.revision = revision
            self.freshness = freshness
            self.activity = activity
        }
    }

    public var mac: Mac?
    /// Apple Music here as Home last accepted it; nil with nothing loaded,
    /// or where the iPhone's session isn't shown (the demo).
    public var phone: DeviceSession?
    /// When a reading of Apple Music here last held steady.
    public var phoneSteadyAt: Date?
    /// The iPhone's activity, kept even while nothing is loaded here.
    public var phoneActivity: DeviceActivity?
    public var assumption: HandoverAssumption?
    /// Just opened, paired, and the Mac's state isn't in yet.
    public var waitingForMac: Bool
    public var now: Date

    public init(mac: Mac?, phone: DeviceSession?, phoneSteadyAt: Date? = nil, phoneActivity: DeviceActivity? = nil,
                assumption: HandoverAssumption? = nil, waitingForMac: Bool = false, now: Date) {
        self.mac = mac
        self.phone = phone
        self.phoneSteadyAt = phoneSteadyAt
        self.phoneActivity = phoneActivity ?? phone?.activity
        self.assumption = assumption
        self.waitingForMac = waitingForMac
        self.now = now
    }

    /// Where a hand-over just took the music, while that still stands.
    public var assumed: ListeningDevice? {
        guard let assumption, assumption.holds(at: now, mac: mac, phone: phone, phoneSteadyAt: phoneSteadyAt) else { return nil }
        return assumption.destination
    }

    public var macSession: DeviceSession? {
        guard let mac else { return nil }
        let playing = assumed.map { $0 == .mac } ?? mac.isPlaying
        return DeviceSession(device: .mac, track: mac.track, playback: playing ? .playing : .paused,
                             freshness: mac.freshness, activity: mac.activity)
    }

    public var phoneSession: DeviceSession? {
        switch assumed {
        case .iPhone?:
            // The song that moved plays here now, whatever Apple Music has said so far.
            guard let track = assumption?.track ?? mac?.track else { return phone }
            return DeviceSession(device: .iPhone, track: track, playback: .playing, freshness: .live, activity: phoneActivity)
        case .mac?:
            guard var session = phone else { return nil }
            if session.playback == .playing { session.playback = .paused }
            return session
        case nil:
            guard let phone else { return nil }
            // Just launched, before the Mac's state is in: a paused song
            // here waits for it, so Home doesn't show it and then the Mac's.
            if waitingForMac, !phone.isPlaying { return nil }
            return phone
        }
    }

    /// Both sessions, and which leads.
    public func state(previous: ListeningDevice?) -> ListeningState {
        ListeningState.resolve(mac: macSession, iPhone: phoneSession, previous: previous)
    }

    /// Which leads, once both sessions are known: the one to keep for a tie.
    /// Not from a moment with one side missing, such as the launch before
    /// the Mac's state comes in, when the other leads by default.
    public static func decided(_ state: ListeningState) -> ListeningDevice? {
        state.mac != nil && state.iPhone != nil ? state.primary : nil
    }
}
