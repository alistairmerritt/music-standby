import StandByKit
import SwiftUI

// Home held upright, as two contained players (20 December 2026, Direction
// E.3, from the SC Home Lab). Each device's listening session sits in its
// own card: one open, as a player, and the other folded under it. Opening
// the folded card only shows it: it plays, pauses and moves nothing, and
// Continue is still the only thing that moves music.
//
// The wider layouts are unchanged (`HomeView.wideHome`).

/// How the open player shows its artwork, chosen in Settings.
enum ArtworkLayout: String, CaseIterable, Identifiable {
    /// Large on an iPhone 15's screen and up (and wherever it fits),
    /// Compact otherwise.
    case automatic
    /// The artwork beside the song.
    case compact
    /// The artwork the card's full width; the screen scrolls if it must.
    case large

    static let key = "homeArtworkLayout"
    static let standard = ArtworkLayout.automatic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .compact: "Compact"
        case .large: "Large"
        }
    }
}

extension EnvironmentValues {
    /// The volume as the contained player draws it (`VolumeLine`).
    @Entry var containedVolume = false
    @Entry fileprivate var containedFit: ContainedFit? = nil
}

/// One device's session, as Home gives it to its card: what to show, and
/// what each control does.
struct ContainedSession {
    let device: ListeningDevice
    let track: ListeningTrack
    /// For the controls and the links; nil without them.
    let attributes: MacPlaybackAttributes?
    /// The session's state is current, so it has controls.
    let live: Bool
    /// Above the song in the open player: "Playing on Mac".
    let status: String
    let statusSymbol: String
    /// The folded card's first line: the label, or why the Mac's away.
    let foldedStatus: String
    /// Both devices have this song: the folded card's second line says
    /// where it stands there ("At 0:25") in place of the artist. The title
    /// and artwork stay (21 December 2026, from review: "Same song" read as
    /// the app's state, not the listener's).
    let sameSong: String?
    let artwork: CGImage?
    let songActions: SongActions
    let links: SongLinks
    let transport: (CommandKind) -> Void
    let seek: (TimeInterval) -> Void
    /// Music's volume on the Mac; nil for this iPhone, whose volume is the system's.
    let setVolume: ((Double) -> Void)?
    /// The Mac's queue, while it can be read.
    let showUpNext: (() -> Void)?
    let openInMusic: () -> Void
    /// Open in Apple Music as the icon on the first line: it's one of the
    /// song's actions and not already the button.
    let showsMusicIcon: Bool
    /// Continue, or the demo's note.
    let actions: AnyView
    /// In place of the controls, why the Mac can't be reached.
    let note: AnyView?

    var trackID: String? { attributes?.track?.id }
}

// MARK: - The screen

struct ContainedHome: View {
    let screen: GeometryProxy
    /// The Mac's session, then this iPhone's. The order never changes:
    /// each device keeps its place, and opening one only changes which of
    /// the two is a player.
    let sessions: [ContainedSession]
    /// The card open: the session that leads, unless the other was opened.
    let open: ListeningDevice?
    let onOpen: (ListeningDevice) -> Void
    let layout: ArtworkLayout
    let header: AnyView
    /// Banners under the header: the demo's, finishing setup, the Mac's card.
    let above: [AnyView]
    /// Under both cards: the Lock Screen button, the Mac's card.
    let below: [AnyView]
    let nothing: AnyView

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How open the second card is, 0 to 1; the first is open by the rest.
    /// One value, on one spring, draws both cards: their heights, their
    /// artwork, what shows in them and what takes a tap. A tap mid-way only
    /// sends the spring the other way, from wherever it is.
    @State private var second: CGFloat = 0
    /// The card the spring is heading for.
    @State private var target: ListeningDevice?
    /// Under Reduce Motion: the cards change at once and only their words
    /// and controls come in, quickly.
    @State private var hushed = false
    @AccessibilityFocusState private var spoken: ListeningDevice?
    /// The turn under way, 0 once the cards are still; a count, so an
    /// earlier turn's end, arriving late, is told apart.
    @State private var turning = 0
    @State private var turns = 0

    var body: some View {
        let fit = ContainedFit(screen: screen, typeSize: typeSize, choice: layout)
        ScrollView {
            composition(fit)
                .frame(width: fit.width - 2 * fit.margin)
                .frame(maxWidth: .infinity)
                .padding(.top, screen.safeAreaInsets.top)
        }
        .scrollBounceBehavior(.basedOnSize)
        // Nothing scrolls under the status bar until the largest sizes, so
        // no soft edge over the header.
        .scrollEdgeEffectHidden(true, for: .top)
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        .environment(\.containedFit, fit)
        .onChange(of: open, initial: true) { before, open in turn(to: open, animated: before != open) }
    }

    private func turn(to open: ListeningDevice?, animated: Bool) {
        target = open
        let value: CGFloat = sessions.count == 2 && open == sessions[1].device ? 1 : 0
        guard value != second else { return }
        guard animated, sessions.count == 2 else {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { second = value }
            turning = 0
            return
        }
        if reduceMotion {
            // No movement: the two cards take their new sizes at once, and
            // only their words and controls come in.
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { (second, hushed) = (value, true) }
            turning = 0
            withAnimation(ContainedMotion.hushed) { hushed = false } completion: { speak(open) }
            return
        }
        // Mid-way, a quicker spring takes over from where the cards are and
        // as fast as they're going, so they turn round without a jump.
        let fit = ContainedFit(screen: screen, typeSize: typeSize, choice: layout)
        let motion = turning != 0 ? ContainedMotion.turnRound : ContainedMotion.motion(full: fit.full)
        turns += 1
        let turn = turns
        turning = turn
        withAnimation(motion, completionCriteria: .logicallyComplete) { second = value } completion: {
            // Only the latest turn's end counts: an earlier one's is stale.
            guard turning == turn else { return }
            turning = 0
            speak(open)
        }
    }

    /// VoiceOver goes to the card opened, once it's there.
    private func speak(_ device: ListeningDevice?) {
        guard let device, device == target else { return }
        spoken = device
    }

    private func openness(_ index: Int) -> CGFloat {
        PlayerExpansion.openness(index: index, count: sessions.count, second: second)
    }

    @ViewBuilder private func composition(_ fit: ContainedFit) -> some View {
        ContainedScreen(fit: fit, second: second) {
            // VoiceOver reads it as it's seen: the header, then the two
            // devices in their places.
            header.layoutValue(key: ContainedRole.self, value: .header)
            ForEach(above.indices, id: \.self) { index in
                above[index].layoutValue(key: ContainedRole.self, value: .above)
            }
            if sessions.isEmpty {
                nothing.layoutValue(key: ContainedRole.self, value: .card)
            }
            ForEach(Array(sessions.enumerated()), id: \.element.device) { index, session in
                ContainedCard(session: session, openness: openness(index), isTarget: session.device == target || sessions.count == 1,
                              upper: index == 0 && sessions.count == 2, hushed: hushed) {
                    guard session.device != target else { return }
                    onOpen(session.device)
                }
                .layoutValue(key: ContainedRole.self, value: .card)
                .layoutValue(key: ContainedOrder.self, value: index)
                .accessibilityFocused($spoken, equals: session.device)
            }
            ForEach(below.indices, id: \.self) { index in
                below[index].layoutValue(key: ContainedRole.self, value: .below)
            }
        }
    }
}

/// The motion's numbers, in one place (22 December 2026, timed frame by
/// frame in the Simulator).
///
/// One spring moves both cards, with no bounce, and every part reads it
/// through `PlayerExpansion.paced`, an even S: the cards set off at once,
/// the artwork grows in step with its card, and both land softly in about
/// 0.4 seconds. The same curve each way, so opening and folding mirror.
/// A spring, not a fixed curve, so a tap mid-way turns the cards round
/// from where they are, at the speed they're going.
enum ContainedMotion {
    /// Large artwork travels further, so it has a little longer: about 0.4
    /// seconds to settle, artwork beside the song about 0.36.
    static func motion(full: Bool) -> Animation { .spring(duration: full ? 0.5 : 0.45, bounce: 0) }
    /// Mid-way, the way back: quicker, so the change of mind is felt at
    /// once and nothing half-shown lingers.
    static let turnRound = Animation.spring(duration: 0.3, bounce: 0)
    /// Under Reduce Motion, only the words and controls come in.
    static let hushed = Animation.easeOut(duration: 0.16).delay(0.02)
}

// MARK: - Fitting the screen

/// What the players have room for on this screen, at this text size: the
/// full-width artwork or the artwork beside the song, and how open the
/// spaces are. Worked out from the screen's height, its safe areas, the
/// text size and what a player always has to hold (the song in three
/// lines, the controls, Continue, the other session), never from the song
/// playing, so nothing changes size between songs or states.
private struct ContainedFit: Equatable {
    enum Arrangement { case full, beside }

    var arrangement: Arrangement
    /// The screen to the card, a fixed share of the width (28 points on a
    /// 15 Pro), and the card to what's in it.
    var margin: CGFloat
    let inset: CGFloat = 20
    var width: CGFloat
    /// From the top of the safe area to the foot of the screen.
    var viewport: CGFloat
    /// Under the last card: just above the Home indicator.
    var foot: CGFloat
    var art: CGFloat
    /// How far the spaces open, 0 to 1, once everything fits.
    var open: CGFloat
    /// The accessibility sizes: the artwork above the song, not beside it.
    var stacked: Bool
    var timesBeside: Bool
    var safeTop: CGFloat
    var foldedHeight: CGFloat
    var fullNeeds: CGFloat
    var besideNeeds: CGFloat

    /// The header's place: the app's own, 14 points down, 6 above the cards.
    static let headerTop: CGFloat = 14
    static let headerBelow: CGFloat = 6
    static let headerHeight: CGFloat = 44
    static let transport: CGFloat = 48
    static let volume: CGFloat = 24
    static let seek: CGFloat = 24
    static let button: CGFloat = 50
    static let folded: CGFloat = 48
    /// Under Continue, the card's inset of room.
    static let afterActions: CGFloat = 24

    var inner: CGFloat { width - 2 * (margin + inset) }
    var full: Bool { arrangement == .full }
    /// The card's corners, concentric with the artwork's, whose corners
    /// grow with it (7.5% of its width).
    var radius: CGFloat { coverRadius + inset }
    var coverRadius: CGFloat { max((art * 0.075).rounded(), 10) }
    /// The folded card is the player, folded: the same ground, its contents
    /// at the player's inset, and corners near the player's, never a capsule.
    var foldedRadius: CGFloat { min(radius, (foldedHeight * 0.42).rounded()) }
    let foldedCoverRadius: CGFloat = 12
    let foldedVertical: CGFloat = 14
    var spare: CGFloat { viewport - (full ? fullNeeds : besideNeeds) }
    /// The transport's row, taller as the spaces open: 48 to 56.
    var transportRow: CGFloat { (Self.transport + 8 * open).rounded() }

    func gap(_ gap: ContainedGap) -> CGFloat {
        (gap.least + (gap.most - gap.least) * open).rounded()
    }

    /// Under a full-width artwork the scrubber, the controls, the volume
    /// and Continue sit a little closer (21 December 2026). Which layout
    /// Automatic chooses is unchanged.
    static let fullControlsTrim: CGFloat = 3
    func controlsGap(_ gap: ContainedGap) -> CGFloat {
        self.gap(gap) - (full ? Self.fullControlsTrim : 0)
    }

    /// Whether Automatic gives this screen the full-width artwork whatever
    /// the sums say: as wide as an iPhone 15 (393 points) or wider, with
    /// text no larger than Extra Large. Past that the last card goes under
    /// the screen's edge on an iPhone 15 Pro, so the fit decides.
    static func roomyForLarge(width: CGFloat, typeSize: DynamicTypeSize) -> Bool {
        width >= 393 && typeSize <= .xLarge
    }

    @MainActor init(screen: GeometryProxy, typeSize: DynamicTypeSize, choice: ArtworkLayout) {
        let safe = screen.safeAreaInsets
        width = min(screen.size.width, typeSize.isAccessibilitySize ? HomeView.widestColumnLargeText : HomeView.widestColumn)
        margin = (width * 0.072).rounded()
        safeTop = safe.top
        viewport = screen.size.height + safe.bottom
        // On a Face ID iPhone the last card rests just above the Home
        // indicator, as the system's floating bars do; with a Home button,
        // 12 points up.
        foot = safe.bottom > 0 ? max(safe.bottom - 14, 16) : 12
        stacked = typeSize.isAccessibilitySize
        // At the accessibility sizes the times go under the line.
        timesBeside = !stacked
        let lines = ContainedLines(typeSize)
        let inner = width - 2 * (margin + inset)

        // Everything but the artwork and the song's words, at the least spaces.
        let seek = timesBeside ? Self.seek : Self.seek + 2 + lines.caption
        let controls = ContainedGap.wordsSeek.least + seek + ContainedGap.seekTransport.least + Self.transport
            + ContainedGap.transportVolume.least + Self.volume
        let actions = ContainedGap.actions.least + Self.button + Self.afterActions
        let card = ContainedGap.cardTop.least + lines.status + ContainedGap.statusArt.least + controls + actions
        let folded = max(Self.folded, lines.foldedWords) + 2 * 14
        foldedHeight = folded
        let around = Self.headerTop + Self.headerHeight + Self.headerBelow + ContainedGap.header.least
            + ContainedGap.between.least + folded + foot
        // Under a full-width artwork: the title and, under it, the artist
        // and album on up to two lines; or a title on two and the artist
        // and album on one.
        let wordsFull = max(lines.titleFull + 2 * lines.artist, 2 * lines.titleFull + lines.artist) + 2
        let seekFull = ContainedGap.wordsSeekFull.least - ContainedGap.wordsSeek.least
        fullNeeds = (around + card + seekFull + inner + ContainedGap.artWords.least + wordsFull).rounded(.up)
        let wordsBeside = 2 * lines.title + 2 * lines.artist + 3
        let baseArt = stacked ? min(inner, 200) : min(max((inner * 0.46).rounded(), 112), 164)
        let baseNeeds = around + card + (stacked ? baseArt + 16 + wordsBeside : max(baseArt, wordsBeside))
        // Beside the song, a screen with height to spare gives some of it
        // to the artwork, up to about half the card's width; then 15% less,
        // the width going to the words.
        var besideArt = stacked ? baseArt
            : min(baseArt + max(0, (viewport - baseNeeds - 80) * 0.25).rounded(), (inner * 0.52).rounded())
        if !stacked { besideArt = max((besideArt * 0.85).rounded(), wordsBeside.rounded(.up)) }
        // A few points short (an iPhone SE): the artwork gives them up before
        // the screen scrolls, down to the height of the words beside it.
        let over = (around + card + max(besideArt, wordsBeside) - viewport).rounded(.up)
        if !stacked, over > 0 { besideArt = max(besideArt - over, min(besideArt, max(wordsBeside, 96).rounded(.up))) }
        besideNeeds = (around + card + (stacked ? besideArt + 16 + wordsBeside : max(besideArt, wordsBeside))).rounded(.up)

        arrangement = switch choice {
        case .large: .full
        case .compact: .beside
        // An iPhone 15's width and up, at text up to Extra Large, has the
        // full-width artwork (22 December 2026): it fits on the screen,
        // though the sums above count a little more than it takes.
        // Otherwise Automatic wants 24 points to spare, so it never picks
        // the tightest full-width screen; Large still can, and scrolls.
        case .automatic: !stacked && (Self.roomyForLarge(width: width, typeSize: typeSize) || fullNeeds + 24 <= viewport)
            ? .full : .beside
        }
        art = arrangement == .full ? inner : besideArt
        let range = ContainedGap.all.map { $0.most - $0.least }.reduce(0, +) + 8
        let spare = viewport - (arrangement == .full ? fullNeeds : besideNeeds)
        open = min(max(spare / max(range, 1), 0), 1)
    }
}

/// The least and most a space can be.
private struct ContainedGap: Equatable {
    var least: CGFloat, most: CGFloat
    init(_ least: CGFloat, _ most: CGFloat) { (self.least, self.most) = (least, most) }

    /// Under the header.
    static let header = ContainedGap(6, 10)
    static let cardTop = ContainedGap(16, 20)
    static let statusArt = ContainedGap(12, 14)
    /// The title and the artist and album are one group, with room of its
    /// own above and below: 5 points more each side than E.3 shipped with
    /// (21 December 2026, from use on the iPhone). The space
    /// inside the group is unchanged.
    static let artWords = ContainedGap(19, 22)
    /// The song to its scrubber.
    static let wordsSeek = ContainedGap(18, 27)
    /// Under a full-width artwork the words take only their own height, so
    /// the scrubber comes a little closer.
    static let wordsSeekFull = ContainedGap(13, 16)
    static let seekTransport = ContainedGap(10, 20)
    static let transportVolume = ContainedGap(10, 20)
    /// What's playing to what you can do with it.
    static let actions = ContainedGap(20, 28)
    static let between = ContainedGap(12, 12)

    static let all = [header, cardTop, statusArt, artWords, wordsSeek, seekTransport, transportVolume, actions]
}

/// Line heights at the text size chosen, as the views below draw them.
@MainActor private struct ContainedLines {
    let status, title, titleFull, artist, caption, foldedWords: CGFloat

    init(_ size: DynamicTypeSize) {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        func line(_ style: UIFont.TextStyle) -> CGFloat { UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).lineHeight.rounded(.up) }
        status = line(.footnote)
        // Two levels: the title at Title 3 beside the artwork (Headline
        // under a full-width one), the artist and album at Body.
        title = line(.title3)
        titleFull = line(.headline)
        artist = line(.body)
        caption = line(.caption1)
        foldedWords = line(.footnote) + line(.subheadline) + line(.footnote) + 2
    }
}

// MARK: - The screen's parts

private enum ContainedRole: LayoutValueKey {
    static let defaultValue = Kind.header
    enum Kind { case header, above, card, below }
}

private enum ContainedOrder: LayoutValueKey {
    static let defaultValue = 0
}

/// The header in the app's own place, then any banners, the two cards in
/// their fixed order, and anything else under them. Each card's height is
/// its own, as open as it is, so while one opens and the other folds the
/// space between them holds and nothing below them jumps. When it doesn't
/// all fit (Large on a standard iPhone, the largest text, a long warning)
/// the screen scrolls.
private struct ContainedScreen: Layout {
    var fit: ContainedFit
    /// How open the second card is. The cards size themselves; this keeps
    /// the screen laid out afresh on every frame of the change.
    var second: CGFloat = 0

    var animatableData: CGFloat {
        get { second }
        set { second = newValue }
    }

    private func frames(_ subviews: Subviews, width: CGFloat) -> (ys: [CGFloat], heights: [CGFloat], height: CGFloat) {
        let heights = subviews.map { $0.sizeThatFits(.init(width: width, height: nil)).height }
        var ys = Array(repeating: CGFloat(0), count: subviews.count)
        var y: CGFloat = 0
        for (index, subview) in subviews.enumerated() where subview[ContainedRole.self] == .header {
            ys[index] = ContainedFit.headerTop
            y = ContainedFit.headerTop + heights[index] + ContainedFit.headerBelow + fit.gap(.header)
        }
        let between = fit.gap(.between)
        for (index, subview) in subviews.enumerated() where subview[ContainedRole.self] == .above {
            ys[index] = y
            y += heights[index] + between
        }
        let cards = subviews.indices.filter { subviews[$0][ContainedRole.self] == .card }
        for index in cards.sorted(by: { subviews[$0][ContainedOrder.self] < subviews[$1][ContainedOrder.self] }) {
            ys[index] = y
            y += heights[index] + between
        }
        for (index, subview) in subviews.enumerated() where subview[ContainedRole.self] == .below {
            ys[index] = y
            y += heights[index] + between
        }
        let bottom = y - between
        return (ys, heights, max(fit.viewport - fit.safeTop, bottom + fit.foot))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? fit.width - 2 * fit.margin
        return CGSize(width: width, height: frames(subviews, width: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let parts = frames(subviews, width: bounds.width)
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + parts.ys[index]), anchor: .topLeading,
                          proposal: .init(width: bounds.width, height: parts.heights[index]))
        }
    }
}

/// "Second Chair" and the Settings capsule, as Home's header has them, a
/// little smaller (27 points), the same in both artwork layouts.
struct ContainedTitleRow: View {
    let connection: ConnectionState
    let isDemo: Bool
    let openSettings: () -> Void
    @ScaledMetric(relativeTo: .title2) private var titleSize: CGFloat = 27

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("Second Chair")
                .font(.system(size: min(titleSize, 34), weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            StatusSettingsCapsule(connection: connection, isDemo: isDemo, besideTitle: true, action: openSettings)
                .fixedSize()
        }
        .frame(minHeight: ContainedFit.headerHeight)
    }
}

/// The card's ground: a little lighter than the artwork's colour behind
/// it, no edge, no shine. The open and folded cards share it.
private struct CardGround: View {
    let shape: CardShape
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        shape.fill(ground)
    }

    private var ground: Color {
        if colorScheme == .light { return Color.black.opacity(contrast == .increased ? 0.1 : 0.05) }
        return Color.white.opacity(contrast == .increased ? 0.16 : 0.085)
    }
}

/// A card that doesn't open or fold, on the same ground.
private struct StillCard: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = CardShape(openness: 1, folded: radius, open: radius)
        content
            .background { CardGround(shape: shape) }
            .clipShape(shape)
    }
}

/// The card's outline: its corners go from the folded card's to the
/// player's as it opens.
private struct CardShape: Shape {
    var openness: CGFloat
    let folded: CGFloat
    let open: CGFloat

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let openness = ContainedMotion.paced(self.openness)
        let radius = ContainedMotion.mix(folded, open, openness)
        return RoundedRectangle(cornerRadius: min(radius, rect.height / 2), style: .continuous).path(in: rect)
    }
}

/// The artwork's outline: its corners grow with it.
private struct CoverShape: Shape, InsettableShape {
    var openness: CGFloat
    let folded: CGFloat
    let open: CGFloat
    var inset: CGFloat = 0

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let openness = ContainedMotion.paced(self.openness)
        let radius = max(ContainedMotion.mix(folded, open, ContainedMotion.cover(openness)) - inset, 0)
        return RoundedRectangle(cornerRadius: radius).path(in: rect.insetBy(dx: inset, dy: inset))
    }

    func inset(by amount: CGFloat) -> CoverShape {
        var shape = self
        shape.inset += amount
        return shape
    }
}

private extension AnyTransition {
    /// The old words go before the new ones come, so two are never read at once.
    static var words: AnyTransition { .giveWay }
}

extension ContainedMotion {
    // The arithmetic is StandByKit's, where it's tested.
    static let room = PlayerExpansion.room
    static func mix(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { PlayerExpansion.mix(a, b, t) }
    static func mix(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect { PlayerExpansion.mix(a, b, t) }
    static func step(_ value: CGFloat, from: CGFloat, to: CGFloat) -> CGFloat { PlayerExpansion.step(value, from: from, to: to) }
    static func cover(_ openness: CGFloat) -> CGFloat { PlayerExpansion.cover(openness) }
    /// Every part reads the card's openness through this one curve (see `PlayerExpansion.paced`).
    static func paced(_ openness: CGFloat) -> CGFloat { PlayerExpansion.paced(openness) }
}

// MARK: - A session

/// One device's session, as open as it is: a player, a folded row, or on
/// its way between. Both forms are always in the card, from its top left,
/// and the card is as tall as it is open; its one artwork moves between
/// the two places the forms keep for it. Nothing is added or taken away
/// as it moves, so nothing can arrive out of place.
private struct ContainedCard: View {
    @Environment(\.containedFit) private var fit
    let session: ContainedSession
    /// 0 folded, 1 open, and every value between while it moves.
    let openness: CGFloat
    /// The card the motion is heading for (or the only one).
    let isTarget: Bool
    /// The first of two: its folded row opens downwards.
    let upper: Bool
    /// Under Reduce Motion: the words and controls, just after the change.
    var hushed = false
    let open: () -> Void
    /// Where each form keeps the artwork, measured in the card. The
    /// player's by the artwork's size: when the layout changes, the old
    /// layout's place can report after the new one's, and mustn't win
    /// (22 December 2026, Large to Compact on an iPhone 15 Pro).
    @State private var playerCovers: [CGFloat: CGRect] = [:]
    @State private var foldedCover: CGRect?
    @State private var heights = CardHeights()

    var body: some View {
        let fit = fit!
        let track = CoverTrack(folded: foldedCover ?? CGRect(x: fit.inset, y: (fit.foldedHeight - 48) / 2, width: 48, height: 48),
                               player: playerCovers[fit.art] ?? CGRect(x: fit.inset, y: 50, width: fit.art, height: fit.art))
        CardLayout(openness: openness, track: track) {
            CardGround(shape: CardShape(openness: openness, folded: fit.foldedRadius, open: fit.radius))
                .contentShape(CardShape(openness: openness, folded: fit.foldedRadius, open: fit.radius))
                // A tap anywhere the card has nothing live opens it, even
                // mid-way: the controls of a card not yet open take none.
                .onTapGesture(perform: open)
                .accessibilityHidden(true)
                .layoutValue(key: CardPart.self, value: .ground)
            ContainedPlayer(session: session, openness: openness, covers: $playerCovers)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if Measured.moved(heights.player, $0) { heights.player = $0 } }
                .modifier(FormShows(openness: openness, form: .player, isTarget: isTarget))
                .opacity(hushed ? 0 : 1)
                .layoutValue(key: CardPart.self, value: .player)
            FoldedSession(session: session, openness: openness, chevron: upper ? "chevron.down" : "chevron.up",
                          cover: $foldedCover, open: open)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if Measured.moved(heights.folded, $0) { heights.folded = $0 } }
                .modifier(FormShows(openness: openness, form: .folded, isTarget: isTarget))
                .opacity(hushed ? 0 : 1)
                .layoutValue(key: CardPart.self, value: .folded)
            CardCover(session: session, openness: openness, isTarget: isTarget)
                .layoutValue(key: CardPart.self, value: .cover)
        }
        .coordinateSpace(.named(CardSpace.name))
        .environment(\.cardHeights, heights)
        .environment(\.coverTrack, track)
        .clipShape(CardShape(openness: openness, folded: fit.foldedRadius, open: fit.radius))
    }
}

private enum CardSpace {
    static let name = "containedCard"
}

private enum CardPart: LayoutValueKey {
    static let defaultValue = Kind.player
    enum Kind { case ground, player, folded, cover }
}

/// The card: as tall as it is open, between its folded row's height and
/// its player's. Both forms sit at its top left at their own heights, cut
/// off by its edge; the artwork goes between the two places the forms
/// keep for it, as open as the card is. Openness is the only thing that
/// animates, so every part is always where the same value puts it.
private struct CardLayout: Layout {
    var openness: CGFloat
    let track: CoverTrack

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    private func heights(_ subviews: Subviews, width: CGFloat?) -> (player: CGFloat, folded: CGFloat) {
        var player: CGFloat = 0, folded: CGFloat = 0
        for subview in subviews {
            switch subview[CardPart.self] {
            case .player: player = subview.sizeThatFits(.init(width: width, height: nil)).height
            case .folded: folded = subview.sizeThatFits(.init(width: width, height: nil)).height
            default: break
            }
        }
        return (player, folded)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let openness = ContainedMotion.paced(self.openness)
        let size = heights(subviews, width: proposal.width)
        return CGSize(width: proposal.width ?? 0, height: ContainedMotion.mix(size.folded, size.player, openness))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let openness = ContainedMotion.paced(self.openness)
        let size = heights(subviews, width: bounds.width)
        for subview in subviews {
            switch subview[CardPart.self] {
            case .ground:
                subview.place(at: bounds.origin, anchor: .topLeading, proposal: .init(bounds.size))
            case .player:
                subview.place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: bounds.width, height: size.player))
            case .folded:
                subview.place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: bounds.width, height: size.folded))
            case .cover:
                let frame = track.at(openness)
                subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                              proposal: .init(frame.size))
            }
        }
    }
}

/// What of a form shows, and whether it takes a tap or VoiceOver, by how
/// open its card is. Only a form that's fully showing, in the card the
/// motion is heading for, is live: nothing passing under the finger
/// mid-way can play, pause or hand anything over.
private struct FormShows: ViewModifier, Animatable {
    enum Form { case player, folded }

    var openness: CGFloat
    let form: Form
    let isTarget: Bool

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func body(content: Content) -> some View {
        let openness = ContainedMotion.paced(self.openness)
        let live = form == .player ? PlayerExpansion.playerLive(isTarget: isTarget, openness: openness)
            : PlayerExpansion.foldedLive(isTarget: isTarget, openness: openness)
        content
            // Each form's parts show by themselves (`PartShows`, `RowShows`).
            .allowsHitTesting(live)
            .accessibilityHidden(!live)
    }
}

/// The folded row's height and the player's, as measured in the card.
struct CardHeights: Equatable {
    var folded: CGFloat = 0
    var player: CGFloat = 0
}

extension EnvironmentValues {
    @Entry fileprivate var cardHeights = CardHeights()
}

/// Where a card's artwork is: between the place its folded row keeps for
/// it and the place its player does, as far as the card is open. The card
/// grows on the same line, so the artwork never leaves it or lags it.
struct CoverTrack: Equatable {
    var folded: CGRect
    var player: CGRect

    func at(_ openness: CGFloat) -> CGRect { ContainedMotion.mix(folded, player, ContainedMotion.cover(openness)) }
}

extension EnvironmentValues {
    @Entry fileprivate var coverTrack = CoverTrack(folded: .zero, player: .zero)
    /// Where the block that rides with the artwork rests, in the card, and
    /// how it rides: under the artwork, or beside it.
    @Entry fileprivate var ride = Ride(top: 0, way: .under)
}

/// A block of the player that moves with the artwork, so the song and the
/// controls stay with their cover as it grows or shrinks.
fileprivate struct Ride: Equatable {
    enum Way { case under, beside }
    /// The block's top, at rest, in the card.
    var top: CGFloat
    var way: Way

    /// How far the block is from its resting place.
    func offset(_ track: CoverTrack, _ openness: CGFloat) -> CGSize {
        let now = track.at(openness)
        switch way {
        case .under: return CGSize(width: 0, height: now.maxY - track.player.maxY)
        case .beside: return CGSize(width: now.maxX - track.player.maxX, height: now.midY - track.player.midY)
        }
    }
}

/// What's measured in a card as the cards move picks up a pixel's worth
/// of rounding from frame to frame. Only a real change (more than that) is
/// taken, so the motion never redraws the cards for nothing.
private enum Measured {
    static func moved(_ old: CGFloat, _ new: CGFloat) -> Bool { !old.isFinite || abs(old - new) > 0.75 }
    static func moved(_ old: CGRect?, _ new: CGRect) -> Bool {
        guard let old else { return true }
        return moved(old.minX, new.minX) || moved(old.minY, new.minY) || moved(old.width, new.width) || moved(old.height, new.height)
    }
}

private enum RideSpace {
    static let name = "containedRide"
}

/// Moves a block of the player with the artwork (`Ride`). Its parts measure
/// themselves in the block, so the move never feeds back into them.
private struct Rides: ViewModifier, Animatable {
    var openness: CGFloat
    let ride: Ride
    @Environment(\.coverTrack) private var track

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func body(content: Content) -> some View {
        let openness = ContainedMotion.paced(self.openness)
        content
            .coordinateSpace(.named(RideSpace.name))
            .environment(\.ride, ride)
            .offset(ride.offset(track, openness))
    }
}

/// A part of the player, showing only once its card holds all of it, as
/// the card is now and the part has moved with the artwork: so nothing is
/// ever drawn cut off by the card. Parts can also wait for the card to be
/// some way open (`from`, `to`), to come in after one another.
private struct PartShows: ViewModifier, Animatable {
    var openness: CGFloat
    var from: CGFloat = 0
    var to: CGFloat = 0
    /// Room at the part's foot that needn't be in the card for it to show.
    var trim: CGFloat = 0
    @Environment(\.cardHeights) private var heights
    @Environment(\.coverTrack) private var track
    @Environment(\.ride) private var ride
    /// The part's foot, in the block it rides in.
    @State private var foot: CGFloat = .infinity

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func body(content: Content) -> some View {
        let openness = ContainedMotion.paced(self.openness)
        let height = ContainedMotion.mix(heights.folded, heights.player, openness)
        let shown = PlayerExpansion.part(cardHeight: height, foot: ride.top + foot, rise: ride.offset(track, openness).height,
                                         openness: openness, playerHeight: heights.player, from: from, to: to, trim: trim)
        return content
            .opacity(shown)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(RideSpace.name)).maxY } action: { if Measured.moved(foot, $0) { foot = $0 } }
    }
}

/// The player's own words (the song): in once the folded row's have gone,
/// out before they come back, so the two are never read together.
private struct WordsShow: ViewModifier, Animatable {
    var openness: CGFloat
    @Environment(\.cardHeights) private var heights
    @Environment(\.coverTrack) private var track
    @Environment(\.ride) private var ride
    @State private var foot: CGFloat = .infinity

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func body(content: Content) -> some View {
        let openness = ContainedMotion.paced(self.openness)
        let height = ContainedMotion.mix(heights.folded, heights.player, openness)
        let held = PlayerExpansion.part(cardHeight: height, foot: ride.top + foot, rise: ride.offset(track, openness).height,
                                        openness: openness, playerHeight: heights.player)
        let shown = min(held, PlayerExpansion.playerWords(openness))
        return content
            .opacity(shown)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(RideSpace.name)).maxY } action: { if Measured.moved(foot, $0) { foot = $0 } }
    }
}

/// "Playing on Mac", over the player: showing only while the artwork is
/// clear of it.
private struct StatusShows: ViewModifier, Animatable {
    var openness: CGFloat
    @Environment(\.containedFit) private var fit
    @Environment(\.coverTrack) private var track
    @State private var foot: CGFloat = .infinity

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func body(content: Content) -> some View {
        let openness = ContainedMotion.paced(self.openness)
        let shown = PlayerExpansion.status(openness, clearOf: track.at(openness).minY, foot: foot, tallRow: fit?.stacked == true)
        return content
            .opacity(shown)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(CardSpace.name)).maxY } action: { if Measured.moved(foot, $0) { foot = $0 } }
    }
}

/// The folded row's words (who's playing, the song) beside the artwork,
/// moving with it: showing whenever there's room for them beside it at
/// their own width, so they're never cut short, and handing over to the
/// player's own words as the card opens.
private struct RowShows: ViewModifier, Animatable {
    var openness: CGFloat
    /// Whether this is the row's words, which move, or its chevron, which stays.
    var moves = true
    let spare: CGFloat
    @Environment(\.coverTrack) private var track

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func body(content: Content) -> some View {
        let openness = ContainedMotion.paced(self.openness)
        let now = track.at(openness)
        let gone = now.maxX - track.folded.maxX
        let shown = PlayerExpansion.rowWords(openness, spare: spare - gone)
        return content
            .opacity(shown)
            .offset(moves ? CGSize(width: gone, height: now.midY - track.folded.midY) : .zero)
    }
}

/// Where a form keeps the artwork: an empty square of its size, measured
/// in the card. The artwork itself is the card's (`CardCover`).
private struct CoverPlace: View {
    let size: CGFloat
    @Binding var frame: CGRect?

    var body: some View {
        Color.clear
            .frame(width: size, height: size)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(CardSpace.name)) } action: { if Measured.moved(frame, $0) { frame = $0 } }
            .accessibilityHidden(true)
    }
}

/// A session's one artwork, at whatever size its card has for it: in the
/// open player, a link to where the music plays from; folded, part of the
/// row that opens it. It's the same view throughout, links and all, so
/// it never fades out for another of itself.
private struct CardCover: View {
    @Environment(\.containedFit) private var fit
    let session: ContainedSession
    let openness: CGFloat
    let isTarget: Bool

    var body: some View {
        let shape = CoverShape(openness: openness, folded: fit!.foldedCoverRadius, open: fit!.coverRadius)
        LinkedArtwork(links: session.links, trackID: session.trackID) {
            HandoffArtwork {
                ZStack {
                    FillingArtwork(image: session.artwork)
                        .id(session.track.key)
                        .transition(.opacity.animation(.easeInOut(duration: 0.3)))
                }
                .clipShape(shape)
                .overlay { shape.strokeBorder(.separator, lineWidth: 0.5) }
            }
        }
        .opacity(isTarget && !session.live ? 0.85 : 1)
        // Only the open player's artwork is a link; folded, or on its way,
        // a tap on it is a tap on its card.
        .modifier(CoverLive(openness: openness, isTarget: isTarget))
        .accessibilityHidden(true)
    }
}

private struct CoverLive: ViewModifier, Animatable {
    var openness: CGFloat
    let isTarget: Bool

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    func body(content: Content) -> some View {
        let openness = ContainedMotion.paced(self.openness)
        content.allowsHitTesting(PlayerExpansion.playerLive(isTarget: isTarget, openness: openness))
    }
}

/// `Artwork`, filling whatever size it's given, so one artwork can grow
/// from the folded row's to the player's.
private struct FillingArtwork: View {
    let image: CGImage?

    var body: some View {
        if let image {
            Color.clear.overlay { Image(decorative: image, scale: 1).resizable().scaledToFill() }
        } else {
            Rectangle().fill(.quaternary)
                .overlay {
                    GeometryReader { geo in
                        Image(systemName: "music.note")
                            .font(.system(size: geo.size.width * 0.3))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
        }
    }
}

/// "Playing on Mac": the device and what it's doing, the first thing in its card.
private struct SessionStatus: View {
    let words: String
    let symbol: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).imageScale(.small)
            Text(words)
        }
        .eyebrow()
        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: The open player

private struct ContainedPlayer: View {
    @Environment(\.containedFit) private var fit
    @Environment(\.coverTrack) private var track
    let session: ContainedSession
    let openness: CGFloat
    @Binding var covers: [CGFloat: CGRect]
    /// Under the artwork beside the song, where the controls rest in the card.
    @State private var restTop: CGFloat = 0

    var body: some View {
        let fit = fit!
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                SessionStatus(words: session.status, symbol: session.statusSymbol)
                    .id(session.status)
                    .transition(.words)
                if session.showsMusicIcon {
                    Spacer(minLength: 0)
                    MusicIcon(action: session.openInMusic)
                }
            }
            .modifier(StatusShows(openness: openness))
            .padding(.top, fit.gap(.cardTop))
            if fit.full || fit.stacked {
                CoverPlace(size: fit.art, frame: $covers[fit.art]).padding(.top, fit.gap(.statusArt))
                // The song and everything under it move with the artwork.
                VStack(alignment: .leading, spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        SongWords(session: session, beside: !fit.full).id(session.track.key).transition(.words)
                    }
                    .modifier(WordsShow(openness: openness))
                    .padding(.top, fit.full ? fit.gap(.artWords) : 16)
                    PlayerRest(session: session, openness: openness)
                }
                .modifier(Rides(openness: openness, ride: Ride(top: track.player.maxY, way: .under)))
            } else {
                HStack(alignment: .center, spacing: 16) {
                    CoverPlace(size: fit.art, frame: $covers[fit.art])
                    ZStack(alignment: .leading) {
                        SongWords(session: session, beside: true).id(session.track.key).transition(.words)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(WordsShow(openness: openness))
                    // Beside the artwork, the song keeps to its middle.
                    .modifier(Rides(openness: openness, ride: Ride(top: 0, way: .beside)))
                }
                .padding(.top, fit.gap(.statusArt))
                Color.clear.frame(height: 0)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(CardSpace.name)).minY } action: { if Measured.moved(restTop, $0) { restTop = $0 } }
                PlayerRest(session: session, openness: openness)
                    .modifier(Rides(openness: openness, ride: Ride(top: restTop, way: .under)))
            }
        }
        .padding(.horizontal, fit.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// The title, then the artist and album together in a second, quieter
/// voice, each a link into Apple Music. Beside the artwork the artist and
/// album take a line each; under a full-width one they share a line, an en
/// dash between, that can take two. Only what the song has is shown, so no
/// dash is left with nothing beside it.
private struct SongWords: View {
    @Environment(\.containedFit) private var fit
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.songLinkSurface) private var surface
    let session: ContainedSession
    let beside: Bool

    var body: some View {
        let big = typeSize.isAccessibilitySize
        Group {
            if beside {
                VStack(alignment: .leading, spacing: 2) {
                    title(lines: big ? 4 : 2)
                    byline(lines: big ? 4 : 2)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    VStack(alignment: .leading, spacing: 1) {
                        title(lines: 1)
                        byline(lines: 2)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        title(lines: 2).frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                        byline(lines: 1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(session.live ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.primary.opacity(0.72)))
        // One element for VoiceOver, its links as actions, as Home's song has always been.
        .background {
            Color.clear
                .modifier(SongLinkAccessibility(links: session.links, trackID: session.trackID,
                                                spoken: SongLinkAccessibility.spoken([session.track.title, session.track.artist, session.track.album])))
                .accessibilitySortPriority(1)
        }
        .accessibilityElement(children: .contain)
    }

    private func title(lines: Int) -> some View {
        SongLink(links: session.links, trackID: session.trackID, target: .song) {
            Text(session.track.title)
                .font(beside ? .title3.weight(.semibold) : .headline)
                .lineLimit(lines)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: lines == 1, vertical: true)
        }
        .accessibilityHidden(true)
    }

    /// The artist and album: one run of words, each a link where it opens
    /// something for this song.
    @ViewBuilder private func byline(lines: Int) -> some View {
        let parts: [(SongLinkTarget, String)] = [(.artist, session.track.artist), (.album, session.track.album)]
            .filter { !$0.1.trimmingCharacters(in: .whitespaces).isEmpty }
        if !parts.isEmpty {
            let ink = Color.primary.opacity(session.live ? 0.7 : 0.5)
            Text(parts.enumerated().reduce(into: AttributedString()) { text, part in
                // Beside the artwork, the album on its own line, no dash.
                // Under it, a no-break space before the dash: a wrapped line
                // breaks after it, never before.
                if part.offset > 0 { text += AttributedString(beside ? "\n" : "\u{00A0}– ") }
                var words = AttributedString(part.element.1)
                if let trackID = session.trackID, session.links.offers(part.element.0, for: trackID) {
                    words.link = URL(string: "secondchair-songlink://\(part.element.0.rawValue)")
                }
                text += words
            })
            .font(.body)
            .foregroundStyle(ink)
            .tint(ink)
            .lineLimit(lines)
            .multilineTextAlignment(.leading)
            .frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
            .environment(\.openURL, OpenURLAction { url in
                guard let host = url.host(), let target = SongLinkTarget(rawValue: host), let trackID = session.trackID else { return .discarded }
                Task { await session.links.open(target, expecting: trackID, from: surface, with: openURL) }
                return .handled
            })
        }
    }
}

/// Everything under the song: the controls (or, for a Mac that can't be
/// reached, why), then Continue.
private struct PlayerRest: View {
    @Environment(\.containedFit) private var fit
    let session: ContainedSession
    let openness: CGFloat

    var body: some View {
        let fit = fit!
        VStack(alignment: .leading, spacing: 0) {
            if session.live, let attributes = session.attributes, let track = attributes.track {
                SeekBar(attributes: attributes, duration: track.duration, onSeek: session.seek, timesBeside: fit.timesBeside)
                    .foregroundStyle(Color.primary, Color.primary.opacity(0.68))
                    // After the song's words, before them going.
                    .modifier(PartShows(openness: openness, from: 0.6, to: 0.76))
                    .padding(.top, fit.full ? fit.gap(.wordsSeekFull) : fit.gap(.wordsSeek))
                FiveControls(session: session, isPlaying: attributes.isPlaying)
                    .modifier(PartShows(openness: openness, from: 0.8, to: 0.9))
                    .padding(.top, fit.controlsGap(.seekTransport))
                Group {
                    if let setVolume = session.setVolume {
                        if let level = attributes.volume { VolumeRow(level: level, onChange: setVolume) } else { Color.clear }
                    } else {
                        SystemVolumeRow()
                    }
                }
                .frame(height: ContainedFit.volume)
                .environment(\.containedVolume, true)
                .modifier(PartShows(openness: openness, from: 0.84, to: 0.93))
                .padding(.top, fit.controlsGap(.transportVolume))
            } else if let note = session.note {
                note.modifier(PartShows(openness: openness)).padding(.top, fit.full ? fit.gap(.wordsSeekFull) + 4 : fit.gap(.wordsSeek))
            }
            ActionsPlace(actions: session.actions, openness: openness)
                .environment(\.continueMusicAsIcon, true)
                // Once the button and a little room under it are in the card.
                .modifier(PartShows(openness: openness, from: 0.91, to: 0.98, trim: ContainedFit.afterActions + 12))
                .padding(.top, fit.controlsGap(.actions))
        }
    }
}

/// Continue, in the one card more open than not: one at a time, as its
/// questions and hand-overs are, and never two even mid-way. The card
/// without it keeps its height, as last measured, so the card doesn't
/// change size as Continue comes or goes.
private struct ActionsPlace: View, Animatable {
    let actions: AnyView
    var openness: CGFloat
    @State private var height: CGFloat = ContainedFit.button + ContainedFit.afterActions

    var animatableData: CGFloat {
        get { openness }
        set { openness = newValue }
    }

    var body: some View {
        let openness = ContainedMotion.paced(self.openness)
        if PlayerExpansion.holdsActions(openness) {
            actions.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        } else {
            Color.clear.frame(height: height)
        }
    }
}

/// Add to Library, previous, play or pause, next and the queue, in one row,
/// evenly spaced: play or pause on the card's centre, the two quieter glyphs
/// on its margins, previous and next midway. Each has its own touch area,
/// none overlapping: 44 points for the outer two, 52 for previous and next
/// and 56 for play, 44 high.
private struct FiveControls: View {
    @Environment(\.containedFit) private var fit
    let session: ContainedSession
    let isPlaying: Bool
    @ScaledMetric(relativeTo: .title3) private var libraryGlyph: CGFloat = LibraryButton.glyph

    var body: some View {
        let fit = fit!
        let width = fit.inner
        // The outer glyphs' centres 11 points in from the card's margins, so
        // their edges line up with the times and the volume's speakers.
        let outer = width / 2 - 11
        let sides: CGFloat = fit.full ? 28 : 26, middle: CGFloat = fit.full ? 40 : 36
        ZStack {
            library.offset(x: -outer)
            transport("backward.fill", "Previous", .previous, sides, width: 52).offset(x: -(outer / 2).rounded())
            transport(isPlaying ? "pause.fill" : "play.fill", isPlaying ? "Pause" : "Play", isPlaying ? .pause : .play, middle, width: 56)
            transport("forward.fill", "Next", .next, sides, width: 52).offset(x: (outer / 2).rounded())
            queue.offset(x: outer)
        }
        .frame(width: width, height: fit.transportRow)
        .accessibilityElement(children: .contain)
    }

    /// The app's own control and states: + then a checkmark that isn't a
    /// button, so a tap can't remove a song; dim when it can't add.
    @ViewBuilder private var library: some View {
        if let trackID = session.trackID {
            LibraryButton(state: session.songActions.libraryControl(for: trackID)) {
                Task { await session.songActions.addToLibrary(expecting: trackID) }
            }
            .padding(.trailing, 22 - min(libraryGlyph, 26) / 2)
            .opacity(0.78)
        } else {
            Color.clear.frame(width: 44, height: 44)
        }
    }

    /// Up Next opens the Mac's queue. This iPhone's can't be read by an
    /// app, so under its song the glyph is there but dim, as Add to Library
    /// is when it can't add.
    private var queue: some View {
        let available = session.showUpNext != nil
        return Button { session.showUpNext?() } label: {
            Image(systemName: "list.bullet")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Color.primary.opacity(available ? 0.72 : 0.24))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .accessibilityLabel("Up Next")
        .accessibilityValue(available ? "" : "Unavailable")
        .accessibilityHint(available ? "Shows your Mac’s queue." : "")
    }

    private func transport(_ symbol: String, _ label: String, _ kind: CommandKind, _ size: CGFloat, width: CGFloat) -> some View {
        Button { session.transport(kind) } label: {
            Image(systemName: symbol)
                .font(.system(size: size))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: width, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Open in Apple Music, as the system draws "open in another app": a quiet
/// glyph, no capsule, 44 points to the finger, its right edge on the card's
/// inner margin.
private struct MusicIcon: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up.forward.app")
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(Color.primary.opacity(0.62))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, -13)
        .padding(.trailing, -12)
        .accessibilityLabel("Open in Apple Music")
        .accessibilityHint("Opens this song in Apple Music.")
    }
}

// MARK: The folded session

/// The other session, folded: its artwork, the device and what it's doing,
/// the song and artist, and the chevron that says it opens. Opening it only
/// shows it.
private struct FoldedSession: View {
    @Environment(\.containedFit) private var fit
    @Environment(\.dynamicTypeSize) private var typeSize
    let session: ContainedSession
    let openness: CGFloat
    /// Which way it opens: down for the upper card, up for the lower.
    let chevron: String
    @Binding var cover: CGRect?
    let open: () -> Void
    @ScaledMetric(relativeTo: .subheadline) private var side: CGFloat = ContainedFit.folded
    /// The words' room in the row, and the width they'd take on one line:
    /// how far the artwork can grow beside them before they'd be cut short.
    @State private var room: CGFloat = 0
    @State private var natural: CGFloat = 0

    var body: some View {
        let fit = fit!
        let title = session.track.title
        let detail = session.sameSong ?? session.track.artist
        Button(action: open) {
            HStack(spacing: 12) {
                CoverPlace(size: min(side, 64), frame: $cover)
                rowWords(title: title, detail: detail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if Measured.moved(room, $0) { room = $0 } }
                    .background(alignment: .leading) {
                        // The same words on one line, unseen, for their width.
                        rowWords(title: title, detail: detail).fixedSize().hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if Measured.moved(natural, $0) { natural = $0 } }
                    }
                    .modifier(RowShows(openness: openness, spare: room - min(natural, room)))
                Image(systemName: chevron).font(.footnote.weight(.semibold)).markInk()
                    .modifier(RowShows(openness: openness, moves: false, spare: room - min(natural, room)))
            }
            .padding(.vertical, fit.foldedVertical)
            .padding(.horizontal, fit.inset)
            .frame(minHeight: ContainedFit.folded + 2 * fit.foldedVertical)
            .contentShape(.rect)
        }
        .buttonStyle(FoldedPress())
        // One element, the card itself: its words, and a tap that opens it.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([session.foldedStatus, title, detail].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default) { open() }
        .accessibilityHint(session.device == .mac ? "Shows your Mac’s player here. Nothing plays or pauses."
                                                  : "Shows this \(ThisDevice.name)’s player here. Nothing plays or pauses.")
    }
}

private extension FoldedSession {
    func rowWords(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            SessionStatus(words: session.foldedStatus, symbol: session.device.symbol)
            ZStack(alignment: .leading) {
                FoldedWords(session: session).id(title + detail).transition(.words)
            }
        }
    }
}

/// The folded row's song: its title, then the artist (or where the song
/// stands, when both devices have it).
private struct FoldedWords: View {
    let session: ContainedSession
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(session.track.title).font(.subheadline.weight(.semibold))
            Text(session.sameSong ?? session.track.artist).font(.footnote).foregroundStyle(Color.primary.opacity(0.7))
        }
        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
    }
}

/// Pressed, the folded card dims a little, as a row does.
private struct FoldedPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1).animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: The Mac away (21 December 2026)

/// What Home says of a Mac it can't reach, in two lines: the state, then
/// what happens or what to do. An asleep Mac is ordinary, so nothing here is
/// in a warning colour, and Reconnect is offered only where it can help.
struct MacAwayWords: Equatable {
    let title: String
    let detail: String?
    let canReconnect: Bool

    /// Nil while the Mac is connected: there's nothing to say.
    init?(_ connection: ConnectionState, isDemo: Bool = false) {
        if isDemo {
            (title, detail, canReconnect) = ("Demo Mac", "A simulated Mac, with invented music.", false)
            return
        }
        switch connection {
        case .connected:
            return nil
        case .macOffline(_, away: .asleep):
            (title, detail, canReconnect) = ("Mac asleep", "Second Chair will reconnect when your Mac wakes.", false)
        case .macOffline(_, away: .quit):
            (title, detail, canReconnect) = ("Mac unavailable", "Open Second Chair on your Mac.", true)
        case .macOffline:
            (title, detail, canReconnect) = ("Mac unavailable", "Wake your Mac and check Second Chair is open on it.", true)
        case .connecting:
            (title, detail, canReconnect) = ("Connecting…", nil, false)
        case .reconnecting:
            (title, detail, canReconnect) = ("Reconnecting…", nil, false)
        case .disconnected:
            (title, detail, canReconnect) = ("Not connected", "Check this \(ThisDevice.name) is online.", true)
        case .failed(let reason):
            (title, detail, canReconnect) = ("Can’t connect", reason, true)
        }
    }
}

/// In the Mac's open player, in place of its controls: why they're gone,
/// aligned with the song above it, in the player's own two inks. No icon
/// and no name: the card already says it's the Mac's.
struct MacAwayNote: View {
    let words: MacAwayWords
    let reconnect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(words.title)
                .font(.subheadline.weight(.semibold))
            if let detail = words.detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Color.primary.opacity(0.68))
            }
            if words.canReconnect {
                Button("Reconnect", action: reconnect)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.primary)
                    .padding(.top, 10)
                    .accessibilityHint("Tries to reach your Mac again.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// The Mac with no song to show: a card shaped as the folded player, its
/// first line the Mac and its state, as a folded card's is, then what to do.
struct ContainedMacStatus: View {
    @Environment(\.containedFit) private var fit
    let words: MacAwayWords
    let reconnect: () -> Void

    var body: some View {
        let fit = fit!
        VStack(alignment: .leading, spacing: 4) {
            SessionStatus(words: words.title, symbol: ListeningDevice.mac.symbol)
            if let detail = words.detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Color.primary.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if words.canReconnect {
                Button("Reconnect", action: reconnect)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(.primary)
                    .padding(.top, 8)
                    .accessibilityHint("Tries to reach your Mac again.")
            }
        }
        .padding(.vertical, fit.foldedVertical + 2)
        .padding(.horizontal, fit.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(StillCard(radius: fit.foldedRadius))
        .accessibilityElement(children: .contain)
    }
}

// MARK: Nothing playing

/// With no song anywhere: the empty artwork and what to do, in a card.
struct ContainedNothing: View {
    /// Whether a song on this iPhone would show too: only once Apple Music
    /// here can be read.
    let mentionsPhone: Bool

    var body: some View {
        HStack(spacing: 14) {
            Artwork(image: nil, size: 88, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 4) {
                Text(mentionsPhone ? "Nothing playing." : "Nothing playing on your Mac.")
                    .font(.title3.weight(.semibold))
                Text(mentionsPhone ? "Play something in Music on your Mac or this \(ThisDevice.name), and it’ll appear here."
                                   : "Play something in Music and it’ll appear here.")
                    .font(.subheadline)
                    .secondInk()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(StillCard(radius: 30))
        .accessibilityElement(children: .combine)
    }
}
