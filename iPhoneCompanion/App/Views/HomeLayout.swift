import SwiftUI

// How Home is set out (19 December 2026, Direction D.1, from review). Home's
// column and each session's sheet are one list of parts, top to bottom: the
// title, the song, its controls, Up Next, and Continue with the other
// device on the floor. Each part says how much space goes above it
// (`HomeSpace`), and `HomeColumn` works them all out in one pass.

/// The space above a part of Home's column: as designed on an iPhone 13
/// mini, the least it closes to when the parts don't fit, and the most it
/// opens to on a taller iPhone, by the screen `height` where it gets there
/// (an iPhone 18 Pro Max's, unless it says).
struct HomeSpace: Equatable {
    var usual: CGFloat, least: CGFloat, most: CGFloat, height: CGFloat
    /// Under the transport: the scrubber's times are above it, so as much
    /// again goes below, and it stays midway between the two lines.
    var mirrorsTimes = false

    init(_ usual: CGFloat, least: CGFloat, most: CGFloat? = nil, by height: CGFloat = 860) {
        (self.usual, self.least, self.most, self.height) = (usual, least, most ?? usual, height)
    }

    var underTransport: HomeSpace { var space = self; space.mirrorsTimes = true; return space }

    /// The title row, from the status bar.
    static let top = HomeSpace(12, least: 12, most: 20)
    static let shortTop = HomeSpace(4, least: 4)
    /// The song, below the title row.
    static let header = HomeSpace(28, least: 10, most: 44)
    /// A banner or the Mac's card, between the two.
    static let banner = HomeSpace(18, least: 12)
    /// The song to its controls: the two are one thing, so closer than the title.
    static let song = HomeSpace(23, least: 8, most: 40)
    /// The Mac's card where the controls were.
    static let card = HomeSpace(28, least: 16)
    /// Either side of the transport. The scrubber and the volume are 134
    /// points apart on an iPhone 15 Pro, and 138 where there's room.
    static let transport = HomeSpace(9, least: 2, most: 12, by: 790)
    static let shortTransport = HomeSpace(4, least: 0)
    static let upNext = HomeSpace(25, least: 8, most: 38)
    /// What's playing to what can be done with it: the widest, as the
    /// screen's spare height goes here.
    static let rest = HomeSpace(28, least: 8, most: .infinity)
    /// Under the last part.
    static let foot = HomeSpace(14, least: 4, most: 20)

    /// The space on a screen this tall inside its safe areas: as designed
    /// up to a 13 mini's 728 points, then opening evenly.
    func opened(on screen: CGFloat) -> CGFloat {
        guard most != .infinity else { return usual }
        return usual + (most - usual) * min(max((screen - 728) / (height - 728), 0), 1)
    }

    fileprivate struct Key: LayoutValueKey { static let defaultValue = HomeSpace(0, least: 0) }
}

extension View {
    /// The space above this part of Home's column. The part moves as one:
    /// otherwise what's new in it appears where the part is going while the
    /// rest is still on its way.
    func space(_ space: HomeSpace) -> some View { geometryGroup().layoutValue(key: HomeSpace.Key.self, value: space) }
}

/// Home's parts from top to bottom, the last on the floor.
///
/// How open the spaces are comes from the screen's height and nothing else,
/// so on one iPhone every part is in the same place whatever the two devices
/// are doing; all the height left over goes in one space, above the floor.
/// Where there's too little, the spaces close together, each by the same
/// share of what it can give: no iPhone but an old, small one should have to
/// scroll (19 December 2026, from review). Past that, Home grows and scrolls.
///
/// Until 19 December 2026 Home measured its parts as laid out, worked the
/// gaps out from that and laid out again, so they settled a moment after.
struct HomeColumn: Layout {
    /// The screen's, inside its safe areas.
    var height: CGFloat
    /// Whether the spaces close when the parts don't fit. Not at the
    /// accessibility text sizes, which scroll anyway.
    var closes: Bool

    private func measure(_ subviews: Subviews, _ width: CGFloat?) -> (heights: [CGFloat], gaps: [CGFloat], foot: CGFloat) {
        // Each part's natural height, never less: text never truncates to fit.
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        let spaces = subviews.map { $0[HomeSpace.Key.self] }
        var gaps = spaces.map { $0.opened(on: height) }
        var foot = HomeSpace.foot.opened(on: height)
        // The scrubber's line is 12 points into its view, with the times
        // under its 24-point strip; the volume's line is 12 into its own.
        let times = spaces.indices.map { spaces[$0].mirrorsTimes && $0 >= 2 ? max(0, heights[$0 - 2] - 24) : 0 }
        let spare = height - heights.reduce(0, +) - times.reduce(0, +) - gaps.reduce(foot, +)
        if spare >= 0 {
            if let rest = spaces.firstIndex(where: { $0.most == .infinity }) { gaps[rest] += spare }
        } else if closes {
            let most = gaps.reduce(foot, +), least = spaces.map(\.least).reduce(HomeSpace.foot.least, +)
            let closed = most > least ? min(-spare / (most - least), 1) : 0
            gaps = zip(gaps, spaces).map { $0 - ($0 - $1.least) * closed }
            foot -= (foot - HomeSpace.foot.least) * closed
        }
        // Down, so rounding never makes a screen that fits scroll.
        return (heights, zip(gaps, times).map { ($0 + $1).rounded(.down) }, foot.rounded(.down))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let parts = measure(subviews, proposal.width)
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width, height: max(height, parts.heights.reduce(0, +) + parts.gaps.reduce(0, +) + parts.foot))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let parts = measure(subviews, bounds.width)
        var y = bounds.minY
        for (index, subview) in subviews.enumerated() {
            y += parts.gaps[index]
            let last = index == subviews.count - 1 && subviews.count > 1
            // The last exactly on the floor, whatever the rounding left over.
            let top = last ? max(y, bounds.maxY - parts.foot - parts.heights[index]) : y
            // The same proposal as when measuring.
            subview.place(at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading,
                          proposal: ProposedViewSize(width: bounds.width, height: nil))
            y += parts.heights[index]
        }
    }
}

/// What Home's column takes from its screen's size, known before anything
/// is laid out.
struct HomeScreenSize: Equatable {
    /// Under 700 points with its bars: an iPhone SE or the like.
    let isShort: Bool
    /// The song's artwork: the same share of the width on every iPhone, 140
    /// points on a 15 Pro (it was 128 on all of them).
    let artwork: CGFloat

    init(_ proxy: GeometryProxy) {
        let insets = proxy.safeAreaInsets
        isShort = proxy.size.height + insets.top + insets.bottom < 700
        artwork = isShort ? 120 : min(max((proxy.size.width * 0.357).rounded(), 120), 157)
    }
}

extension EnvironmentValues {
    /// Home on a short screen, such as an iPhone SE's (7 December 2026).
    @Entry var compactHome = false
    /// `HomeScreenSize.artwork`.
    @Entry var songArtworkSize: CGFloat = 140
}

// MARK: Motion

extension Animation {
    /// Home's one change, whatever changes: the song, the device that leads,
    /// the connection. With Reduce Motion, a short fade.
    static func home(reduceMotion: Bool) -> Animation { reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.45) }
}

extension AnyTransition {
    /// Words, or a part, giving its place to another: the old goes before
    /// the new comes, so two are never read at once. Nothing slides. Over
    /// within Home's own change.
    static var giveWay: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.28).delay(0.09)),
                    removal: .opacity.animation(.easeOut(duration: 0.12)))
    }

    /// A part coming where there was nothing, such as the other device's
    /// card: once what's above it has moved out of its way.
    static var arrive: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.22)),
                    removal: .opacity.animation(.easeOut(duration: 0.12)))
    }
}

// MARK: Type

extension View {
    /// Home's quieter text: an artist under a title, words under a button.
    /// Measured from the pixels, 5 : 1 or more on every demo cover and in
    /// light mode; with Increase Contrast, stronger.
    func secondInk() -> some View { modifier(Ink(level: 0.68)) }
    /// Marks, and what can't be used: a chevron, a greyed Continue.
    func markInk() -> some View { modifier(Ink(level: 0.5)) }
    /// The small line that says what a block is: "Playing on Mac", "Up
    /// Next", "Paused on iPhone". One style in all three places.
    func eyebrow() -> some View { font(.footnote.weight(.semibold)).secondInk() }
}

private struct Ink: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let level: Double

    func body(content: Content) -> some View {
        content.foregroundStyle(Color.primary.opacity(contrast == .increased ? min(1, level + 0.25) : level))
    }
}

/// Where a song is, above its title: the device and what it's doing. Only
/// the words that change give way; the line keeps its place.
struct SessionWords: View {
    let text: String
    let symbol: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ZStack(alignment: .leading) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                // Taller than the words on some symbols, the iPhone's among
                // them: the line keeps the words' height.
                Image(systemName: symbol).imageScale(.small).padding(.vertical, -4)
                Text(text)
            }
            .id(text)
            .transition(.giveWay)
        }
        .eyebrow()
        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Wider layouts

/// The player's gaps in Home's wider layouts (14 December 2026): an iPad, an
/// iPhone on its side.
struct WideSpacing: Equatable {
    var compact = false
    var transportGap: CGFloat { compact ? 6 : 12 }
    var volumeToUpNext: CGFloat { compact ? 16 : 32 }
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
