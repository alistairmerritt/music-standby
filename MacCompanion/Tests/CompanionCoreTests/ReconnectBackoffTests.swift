import Foundation
import Testing
@testable import CompanionCore

/// `ReconnectBackoff`: the wait before each of the Mac's relay reconnects.
@Suite struct ReconnectBackoffTests {
    /// A relay that welcomes and then drops straight away (after a bad deploy,
    /// say). The welcome used to reset the count, so every reconnect waited
    /// 1 s, indefinitely. Now the waits climb to the 30 s cap and stay there.
    @Test func aRelayThatWelcomesAndDropsBacksOffToTheCap() {
        var backoff = ReconnectBackoff()
        let waits = (0..<9).map { _ in backoff.next(afterConnectionLasting: 0.2) }
        #expect(waits == [1, 2, 4, 8, 16, 30, 30, 30, 30])
    }

    /// Drops up to a minute in still count, however long each lasted.
    @Test func connectionsUpToAMinuteKeepCounting() {
        var backoff = ReconnectBackoff()
        let waits = [0, 5, 30, 59, 60].map { backoff.next(afterConnectionLasting: $0) }
        #expect(waits == [1, 2, 4, 8, 16])
    }

    /// A connection that lasted more than a minute starts the waits again from 1 s.
    @Test func aConnectionThatLastedAMinuteResetsTheWaits() {
        var backoff = ReconnectBackoff()
        for _ in 0..<8 { _ = backoff.next(afterConnectionLasting: 0.2) }
        #expect(backoff.next(afterConnectionLasting: 0.2) == 30)

        #expect(backoff.next(afterConnectionLasting: 61) == 1)
        // Quick drops after it climb again from there.
        #expect(backoff.next(afterConnectionLasting: 0.2) == 2)
        #expect(backoff.next(afterConnectionLasting: 0.2) == 4)

        // A long-lived connection (hours, then a network blip) resets too.
        #expect(backoff.next(afterConnectionLasting: 3 * 60 * 60) == 1)
    }
}
