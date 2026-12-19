import SwiftUI

/// Home's spacing (8 December 2026). Deliberately uneven: the player sits at
/// the top with Apple Music's rhythm, Continue Listening on the floor, and
/// the screen's spare height goes between the two. On a tall screen a small
/// share of it opens up the player (`extra`). A short screen, such as an
/// iPhone SE's, keeps the tighter values and no extra.
///
/// Where there's too little height instead, the gaps close together, each by
/// the same share of what it can give (`squeeze`), and only as far as it
/// takes: no iPhone but an old, small one should have to scroll (19 December
/// 2026, from review on an iPhone 15 Pro).
struct HomeSpacing: Equatable {
    var compact = false
    /// Spare height given to the player, shared out below.
    var extra: CGFloat = 0
    /// How far the gaps have closed: 0 as designed, 1 the least they go.
    var squeeze: CGFloat = 0

    /// A gap, and the least it closes to: usually, and on a compact screen.
    private func gap(_ usual: (CGFloat, least: CGFloat), compact tight: (CGFloat, least: CGFloat)) -> CGFloat {
        let gap = compact ? tight : usual
        return gap.0 - (gap.0 - gap.least) * squeeze
    }

    var topPadding: CGFloat { gap((14, least: 4), compact: (6, least: 2)) }
    var bottomPadding: CGFloat { gap((24, least: 6), compact: (16, least: 4)) }
    /// The title row to the song, or to the card when there's no song.
    var titleToSong: CGFloat { gap((38, least: 20), compact: (20, least: 12)) }
    var titleToCard: CGFloat { compact ? 14 : 18 }
    var cardToPanel: CGFloat { compact ? 20 : 30 }
    /// Never less between Up Next and Continue Listening.
    var minAboveContinue: CGFloat { compact ? 28 : 40 }
    /// How far into that gap Open in Apple Music may go when it's first. It's
    /// words alone in 44 points to the finger, so the gap looked twice the
    /// one below it, and the other device's row went too far down on an
    /// iPhone 15 Pro (19 December 2026, from review). The two now match.
    var linkLift: CGFloat { compact ? 16 : 28 }
    var artwork: CGFloat { compact ? 120 : 128 }

    // The player's gaps. `extra` goes 35% above the seek bar, 35% above Up
    // Next, and 15% either side of the transport, which so stays midway
    // between the seek bar and the volume.
    var songToControls: CGFloat { gap((34, least: 20), compact: (18, least: 12)) + extra * 0.35 }
    var transportGap: CGFloat { gap((12, least: 6), compact: (6, least: 2)) + extra * 0.15 }
    var volumeToUpNext: CGFloat { gap((28, least: 14), compact: (12, least: 6)) + extra * 0.35 }
    /// Continue's words to the other device's row.
    var continueToSession: CGFloat { gap((14, least: 8), compact: (14, least: 8)) }
    /// Without the extra: while the player shows no controls.
    var plain: HomeSpacing { HomeSpacing(compact: compact) }

    /// The most `extra` can be, and the share of the spare height it takes.
    static let maxExtra: CGFloat = 48
    static var share: CGFloat { HomeSpacingOption.share ?? 0.4 }

    /// The extra for a screen with this much room. `spare` is what's left
    /// above Continue Listening with the player at its plain spacing, beyond
    /// the minimum gap and after keeping room for two Continue Listening
    /// actions, so a second one appearing never makes Home scroll where it
    /// wouldn't have anyway, and never moves the player.
    static func extra(spare: CGFloat) -> CGFloat {
        min(max(spare * share, 0), maxExtra).rounded()
    }

    /// What the gaps on screen add up to, so that changing them can be told
    /// apart from what's between them changing.
    struct Gaps: Equatable {
        var player: CGFloat
        var floor: CGFloat
        var edges: CGFloat
        var total: CGFloat { player + floor + edges }
    }

    /// `volume`: its row shows, the transport midway. `upNext`: so does its
    /// line. `session`: the other device's row is below Continue.
    func gaps(volume: Bool, upNext: Bool, session: Bool) -> Gaps {
        Gaps(player: titleToSong + songToControls + transportGap * (volume ? 2 : 1)
                + (upNext ? volumeToUpNext + (volume ? 0 : extra * 0.15) : 0),
             floor: session ? continueToSession : 0,
             edges: topPadding + bottomPadding)
    }
}

/// Development builds' switches, for comparing the spacing on screen:
/// `-homeSpacing fixed` leaves out the extra (Direction G as first drawn);
/// `-homeSpacingShare 0.25` changes its share.
enum HomeSpacingOption {
    static var isFixed: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-homeSpacing"), arguments.count > at + 1 { return arguments[at + 1] == "fixed" }
        #endif
        return false
    }

    static var share: CGFloat? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-homeSpacingShare"), arguments.count > at + 1,
           let value = Double(arguments[at + 1]) { return CGFloat(value) }
        #endif
        return nil
    }
}

extension EnvironmentValues {
    /// Home on a short screen, such as an iPhone SE's (7 December 2026).
    @Entry var compactHome = false
    /// `HomeSpacing.linkLift`, in Home's column only: elsewhere there's room.
    @Entry var continueLinkLift: CGFloat = 0
    /// Home's spacing, for the player (8 December 2026).
    @Entry var homeSpacing = HomeSpacing()
}

/// Two views: the first at the top, the second on the floor. At least
/// `minHeight` tall, with at least `minGap` between them. Each gets its
/// natural height, never less, so when the two are taller than the screen
/// (large text, a small iPhone) Home grows and scrolls instead of squeezing
/// text. A flexible frame inside a scroll view would propose the screen's
/// height and truncate.
struct FootAnchoredStack: Layout {
    var minHeight: CGFloat
    var minGap: CGFloat

    private func heights(_ subviews: Subviews, width: CGFloat?) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let natural = heights(subviews, width: proposal.width).reduce(0, +) + minGap * CGFloat(max(0, subviews.count - 1))
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width, height: max(minHeight, natural))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, subview) in subviews.enumerated() {
            let last = index == subviews.count - 1 && subviews.count > 1
            // The same proposal as when measuring: a fixed height here would
            // let a stack inside share it out differently, and squeeze a
            // two-line title to one.
            subview.place(at: CGPoint(x: bounds.minX, y: last ? bounds.maxY : bounds.minY),
                          anchor: last ? .bottomLeading : .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}
