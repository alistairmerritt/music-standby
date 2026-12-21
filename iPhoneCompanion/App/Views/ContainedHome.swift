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
    /// Large when everything fits on the screen, Compact otherwise.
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
    /// Under Reduce Motion, the device whose card draws its cover in place.
    @Entry fileprivate var containedStill: ListeningDevice? = nil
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
    /// The Mac's session, then this iPhone's: the order never changes, so
    /// each card keeps itself as the two trade places.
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
    @Namespace private var space
    /// While two sessions trade places, taps wait: nothing lands on a
    /// control as it passes under the finger.
    @State private var settling = false
    /// The card open as drawn: it follows `open`, so however that changes
    /// (a tap, a hand-over, the other device taking the lead) the two cards
    /// trade places the same way.
    @State private var drawn: ListeningDevice?
    /// The card the last trade set out to open. Two changes close together
    /// (a tap, then the lead moving) mustn't leave the cards drawn for the
    /// first while `open` says the second, or a tap on the folded card
    /// would look like a tap on the open one and do nothing.
    @State private var heading: ListeningDevice?
    /// While two cards trade places, each keeps both its forms, so what
    /// arrives rides in with its card; once they've settled, only the form
    /// showing is kept.
    @State private var both = false
    /// The card folding, out of sight while the other rises past it into
    /// the top place; it comes back folded once that's clear.
    @State private var leaving: ListeningDevice?
    /// Under Reduce Motion: the two cards change places at once, and only
    /// what's in them comes in, quickly: the cards never move.
    @State private var hushed = false
    @AccessibilityFocusState private var spoken: ListeningDevice?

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
        .onChange(of: open, initial: true) { _, open in trade(to: open) }
    }

    /// The cards trade places: first each takes on both its forms, then, a
    /// moment later, the open one changes, animated, and once they've
    /// settled the forms not showing go.
    private func trade(to open: ListeningDevice?) {
        guard open != heading else { return }
        heading = open
        guard open != drawn || settling else { return }
        guard drawn != nil, open != nil else {
            (drawn, both, settling, leaving) = (open, false, false, nil)
            return
        }
        let before = drawn
        settling = true
        if reduceMotion {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { (drawn, both, hushed) = (open, false, true) }
            Task {
                await Task.yield()
                withAnimation(.easeOut(duration: 0.2)) { hushed = false }
                try? await Task.sleep(for: .seconds(0.22))
                guard heading == open else { return }
                settling = false
                if let open { spoken = open }
            }
            return
        }
        both = true
        // The one opening rises and grows as one thing, cover, edges and
        // all; the one folding fades at once and comes back folded under
        // it, so the two never cross with their words or covers showing.
        Task {
            await Task.yield()
            // A newer trade has started: it draws the cards.
            guard heading == open else { return }
            withAnimation(.easeOut(duration: 0.07)) { leaving = before == open ? nil : before }
            withAnimation(.smooth(duration: 0.5)) { drawn = open }
            try? await Task.sleep(for: .seconds(0.32))
            guard heading == open else { return }
            withAnimation(.easeOut(duration: 0.24)) { leaving = nil }
            try? await Task.sleep(for: .seconds(0.23))
            guard heading == open else { return }
            settling = false
            if let open { spoken = open }
            try? await Task.sleep(for: .seconds(0.2))
            if drawn == open { both = false }
        }
    }

    @ViewBuilder private func composition(_ fit: ContainedFit) -> some View {
        let devices = sessions.map(\.device)
        let open = drawn.flatMap { devices.contains($0) ? $0 : nil } ?? self.open
        ContainedScreen(fit: fit) {
            // VoiceOver reads it as it's seen: the header, the player open,
            // the folded one.
            header.layoutValue(key: ContainedRole.self, value: .header).accessibilitySortPriority(4)
            ForEach(above.indices, id: \.self) { index in
                above[index].layoutValue(key: ContainedRole.self, value: .above).accessibilitySortPriority(3)
            }
            if sessions.isEmpty {
                nothing.layoutValue(key: ContainedRole.self, value: .open)
            }
            ForEach(sessions, id: \.device) { session in
                let isOpen = session.device == open
                ContainedCard(session: session, isOpen: isOpen, space: space,
                              cover: "cover\(session.device.rawValue)", still: reduceMotion, both: both,
                              leaving: leaving == session.device, hushed: hushed) { opened(session.device) }
                    .layoutValue(key: ContainedRole.self, value: isOpen ? .open : .folded)
                    .zIndex(isOpen ? 1 : 0)
                    .accessibilitySortPriority(isOpen ? 2 : 1)
                    .accessibilityFocused($spoken, equals: session.device)
            }
            ForEach(below.indices, id: \.self) { index in
                below[index].layoutValue(key: ContainedRole.self, value: .below)
            }
        }
        .allowsHitTesting(!settling)
    }

    private func opened(_ device: ListeningDevice) {
        guard !settling, device != (drawn ?? open) else { return }
        onOpen(device)
    }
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

    @MainActor init(screen: GeometryProxy, typeSize: DynamicTypeSize, choice: ArtworkLayout) {
        let safe = screen.safeAreaInsets
        width = min(screen.size.width, HomeView.widestColumn)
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
        // Automatic wants 24 points to spare, so it never picks the
        // tightest full-width screen; Large still can, and scrolls.
        case .automatic: !stacked && fullNeeds + 24 <= viewport ? .full : .beside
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
    enum Kind { case header, above, open, folded, below }
}

/// The header in the app's own place, then any banners, the open player,
/// the folded one straight under it, and anything else under that. When it
/// doesn't all fit (Large on a standard iPhone, the largest text, a long
/// warning) the screen scrolls.
private struct ContainedScreen: Layout {
    var fit: ContainedFit

    private func frames(_ subviews: Subviews, width: CGFloat) -> (ys: [CGFloat], heights: [CGFloat], height: CGFloat) {
        let heights = subviews.map { $0.sizeThatFits(.init(width: width, height: nil)).height }
        var ys = Array(repeating: CGFloat(0), count: subviews.count)
        var y: CGFloat = 0
        for (index, subview) in subviews.enumerated() where subview[ContainedRole.self] == .header {
            ys[index] = ContainedFit.headerTop
            y = ContainedFit.headerTop + heights[index] + ContainedFit.headerBelow + fit.gap(.header)
        }
        let between = fit.gap(.between)
        for role in [ContainedRole.Kind.above, .open, .folded, .below] {
            for (index, subview) in subviews.enumerated() where subview[ContainedRole.self] == role {
                ys[index] = y
                y += heights[index] + between
            }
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
private struct CardGround: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(ground, in: .rect(cornerRadius: radius, style: .continuous))
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
    }

    private var ground: Color {
        if colorScheme == .light { return Color.black.opacity(contrast == .increased ? 0.1 : 0.05) }
        return Color.white.opacity(contrast == .increased ? 0.16 : 0.085)
    }
}

private extension AnyTransition {
    /// The old words go before the new ones come, so two are never read at once.
    static var words: AnyTransition { .giveWay }
}

// MARK: - A session

/// One device's session: open, as a player, or folded, as a row that opens
/// it. Both forms stay in the card while the cards trade places, and the
/// card takes the size of the one showing, so each card grows or shrinks as
/// one thing, and its one artwork travels between the two places kept for it.
private struct ContainedCard: View {
    @Environment(\.containedFit) private var fit
    let session: ContainedSession
    let isOpen: Bool
    let space: Namespace.ID
    /// The artwork's name, matched between its two places.
    let cover: String
    /// Reduce Motion: each form draws the artwork in its own place, so
    /// nothing travels.
    let still: Bool
    let both: Bool
    /// Out of sight while the other card passes.
    var leaving = false
    /// Under Reduce Motion: what's in the card, just after it's changed.
    var hushed = false
    let open: () -> Void

    var body: some View {
        let fit = fit!
        CardForms(isOpen: isOpen) {
            // Only the form showing is there for VoiceOver.
            if isOpen || both {
                ContainedPlayer(session: session, space: space, cover: cover, shown: isOpen).accessibilityHidden(!isOpen)
                    .layoutValue(key: CardForm.self, value: .player)
            }
            if !isOpen || both {
                FoldedSession(session: session, space: space, cover: cover, shown: !isOpen, open: open).accessibilityHidden(isOpen)
                    .layoutValue(key: CardForm.self, value: .folded)
            }
            if !still {
                CardCover(session: session, isOpen: isOpen)
                    .matchedGeometryEffect(id: cover, in: space, isSource: false)
                    .layoutValue(key: CardForm.self, value: .cover)
            }
        }
        .environment(\.containedStill, still ? session.device : nil)
        .opacity(hushed ? 0 : 1)
        .modifier(CardGround(radius: isOpen ? fit.radius : fit.foldedRadius))
        .opacity(leaving ? 0 : 1)
    }
}

private enum CardForm: LayoutValueKey {
    static let defaultValue = Kind.player
    enum Kind { case player, folded, cover }
}

/// The card: the size of the form showing, both forms from its top left,
/// the one not showing cut off by the card's edge.
private struct CardForms: Layout {
    var isOpen: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let form = subviews.first { $0[CardForm.self] == (isOpen ? .player : .folded) } ?? subviews.first
        let showing = form?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? showing.width, height: showing.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            // The artwork goes where its place is; its slot here is only nominal.
            let form = subview[CardForm.self] != .cover
            let height = form ? subview.sizeThatFits(.init(width: bounds.width, height: nil)).height : 0
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: form ? bounds.width : 0, height: height))
        }
    }
}

/// Where a form keeps the artwork: an empty square of its size. The form
/// showing has the place the artwork goes to.
private struct CoverPlace: View {
    let session: ContainedSession
    let name: String
    let space: Namespace.ID
    let size: CGFloat
    let shown: Bool
    var isOpenPlace = true
    @Environment(\.containedStill) private var still

    var body: some View {
        Color.clear
            .frame(width: size, height: size)
            .overlay { if still != nil, shown { CardCover(session: session, isOpen: isOpenPlace) } }
            .matchedGeometryEffect(id: name, in: space, isSource: shown)
            .accessibilityHidden(true)
    }
}

/// A session's one artwork, at whichever size its card has for it: in the
/// open player, a link to where the music plays from; folded, part of the
/// row that opens it. When both sessions have the same song, the folded one
/// shows its device instead of the same artwork twice.
private struct CardCover: View {
    @Environment(\.containedFit) private var fit
    let session: ContainedSession
    let isOpen: Bool

    var body: some View {
        let radius = isOpen ? fit!.coverRadius : fit!.foldedCoverRadius
        LinkedArtwork(links: isOpen ? session.links : nil, trackID: session.trackID) {
            HandoffArtwork {
                ZStack {
                    FillingArtwork(image: session.artwork)
                        .id(session.track.key)
                        .transition(.opacity.animation(.easeInOut(duration: 0.3)))
                }
                .clipShape(.rect(cornerRadius: radius))
                .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.separator, lineWidth: 0.5) }
            }
        }
        .opacity(isOpen && !session.live ? 0.85 : 1)
        // Folded, a tap on the artwork is a tap on the row it sits in.
        .allowsHitTesting(isOpen)
        .accessibilityHidden(true)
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

/// A form's words and controls: in once the card is nearly there, out at
/// once when it goes, so the two forms are never read together.
private struct Reveal: ViewModifier {
    let shown: Bool
    /// How long after the card starts moving the words come: the folded
    /// card's wait until it has landed, so they never pass under the player.
    var after: Double = 0.2

    func body(content: Content) -> some View {
        content
            .animation(shown ? .easeOut(duration: 0.22).delay(after) : .easeOut(duration: 0.1)) { $0.opacity(shown ? 1 : 0) }
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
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
    let session: ContainedSession
    let space: Namespace.ID
    let cover: String
    let shown: Bool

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
            .padding(.top, fit.gap(.cardTop))
            if fit.full {
                CoverPlace(session: session, name: cover, space: space, size: fit.art, shown: shown).padding(.top, fit.gap(.statusArt))
                ZStack(alignment: .topLeading) {
                    SongWords(session: session, beside: false).id(session.track.key).transition(.words)
                }
                .padding(.top, fit.gap(.artWords))
            } else {
                let layout = fit.stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                                         : AnyLayout(HStackLayout(alignment: .center, spacing: 16))
                layout {
                    CoverPlace(session: session, name: cover, space: space, size: fit.art, shown: shown)
                    ZStack(alignment: .leading) {
                        SongWords(session: session, beside: true).id(session.track.key).transition(.words)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.top, fit.gap(.statusArt))
            }
            PlayerRest(session: session, shown: shown)
        }
        .padding(.horizontal, fit.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(Reveal(shown: shown))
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
    let shown: Bool

    var body: some View {
        let fit = fit!
        VStack(alignment: .leading, spacing: 0) {
            if session.live, let attributes = session.attributes, let track = attributes.track {
                SeekBar(attributes: attributes, duration: track.duration, onSeek: session.seek, timesBeside: fit.timesBeside)
                    .foregroundStyle(Color.primary, Color.primary.opacity(0.68))
                    .padding(.top, fit.full ? fit.gap(.wordsSeekFull) : fit.gap(.wordsSeek))
                FiveControls(session: session, isPlaying: attributes.isPlaying).padding(.top, fit.controlsGap(.seekTransport))
                Group {
                    if let setVolume = session.setVolume {
                        if let level = attributes.volume { VolumeRow(level: level, onChange: setVolume) } else { Color.clear }
                    } else {
                        SystemVolumeRow()
                    }
                }
                .frame(height: ContainedFit.volume)
                .environment(\.containedVolume, true)
                .padding(.top, fit.controlsGap(.transportVolume))
            } else if let note = session.note {
                note.padding(.top, fit.full ? fit.gap(.wordsSeekFull) + 4 : fit.gap(.wordsSeek))
            }
            // Continue only in the player showing: one at a time, as its
            // questions and hand-overs are.
            Group {
                if shown {
                    session.actions
                } else {
                    Color.clear.frame(height: ContainedFit.button + ContainedFit.afterActions)
                }
            }
            .environment(\.continueMusicAsIcon, true)
            .padding(.top, fit.controlsGap(.actions))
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
    let space: Namespace.ID
    let cover: String
    let shown: Bool
    let open: () -> Void
    @ScaledMetric(relativeTo: .subheadline) private var side: CGFloat = ContainedFit.folded

    var body: some View {
        let fit = fit!
        let title = session.track.title
        let detail = session.sameSong ?? session.track.artist
        Button(action: open) {
            HStack(spacing: 12) {
                CoverPlace(session: session, name: cover, space: space, size: min(side, 64), shown: shown, isOpenPlace: false)
                VStack(alignment: .leading, spacing: 1) {
                    SessionStatus(words: session.foldedStatus, symbol: session.device.symbol)
                    ZStack(alignment: .leading) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(title).font(.subheadline.weight(.semibold))
                            Text(detail).font(.footnote).foregroundStyle(Color.primary.opacity(0.7))
                        }
                        .id(title + detail)
                        .transition(.words)
                    }
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(Reveal(shown: shown, after: 0.42))
                Image(systemName: "chevron.up").font(.footnote.weight(.semibold)).markInk()
                    .modifier(Reveal(shown: shown, after: 0.42))
            }
            .padding(.vertical, fit.foldedVertical)
            .padding(.horizontal, fit.inset)
            .frame(minHeight: ContainedFit.folded + 2 * fit.foldedVertical)
            .contentShape(.rect)
        }
        .buttonStyle(FoldedPress())
        .allowsHitTesting(shown)
        // One element, the card itself: its words, and a tap that opens it.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([session.foldedStatus, title, detail].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default) { open() }
        .accessibilityHidden(!shown)
        .accessibilityHint(session.device == .mac ? "Shows your Mac’s player here. Nothing plays or pauses."
                                                  : "Shows this \(ThisDevice.name)’s player here. Nothing plays or pauses.")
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
        .modifier(CardGround(radius: fit.foldedRadius))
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
        .modifier(CardGround(radius: 30))
        .accessibilityElement(children: .combine)
    }
}
