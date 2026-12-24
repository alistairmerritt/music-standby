import Foundation
import Testing
@testable import StandByKit

@MainActor
struct OneAtATimeTests {
    @Test func aSecondStartWaitsAndFindsTheFirstOnesPlayer() async {
        let turns = OneAtATime()
        var players = 0
        let starts = (1...3).map { _ in
            Task {
                await turns.run {
                    guard players == 0 else { return }
                    try? await Task.sleep(for: .milliseconds(20))   // iOS being asked
                    players += 1
                }
            }
        }
        for start in starts { await start.value }
        #expect(players == 1)
    }

    @Test func workRunsInTheOrderAsked() async {
        let turns = OneAtATime()
        var order: [Int] = []
        let all = (1...5).map { n in
            Task { await turns.run { try? await Task.sleep(for: .milliseconds(6 - n)); order.append(n) } }
        }
        for t in all { await t.value }
        #expect(order == [1, 2, 3, 4, 5])
    }
}
