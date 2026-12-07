import CoreGraphics

/// Where Home's capsule above the song ("Last played on Mac", "Playing on
/// iPhone") goes (8 December 2026).
///
/// The song's title, artist and album keep their middle on the artwork's
/// in every state, so the title doesn't move when the capsule comes. The
/// capsule goes above the title. When the text is nearly as tall as the
/// artwork (two lines of title, the artist, two lines of album), there's no
/// room for it inside the artwork's height, and it rises past the artwork's
/// top into the gap above the song, as far as that gap allows less a margin.
/// Only past that does the text go down, as little as it can (on an iPhone 15
/// Pro it went down 21 points before).
public enum SongLabelPlacement {
    /// The space kept between the capsule and whatever is above the song.
    public static let margin: CGFloat = 8
    /// Between the capsule and the title.
    public static let gap: CGFloat = 4

    /// How far the capsule rises past the artwork's top: 0 when it fits
    /// inside the artwork's height.
    ///
    /// - Parameters:
    ///   - labelHeight: the capsule's height.
    ///   - textHeight: the title, artist and album together.
    ///   - artwork: the artwork's height.
    ///   - roomAbove: the gap between the song and what's above it.
    public static func rise(labelHeight: CGFloat, textHeight: CGFloat, artwork: CGFloat, roomAbove: CGFloat) -> CGFloat {
        let needed = labelHeight + gap + textHeight / 2 - artwork / 2
        return min(max(0, needed), max(0, roomAbove - margin))
    }
}
