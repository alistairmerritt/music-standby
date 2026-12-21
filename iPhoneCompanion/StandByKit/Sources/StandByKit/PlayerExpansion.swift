import CoreGraphics

/// The arithmetic of Home's two players opening and folding in place
/// (22 December 2026). One number drives it, how open the second card is,
/// 0 to 1; the first card is always as folded as the second is open, so the
/// two can never both be open or both folded. Everything else (the
/// artwork's travel, what shows, what can be tapped) is read from each
/// card's openness by the rules here, the same rules either way, so a tap
/// that turns the change round mid-way never makes anything jump.
public enum PlayerExpansion {
    /// How open the card at `index` is, of `count`, when the second is
    /// `second` open. A card alone is always open.
    public static func openness(index: Int, count: Int, second: CGFloat) -> CGFloat {
        guard count == 2 else { return 1 }
        let second = clamp(second)
        return index == 1 ? second : 1 - second
    }

    /// `a` to `b`, `t` of the way, `t` held to 0...1.
    public static func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * clamp(t) }

    public static func mix(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: mix(a.minX, b.minX, t), y: mix(a.minY, b.minY, t), width: mix(a.width, b.width, t), height: mix(a.height, b.height, t))
    }

    /// 0 below `from`, 1 above `to`, eased between (smoothstep).
    public static func step(_ value: CGFloat, from: CGFloat, to: CGFloat) -> CGFloat {
        let t = clamp((value - from) / (to - from))
        return t * t * (3 - 2 * t)
    }

    /// How far the artwork (and the words that travel beside it) has gone
    /// from its folded place to its open one. Opening, the card makes a
    /// little room first and the artwork grows into it; folding, the
    /// artwork is back to its folded size just before the card closes
    /// round it, so the folded row's words always have room.
    public static func cover(_ openness: CGFloat) -> CGFloat { step(openness, from: 0.12, to: 1) }

    /// How much of the folded row shows: it goes as soon as the card starts
    /// to open, and comes back only as it finishes folding, once the artwork
    /// is small enough to leave its words clear.
    public static func folded(_ openness: CGFloat) -> CGFloat { 1 - step(openness, from: 0.02, to: 0.11) }

    /// While the words travel, how far they've turned from the folded row's
    /// to the player's: a quick crossing at the middle of the artwork's
    /// travel, so the two are never both legible.
    public static func wordsCrossing(_ openness: CGFloat) -> CGFloat { step(cover(openness), from: 0.46, to: 0.54) }

    /// Whether the words are on their way: neither form's own words show.
    public static func wordsMoving(_ openness: CGFloat) -> Bool { openness > 0.001 && openness < 0.999 }

    /// How far past a part's foot the card's edge goes while the part fades.
    public static let room: CGFloat = 20

    /// How much of one of the player's parts shows, its foot `foot` down
    /// the card: only once the card holds all of it, and only once the card
    /// is mostly open (`from` to `to`), so a folding player's controls go
    /// early and an opening one's come late, and nothing is ever drawn cut
    /// off by the card's edge.
    ///
    /// A part whose foot is the player's own (Continue, with the room under
    /// its button) fades over the last `room` of the card's growth, so the
    /// open player always shows everything in it.
    public static func part(cardHeight: CGFloat, foot: CGFloat, openness: CGFloat, playerHeight: CGFloat,
                            from: CGFloat = 0.5, to: CGFloat = 0.85) -> CGFloat {
        guard foot.isFinite, playerHeight > 0 else { return 0 }
        let start = min(foot, playerHeight - room)
        return min(step(cardHeight, from: start, to: start + room), step(openness, from: from, to: to))
    }

    /// Whether a card's player can be used: it's the card opened, and it's
    /// there. Until then nothing in it can be tapped or read out.
    public static func playerLive(isTarget: Bool, openness: CGFloat) -> Bool { isTarget && openness > 0.96 }

    /// Whether a card's folded row can be used: it's not the card opened,
    /// and it's folded.
    public static func foldedLive(isTarget: Bool, openness: CGFloat) -> Bool { !isTarget && openness < 0.04 }

    /// Whether a card holds Continue: past half open. Of two cards at most
    /// one is, at every moment, so there's never a second Continue (with
    /// its own dialogs and prompts) on screen.
    public static func holdsActions(_ openness: CGFloat) -> Bool { openness > 0.5 }

    private static func clamp(_ t: CGFloat) -> CGFloat { min(max(t, 0), 1) }
}
