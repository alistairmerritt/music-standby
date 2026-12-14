import Foundation

/// One hand-over at a time, in the whole app (14 December 2026, adaptive
/// listening review). Home, the widgets, Control Centre, Shortcuts and the
/// Mac's Continue from iPhone each make their own `Handover`, and each one
/// waits on Apple Music and the Mac for seconds at a time: without this,
/// two could run at once and both write the hand-over memory, pause each
/// other's destination, or leave the music somewhere neither asked for.
///
/// A second hand-over that arrives while one runs is turned away (`busy`),
/// not queued: one that waited would run later on a picture that's no
/// longer true, and could undo the newer choice the person just made.
@MainActor
public final class HandoverGate {
    public static let shared = HandoverGate()

    /// What Home, a widget or an action says when turned away.
    public static let busyMessage = "Your music is already moving. Try again in a moment."

    /// What's running, as the records say it; nil when nothing is.
    public private(set) var running: String?

    public init() {}

    /// Takes the gate for `what`; false while another hand-over has it.
    func enter(_ what: String) -> Bool {
        guard running == nil else { return false }
        running = what
        return true
    }

    func leave() { running = nil }
}
