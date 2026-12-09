import CoreGraphics

/// Where Home's label above the song ("Playing on Mac", "Last played on
/// Mac", "Playing on iPhone") goes.
///
/// The song's title, artist and album keep their middle on the artwork's,
/// and the label goes above the title. The label never starts above the
/// artwork's top (9 December 2026, from the iPhone: rising past it looked
/// wrong). When the label and the text don't both fit inside the artwork's
/// height that way, the text goes down, as little as it can, so the label's
/// top meets the artwork's.
public enum SongLabelPlacement {
    /// Between the label and the title.
    public static let gap: CGFloat = 4

    /// Where the text's middle goes, measured from the text's top: the
    /// point lined up with the artwork's middle. Half the text's height when
    /// the label fits above it inside the artwork's height; less when it
    /// doesn't, which moves the text down.
    ///
    /// - Parameters:
    ///   - textHeight: the title, artist and album together.
    ///   - labelHeight: the label's height.
    ///   - artwork: the artwork's height.
    public static func textMiddle(textHeight: CGFloat, labelHeight: CGFloat, artwork: CGFloat) -> CGFloat {
        min(textHeight / 2, artwork / 2 - (labelHeight + gap))
    }
}
