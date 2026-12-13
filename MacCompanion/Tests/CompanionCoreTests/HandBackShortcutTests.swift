import Foundation
import Testing
@testable import CompanionCore
import StandByProtocol

/// The Continue from iPhone action's answers (14 December 2026).
@Suite struct HandBackShortcutTests {
    private let id = UUID()
    private func answer(_ status: HandBackStatus?, waited seconds: Int = 1, timedOut: Bool = false, macOffline: Bool = false) -> HandBackShortcutAnswer {
        HandBackShortcutAnswer.answer(for: HandBackProgress(id: id, status: status, timedOut: timedOut, macOffline: macOffline),
                                      requestID: id, waited: .seconds(seconds))
    }

    @Test func doneIsContinued() {
        #expect(answer(.done) == .continued)
    }

    // The common case: the phone isn't woken, the relay shows a notification.
    @Test func aNotificationOnThePhoneIsAnsweredAtOnce() {
        #expect(answer(.notified, waited: 5) == .checkIPhone)
    }

    @Test func whileAskedOrWorkingItWaitsThenSaysWhereItIs() {
        #expect(answer(nil) == .wait)
        #expect(answer(.asked, waited: 4) == .wait)
        #expect(answer(.working, waited: 6) == .wait)
        #expect(answer(.working, waited: 12) == .handingOver)
        #expect(answer(.asked, waited: 12) == .noAnswerYet)
        #expect(answer(nil, waited: 30) == .noAnswerYet)
    }

    @Test func aFinalFailureGivesItsReason() {
        #expect(answer(.nothingPlaying) == .failed("Nothing is playing on your iPhone."))
        #expect(answer(.notInQueue) == .failed("The song on your iPhone isn’t in this Mac’s queue."))
        #expect(answer(.unreachable) == .failed("Couldn’t reach your iPhone."))
        #expect(answer(nil, timedOut: true) == .failed("Your iPhone didn’t answer. Try again."))
    }

    // Before 14 December 2026 this said "Couldn't reach your iPhone."
    @Test func aMacThatIsOfflineSaysSoNotThatThePhoneIs() {
        #expect(answer(.unreachable, macOffline: true)
                == .failed("This Mac isn’t connected, so your iPhone couldn’t be asked. Check that this Mac is online."))
    }

    @Test func aRequestThatIsGoneOrReplacedCountsAsContinued() {
        #expect(HandBackShortcutAnswer.answer(for: nil, requestID: id, waited: .seconds(1)) == .continued)
        #expect(HandBackShortcutAnswer.answer(for: HandBackProgress(id: UUID(), status: .asked), requestID: id, waited: .seconds(1)) == .continued)
    }
}
