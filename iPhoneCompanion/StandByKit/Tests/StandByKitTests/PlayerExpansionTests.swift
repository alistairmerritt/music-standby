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

    /// The artwork grows exactly as its card does: no easing of its own
    /// on top of the motion's (it once did 60% of its growing in 63 ms).
    @Test func theArtworkMovesWithItsCard() {
        for t in samples {
            #expect(PlayerExpansion.cover(t) == min(max(t, 0), 1))
        }
        let folded = CGRect(x: 20, y: 16, width: 48, height: 48), open = CGRect(x: 20, y: 50, width: 297, height: 297)
        for t in samples where (0...1).contains(t) {
            let art = PlayerExpansion.mix(folded, open, PlayerExpansion.cover(t))
            let card = PlayerExpansion.mix(79, 617, t)
            #expect(abs((art.width - 48) / 249 - (card - 79) / 538) < 0.0001)
        }
    }

    /// The pacing is the same each way, so opening one card and folding
    /// the other mirror, and the two always add up to one card's travel.
    @Test func thePacingIsTheSameBothWays() {
        #expect(PlayerExpansion.paced(0) == 0 && PlayerExpansion.paced(1) == 1)
        var last: CGFloat = -1
        for t in samples {
            let value = PlayerExpansion.paced(t)
            #expect(abs(value + PlayerExpansion.paced(1 - t) - 1) < 0.0001)
            #expect(value >= last)
            last = value
        }
    }

    /// The folded row's words give way to the player's one after the
    /// other: never both at once, and the row's only while there's room.
    @Test func theWordsHandOverOneAfterTheOther() {
        for t in samples {
            let row = PlayerExpansion.rowWords(t, spare: 100), player = PlayerExpansion.playerWords(t)
            #expect(row == 0 || player == 0)
        }
        #expect(PlayerExpansion.rowWords(0, spare: 0) == 1)
        #expect(PlayerExpansion.rowWords(0, spare: -32) == 0)
        #expect(PlayerExpansion.rowWords(0.4, spare: 100) == 0)
        #expect(PlayerExpansion.playerWords(0.3) == 0 && PlayerExpansion.playerWords(0.5) == 1)
    }

    @Test func aLabelOverTheArtworkGoesBeforeTheArtworkReachesIt() {
        #expect(PlayerExpansion.clear(of: 60, foot: 40) == 1)
        #expect(PlayerExpansion.clear(of: 40, foot: 40) == 0)
        #expect(PlayerExpansion.clear(of: 20, foot: 40) == 0)
        #expect(PlayerExpansion.clear(of: 60, foot: .infinity) == 0)
    }

    /// At the largest text sizes the folded row's artwork sits well below
    /// the player's first line, which was drawn over the row's.
    @Test func inATallRowTheTwoFirstLinesAreNeverReadTogether() {
        #expect(PlayerExpansion.status(0, clearOf: 90, foot: 40, tallRow: true) == 0)
        #expect(PlayerExpansion.status(1, clearOf: 90, foot: 40, tallRow: true) == 1)
        #expect(PlayerExpansion.status(0.1, clearOf: 90, foot: 40, tallRow: false) == 1)
        for t in samples {
            #expect(PlayerExpansion.rowWords(t, spare: 100) == 0 || PlayerExpansion.status(t, clearOf: 90, foot: 40, tallRow: true) == 0)
        }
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

    @Test func aPlayersControlsComeLateAndGoEarly() {
        // Before its window: hidden however tall the card already is.
        #expect(PlayerExpansion.part(cardHeight: 1000, foot: 100, openness: 0.7, playerHeight: 1000, from: 0.8, to: 0.9) == 0)
        #expect(PlayerExpansion.part(cardHeight: 1000, foot: 100, openness: 0.9, playerHeight: 1000, from: 0.8, to: 0.9) == 1)
        // With no window, only the card's room decides.
        #expect(PlayerExpansion.part(cardHeight: 1000, foot: 100, openness: 0.5, playerHeight: 1000) == 1)
    }

    /// A part riding under the artwork needs the card to reach where it is
    /// now, not where it rests.
    @Test func aRidingPartWaitsForTheCardToReachIt() {
        #expect(PlayerExpansion.part(cardHeight: 430, foot: 400, rise: 0, openness: 1, playerHeight: 600) == 1)
        #expect(PlayerExpansion.part(cardHeight: 430, foot: 400, rise: 50, openness: 1, playerHeight: 600) == 0)
        #expect(PlayerExpansion.part(cardHeight: 380, foot: 400, rise: -50, openness: 1, playerHeight: 600) == 1)
    }

    /// Continue shows once its button is in the card: the room under it
    /// (trim) needn't be, so it isn't held back to the motion's last frame.
    @Test func continueShowsOnceItsButtonIsInTheCard() {
        let playerHeight: CGFloat = 617, foot: CGFloat = 617, trim: CGFloat = 40
        #expect(PlayerExpansion.part(cardHeight: 600, foot: foot, openness: 1, playerHeight: playerHeight, trim: trim) == 1)
        #expect(PlayerExpansion.part(cardHeight: 540, foot: foot, openness: 1, playerHeight: playerHeight, trim: trim) == 0)
        #expect(PlayerExpansion.part(cardHeight: playerHeight, foot: foot, openness: 1, playerHeight: playerHeight, trim: trim) == 1)
    }

    @Test func nothingHiddenCanBeUsed() {
        for t in samples {
            #expect(!(PlayerExpansion.playerLive(isTarget: true, openness: t) && PlayerExpansion.foldedLive(isTarget: true, openness: t)))
            #expect(!PlayerExpansion.playerLive(isTarget: false, openness: t))
            #expect(!PlayerExpansion.foldedLive(isTarget: true, openness: t))
            if PlayerExpansion.playerLive(isTarget: true, openness: t) { #expect(PlayerExpansion.part(cardHeight: 1000, foot: 0, openness: t, playerHeight: 1000) == 1) }
            if PlayerExpansion.foldedLive(isTarget: false, openness: t) { #expect(PlayerExpansion.rowWords(t, spare: 0) == 1) }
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
