import Foundation
import Testing
@testable import StandByKit

/// Home's reads of Apple Music here (14 December 2026, review §7: test the
/// filter, don't lengthen it).
@Suite struct SteadyReadingsTests {
    private let t0 = Date(timeIntervalSince1970: 5_000_000)
    private func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    private func song(_ id: String, playing: Bool = true, at position: TimeInterval = 0) -> PhoneNowPlaying {
        PhoneNowPlaying(catalogID: id, position: position, isPlaying: playing, title: "Song \(id)")
    }

    @Test func theFirstReadCountsAtOnce() {
        var r = SteadyReadings()
        let taken = r.observe(song("a"), at: t0)
        #expect(taken)
        #expect(r.accepted?.catalogID == "a")
        #expect(r.steadyAt == nil, "one read isn't steady")
    }

    @Test func aChangeCountsAfterTwoSecondsAlike() {
        var r = SteadyReadings()
        r.observe(song("a"), at: t0)
        let held = r.observe(song("b"), at: at(1))
        #expect(!held)
        let heldAgain = r.observe(song("b", at: 1), at: at(2))
        #expect(!heldAgain)
        #expect(r.accepted?.catalogID == "a")
        let taken = r.observe(song("b", at: 2), at: at(3))
        #expect(taken)
        #expect(r.accepted?.catalogID == "b" && r.steadyAt == at(3))
    }

    @Test func aFlickerDuringAHandOverNeverShows() {
        var r = SteadyReadings()
        r.observe(song("a"), at: t0)
        // Apple Music settling: another song for a moment, paused for a moment.
        for (i, reading) in [song("b"), song("a", playing: false), song("b"), song("a")].enumerated() {
            r.observe(reading, at: at(Double(i + 1)))
            #expect(r.accepted?.catalogID == "a" && r.accepted?.isPlaying == true)
        }
    }

    @Test func positionAloneIsntAChange() {
        var r = SteadyReadings()
        r.observe(song("a", at: 0), at: t0)
        let taken = r.observe(song("a", at: 1), at: at(1))
        #expect(taken)
        #expect(r.accepted?.position == 1)
    }

    @Test func whatAHandOverSetsShowsAtOnceAndIsntSteady() {
        var r = SteadyReadings()
        r.observe(song("a"), at: t0)
        r.set(song("c"))
        #expect(r.accepted?.catalogID == "c")
        #expect(r.steadyAt == nil)
        // Then the reads go on from it.
        r.observe(song("c", at: 1), at: at(1))
        r.observe(song("c", at: 2), at: at(2))
        #expect(r.steadyAt == at(2))
    }

    @Test func nothingLoadedCountsLikeASong() {
        var r = SteadyReadings()
        r.observe(song("a"), at: t0)
        r.observe(nil, at: at(1))
        r.observe(nil, at: at(2))
        #expect(r.accepted != nil)
        r.observe(nil, at: at(3))
        #expect(r.accepted == nil)
    }
}
