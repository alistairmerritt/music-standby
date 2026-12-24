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

    /// How open a card looks, from how far its spring has gone: eased in
    /// and out (smoothstep), the same both ways. The spring keeps a change
    /// of mind continuous (it carries its speed into the turn); this gives
    /// the movement a soft start as well as a soft landing.
    public static func paced(_ progress: CGFloat) -> CGFloat { step(progress, from: 0, to: 1) }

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

    /// How far the artwork has gone from its folded place to its open one:
    /// exactly as far as the card has, so the artwork and its card move as
    /// one thing, at one speed (22 December 2026; before, the artwork had
    /// its own easing on top of the motion's, and did most of its growing
    /// in a tenth of a second).
    public static func cover(_ openness: CGFloat) -> CGFloat { clamp(openness) }

    /// Over this stretch of openness the folded row's words give way to
    /// the player's, one after the other, never both.
    public static let rowWordsGo: ClosedRange<CGFloat> = 0.24...0.36
    public static let playerWordsCome: ClosedRange<CGFloat> = 0.36...0.5

    /// How much of the folded row's words show: while there's room for
    /// them beside the artwork at their own width (`spare`, in points, what
    /// they have beyond it), and until the player's words take over.
    public static func rowWords(_ openness: CGFloat, spare: CGFloat) -> CGFloat {
        min(step(spare, from: -32, to: 0), 1 - step(openness, from: rowWordsGo.lowerBound, to: rowWordsGo.upperBound))
    }

    /// How much of the player's own words (the song) show, by openness.
    public static func playerWords(_ openness: CGFloat) -> CGFloat {
        step(openness, from: playerWordsCome.lowerBound, to: playerWordsCome.upperBound)
    }

    /// How much of something over the artwork shows: all of it while the
    /// artwork's top is 8 points or more below its foot, none once it reaches it.
    public static func clear(of top: CGFloat, foot: CGFloat) -> CGFloat {
        guard foot.isFinite else { return 0 }
        return step(top - foot, from: 0, to: 8)
    }

    /// How much of the player's first line ("Playing on Mac") shows. The
    /// artwork covers its place in a folded row of ordinary height. At the
    /// accessibility text sizes the row is taller, its artwork in the middle
    /// is clear of that place, and the line showed through the row's own
    /// (`tallRow`): there it also waits for the row's words to go (v1.1).
    public static func status(_ openness: CGFloat, clearOf top: CGFloat, foot: CGFloat, tallRow: Bool) -> CGFloat {
        let shown = clear(of: top, foot: foot)
        return tallRow ? min(shown, playerWords(openness)) : shown
    }

    /// How far past a part's foot the card's edge goes while the part fades.
    public static let room: CGFloat = 20

    /// How much of one of the player's parts shows: only once the card
    /// holds all of it, with the part `rise` points from where it rests
    /// (moving with the artwork) and its foot at rest `foot` down the card;
    /// and only once the card is open past `from` (to `to`), if given.
    ///
    /// A part whose foot is the player's own (Continue, with the room under
    /// its button) needs only that room's worth less, so the open player
    /// always shows everything in it. `trim` is room at the foot of a part
    /// that needn't be inside the card for it to show (under Continue).
    public static func part(cardHeight: CGFloat, foot: CGFloat, rise: CGFloat = 0, openness: CGFloat, playerHeight: CGFloat,
                            from: CGFloat = 0, to: CGFloat = 0, trim: CGFloat = 0) -> CGFloat {
        guard foot.isFinite, playerHeight > 0 else { return 0 }
        let foot = foot - trim
        let start = foot + rise - max(0, foot - (playerHeight - room))
        let held = step(cardHeight, from: start, to: start + room)
        return to > from ? min(held, step(openness, from: from, to: to)) : held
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
