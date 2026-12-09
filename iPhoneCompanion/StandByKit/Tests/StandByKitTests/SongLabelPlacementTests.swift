import CoreGraphics
import Testing
@testable import StandByKit

/// The label above Home's song (9 December 2026): never above the artwork's
/// top; the text goes down instead, as little as it can.
@Suite struct SongLabelPlacementTests {
    /// The text's top, measured from the artwork's top, with the text's
    /// `textMiddle` on the artwork's middle.
    private func textTop(labelHeight: CGFloat, textHeight: CGFloat, artwork: CGFloat) -> CGFloat {
        artwork / 2 - SongLabelPlacement.textMiddle(textHeight: textHeight, labelHeight: labelHeight, artwork: artwork)
    }

    /// The label's top, measured from the artwork's top.
    private func labelTop(labelHeight: CGFloat, textHeight: CGFloat, artwork: CGFloat) -> CGFloat {
        textTop(labelHeight: labelHeight, textHeight: textHeight, artwork: artwork) - SongLabelPlacement.gap - labelHeight
    }

    @Test func aShortSongStaysOnTheArtworksMiddle() {
        // A title, artist and album of one line each: about 66 points.
        #expect(SongLabelPlacement.textMiddle(textHeight: 66, labelHeight: 24, artwork: 128) == 33)
        #expect(labelTop(labelHeight: 24, textHeight: 66, artwork: 128) > 0)
    }

    @Test func aTallSongGoesDownSoTheLabelMeetsTheArtworksTop() {
        // Measured on an iPhone 15 Pro: two lines of title, the artist and
        // two lines of album, 114.6 points, beside 128-point artwork.
        #expect(labelTop(labelHeight: 24, textHeight: 114.6, artwork: 128) == 0)
        // 21.3 points lower than with its middle on the artwork's.
        let lower = textTop(labelHeight: 24, textHeight: 114.6, artwork: 128) - (128 / 2 - 114.6 / 2)
        #expect(abs(lower - 21.3) < 0.01)
    }

    @Test func aTwoLineLabelMovesAOneLineSongDownATouch() {
        // "iPhone is playing “…”" on two lines (about 38 points) over a
        // title, artist and album of one line each, beside 128-point artwork.
        #expect(labelTop(labelHeight: 38, textHeight: 72, artwork: 128) == 0)
        let lower = textTop(labelHeight: 38, textHeight: 72, artwork: 128) - (128 / 2 - 72 / 2)
        #expect(abs(lower - 14) < 0.01)
    }

    @Test func theLabelNeverStartsAboveTheArtwork() {
        for label in stride(from: CGFloat(16), through: 80, by: 4) {
            for text in stride(from: CGFloat(20), through: 220, by: 5) {
                for artwork: CGFloat in [120, 128, 140, 180] {
                    let top = labelTop(labelHeight: label, textHeight: text, artwork: artwork)
                    #expect(top >= -0.001)
                    // And the text goes down only as far as it must: either
                    // it's centred, or the label sits on the artwork's top.
                    let centred = textTop(labelHeight: label, textHeight: text, artwork: artwork) == artwork / 2 - text / 2
                    #expect(centred || abs(top) < 0.001)
                }
            }
        }
    }
}
