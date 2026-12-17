import Foundation

/// Home's once-a-second reads of Apple Music here, settled (23 November
/// 2026; moved here to be tested, 14 December 2026). A change counts once
/// three reads in a row agree, two seconds, so Apple Music settling during
/// a hand-over doesn't flicker Home. The first read counts at once, and so
/// does a read that only moves the position of what's already shown.
public struct SteadyReadings: Sendable {
    /// What Home shows.
    public private(set) var accepted: PhoneNowPlaying?
    /// When a reading last held steady: what may overrule a hand-over's
    /// assumption (`HandoverAssumption`). Not a read just set by a hand-over.
    public private(set) var steadyAt: Date?

    private var last: PhoneNowPlaying?
    private var alike = 0
    private var hasRead = false

    /// Reads after the first that must agree.
    public static let alikeNeeded = 2

    public init() {}

    /// One of Home's reads. True when it was accepted.
    @discardableResult
    public mutating func observe(_ fresh: PhoneNowPlaying?, at now: Date) -> Bool {
        alike = Self.sameMusic(fresh, last) ? alike + 1 : 0
        last = fresh
        if alike >= Self.alikeNeeded { steadyAt = now }
        let accepts = !hasRead || alike >= Self.alikeNeeded || Self.sameMusic(fresh, accepted)
        hasRead = true
        if accepts { accepted = fresh }
        return accepts
    }

    /// What a hand-over or a button left, at once.
    public mutating func set(_ fresh: PhoneNowPlaying?) {
        last = fresh
        alike = 0
        hasRead = true
        accepted = fresh
    }

    /// Same song, same playing or paused: only the position differs.
    public static func sameMusic(_ a: PhoneNowPlaying?, _ b: PhoneNowPlaying?) -> Bool {
        a?.isPlaying == b?.isPlaying && a?.isStopped == b?.isStopped && a?.catalogID == b?.catalogID && a?.title == b?.title
    }
}
