import CoreGraphics
import Testing
@testable import StandByKit

/// The capsule above Home's song (8 December 2026): the title keeps its place
/// when it comes, and the capsule only rises past the artwork as far as the
/// gap above the song allows.
@Suite struct SongLabelPlacementTests {
    /// The title's top, measured from the artwork's top, with the text's
    /// middle on the artwork's, the capsule `rise` above the artwork, and
    /// the text going down only as far as it has to.
    private func titleTop(labelHeight: CGFloat, textHeight: CGFloat, artwork: CGFloat, rise: CGFloat) -> CGFloat {
        max(artwork / 2 - textHeight / 2, labelHeight + SongLabelPlacement.gap - rise)
    }

    @Test func aShortSongKeepsTheCapsuleInsideTheArtworksHeight() {
        // A title, artist and album of one line each: about 66 points.
        #expect(SongLabelPlacement.rise(labelHeight: 24, textHeight: 66, artwork: 128, roomAbove: 38) == 0)
    }

    @Test func theTallestSongRisesTheCapsuleSoTheTitleStays() {
        // Measured on an iPhone 15 Pro: two lines of title, the
        // artist and two lines of album, 114.6 points, beside 128-point
        // artwork, 38 points under the title row.
        let rise = SongLabelPlacement.rise(labelHeight: 24, textHeight: 114.6, artwork: 128, roomAbove: 38)
        #expect(abs(rise - 21.3) < 0.01)
        let withCapsule = titleTop(labelHeight: 24, textHeight: 114.6, artwork: 128, rise: rise)
        #expect(abs(withCapsule - (128 / 2 - 114.6 / 2)) < 0.01)
    }

    @Test func aShortGapCapsTheRiseAndTheTextGoesDownTheRest() {
        // An iPhone SE: 120-point artwork, 20 points under the title row.
        let rise = SongLabelPlacement.rise(labelHeight: 24, textHeight: 114.6, artwork: 120, roomAbove: 20)
        #expect(rise == 12)
        let live = 120 / 2 - 114.6 / 2
        let withCapsule = titleTop(labelHeight: 24, textHeight: 114.6, artwork: 120, rise: rise)
        #expect(abs((withCapsule - live) - 13.3) < 0.01)
    }

    @Test func noGapMeansNoRise() {
        #expect(SongLabelPlacement.rise(labelHeight: 24, textHeight: 114.6, artwork: 128, roomAbove: 0) == 0)
        #expect(SongLabelPlacement.rise(labelHeight: 24, textHeight: 114.6, artwork: 128, roomAbove: 6) == 0)
    }

    @Test func neverCloserThanTheMarginToWhatsAbove() {
        for room in stride(from: CGFloat(0), through: 60, by: 2) {
            let rise = SongLabelPlacement.rise(labelHeight: 30, textHeight: 128, artwork: 128, roomAbove: room)
            #expect(rise <= max(0, room - SongLabelPlacement.margin))
        }
    }
}
