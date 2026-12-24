import Foundation
import Testing
@testable import StandByKit

/// The extension's requests share a session within a burst (16 November 2026).
@Suite struct BurstSessionsTests {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_000)
        var now: Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
    }

    @Test func requestsInABurstShareASessionAndALaterOneGetsAFreshOne() {
        let clock = Clock()
        let bursts = BurstSessions(window: 1, now: { clock.now }, make: { URLSession(configuration: .ephemeral) })
        let command = bursts.begin()
        let state = bursts.begin()
        #expect(command === state, "in flight together")
        bursts.end()
        bursts.end()
        clock.advance(0.5)
        let artwork = bursts.begin()
        #expect(artwork === command, "within the window")
        bursts.end()
        clock.advance(1.5)
        let later = bursts.begin()
        #expect(later !== command, "after the window: the old socket may be dead")
        bursts.end()
    }

    /// A connection held between songs took the extension to its memory limit (23 December 2026).
    @Test func theSessionIsLetGoOnceTheBurstIsOver() async {
        let clock = Clock()
        let (releases, release) = AsyncStream.makeStream(of: Void.self)
        let bursts = BurstSessions(window: 1, now: { clock.now }, sleep: { clock.advance($0) }, released: { release.yield() },
                                   make: { URLSession(configuration: .ephemeral) })
        _ = bursts.begin()
        #expect(bursts.holdsSession)
        bursts.end()
        for await _ in releases { break }
        #expect(!bursts.holdsSession)
    }

    @Test func aRequestThatStartsWithinTheWindowKeepsTheSession() async {
        let clock = Clock()
        let (gates, gate) = AsyncStream.makeStream(of: CheckedContinuation<Void, Never>.self)
        let bursts = BurstSessions(window: 1, now: { clock.now }, sleep: { _ in await withCheckedContinuation { gate.yield($0) } },
                                   make: { URLSession(configuration: .ephemeral) })
        let first = bursts.begin()
        bursts.end()
        var waiting = gates.makeAsyncIterator()
        let wake = await waiting.next()
        clock.advance(0.9)
        let second = bursts.begin()
        #expect(first === second)
        clock.advance(0.2)
        wake?.resume()
        for _ in 0..<50 { await Task.yield() }
        #expect(bursts.holdsSession, "a request is under way on it")
    }
}
