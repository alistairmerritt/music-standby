import Foundation
import StandByProtocol

/// What the Continue from iPhone Shortcuts action says, and when (14
/// December 2026). It used to wait for the hand-over's final word, up to the
/// companion's 45 s, which mostly meant waiting for a person to answer a
/// notification on the phone: too long for Siri, Spotlight or a shortcut.
///
/// Now it answers as soon as there's something true to say:
/// - **Done:** the Mac plays the phone's song.
/// - **Notified:** the relay has shown the notification on the phone, and the
///   person has to answer it ("Check your iPhone").
/// - **A final failure:** with its reason.
/// - **After `patience`:** either the phone is handing over and hasn't finished,
///   or the phone hasn't answered at all.
///
/// The request itself carries on after the action has answered: the
/// companion still takes the phone's statuses and gives up only at its own
/// timeout, so a late "done" still moves the music. The action never says
/// the music moved unless the phone said so.
public enum HandBackShortcutAnswer: Equatable, Sendable {
    /// Nothing to say yet: keep waiting.
    case wait
    case continued
    case checkIPhone
    case handingOver
    case noAnswerYet
    case failed(String)

    /// How long the action waits for a live hand-over. The relay shows the
    /// notification after 5 s without an answer (`HAND_BACK_NOTIFY_MS`), and
    /// a woken phone usually finishes within a few seconds more.
    public static let patience: Duration = .seconds(12)

    /// From the request's progress (`Companion.handBack`) after `waited`.
    public static func answer(for progress: HandBackProgress?, requestID: UUID, waited: Duration) -> HandBackShortcutAnswer {
        // Gone, or replaced by a newer request: as before, Music plays here now.
        guard let progress, progress.id == requestID else { return .continued }
        if progress.status == .done { return .continued }
        if progress.isFinished { return .failed(progress.message ?? "Couldn’t continue here. Try again.") }
        if progress.status == .notified { return .checkIPhone }
        guard waited >= patience else { return .wait }
        return progress.status == .working ? .handingOver : .noAnswerYet
    }
}
