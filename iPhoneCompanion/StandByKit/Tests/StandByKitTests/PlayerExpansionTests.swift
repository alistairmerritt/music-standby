import CoreGraphics
import Testing
@testable import StandByKit

/// Home's two players opening and folding in place (22 December 2026).
@Suite struct PlayerExpansionTests {
    let samples: [CGFloat] = stride(from: -0.1, through: 1.1, by: 0.01).map { CGFloat($0) }

    @Test func twoCardsAreNeverBothOpenOrBothFolded() {
        for second in samples {
            let first = PlayerExpansion.openness(index: 0, count: 2, second: second)
            let other = PlayerExpansion.openness(index: 1, count: 2, second: second)
            #expect(abs(first + other - 1) < 0.0001)
            #expect((0...1).contains(first) && (0...1).contains(other))
        }
        #expect(PlayerExpansion.openness(index: 0, count: 2, second: 0) == 1)
        #expect(PlayerExpansion.openness(index: 1, count: 2, second: 1) == 1)
    }

    @Test func aCardAloneIsAlwaysOpen() {
        for second in samples { #expect(PlayerExpansion.openness(index: 0, count: 1, second: second) == 1) }
    }

    @Test func neverTwoContinues() {
        for second in samples {
            let held = (0..<2).filter { PlayerExpansion.holdsActions(PlayerExpansion.openness(index: $0, count: 2, second: second)) }
            #expect(held.count <= 1)
        }
        #expect(PlayerExpansion.holdsActions(1))
        #expect(!PlayerExpansion.holdsActions(0))
    }

    @Test func theArtworkTravelsOnceAndOnlyForwards() {
        #expect(PlayerExpansion.cover(0) == 0)
        #expect(PlayerExpansion.cover(1) == 1)
        var last: CGFloat = -1
        for t in samples {
            let value = PlayerExpansion.cover(t)
            #expect(value >= last)
            last = value
        }
        // Folding, the artwork is at its folded size before the folded row's words return.
        #expect(PlayerExpansion.cover(0.11) == 0)
    }

    @Test func theFoldedRowShowsOnlyWhenTheArtworkHasLeftRoomForIt() {
        #expect(PlayerExpansion.folded(0) == 1)
        #expect(PlayerExpansion.folded(0.11) == 0)
        for t in samples where PlayerExpansion.folded(t) > 0 {
            #expect(PlayerExpansion.cover(t) == 0)
        }
    }

    @Test func theWordsCrossQuicklyInTheMiddle() {
        #expect(PlayerExpansion.wordsCrossing(0.3) == 0)
        #expect(PlayerExpansion.wordsCrossing(0.8) == 1)
        let crossing = samples.filter { (0.01...0.99).contains(PlayerExpansion.wordsCrossing($0)) }
        #expect(crossing.count <= 6)
        #expect(!PlayerExpansion.wordsMoving(0) && !PlayerExpansion.wordsMoving(1) && PlayerExpansion.wordsMoving(0.5))
    }

    @Test func aPartNeverShowsCutOffByTheCardsEdge() {
        for height in stride(from: CGFloat(0), through: 600, by: 5) {
            let shown = PlayerExpansion.part(cardHeight: height, foot: 400, openness: 1, playerHeight: 600)
            if height < 400 { #expect(shown == 0) }
        }
        #expect(PlayerExpansion.part(cardHeight: 420, foot: 400, openness: 1, playerHeight: 600) == 1)
    }

    /// 21 December, night: Continue's block ends at the player's own foot,
    /// and was never shown, even with its player open (TestFlight 202612212236).
    @Test func everyPartShowsInTheOpenPlayer() {
        for foot in stride(from: CGFloat(10), through: 459, by: 7) {
            #expect(PlayerExpansion.part(cardHeight: 459, foot: foot, openness: 1, playerHeight: 459) == 1)
        }
        #expect(PlayerExpansion.part(cardHeight: 459, foot: 459, openness: 1, playerHeight: 459) == 1)
        #expect(PlayerExpansion.part(cardHeight: 300, foot: 459, openness: 1, playerHeight: 459) == 0)
    }

    @Test func aPartNotYetMeasuredStaysHidden() {
        #expect(PlayerExpansion.part(cardHeight: 0, foot: .infinity, openness: 1, playerHeight: 0) == 0)
        #expect(PlayerExpansion.part(cardHeight: 400, foot: .infinity, openness: 1, playerHeight: 400) == 0)
    }

    @Test func aFoldingPlayersControlsGoEarlyAndComeLate() {
        // Mostly folded: hidden however tall the card still is.
        #expect(PlayerExpansion.part(cardHeight: 1000, foot: 100, openness: 0.5, playerHeight: 1000) == 0)
        #expect(PlayerExpansion.part(cardHeight: 1000, foot: 100, openness: 0.85, playerHeight: 1000) == 1)
    }

    @Test func nothingHiddenCanBeUsed() {
        for t in samples {
            #expect(!(PlayerExpansion.playerLive(isTarget: true, openness: t) && PlayerExpansion.foldedLive(isTarget: true, openness: t)))
            #expect(!PlayerExpansion.playerLive(isTarget: false, openness: t))
            #expect(!PlayerExpansion.foldedLive(isTarget: true, openness: t))
            if PlayerExpansion.playerLive(isTarget: true, openness: t) { #expect(PlayerExpansion.part(cardHeight: 1000, foot: 0, openness: t, playerHeight: 1000) == 1) }
            if PlayerExpansion.foldedLive(isTarget: false, openness: t) { #expect(PlayerExpansion.folded(t) > 0.8) }
        }
    }

    @Test func mixHoldsToTheEnds() {
        #expect(PlayerExpansion.mix(10, 20, -1) == 10)
        #expect(PlayerExpansion.mix(10, 20, 2) == 20)
        #expect(PlayerExpansion.mix(10, 20, 0.5) == 15)
        let rect = PlayerExpansion.mix(CGRect(x: 0, y: 0, width: 48, height: 48), CGRect(x: 0, y: 40, width: 120, height: 120), 0.5)
        #expect(rect == CGRect(x: 0, y: 20, width: 84, height: 84))
    }
}
