import os
import StandByKit
import SwiftUI

private let seekLog = Logger(subsystem: "com.alistairmerritt.MusicStandBy", category: "seekbar")

/// Where the Mac's song stands, for the panel's top label and its controls.
///
/// 14 December 2026 (adaptive listening): the iPhone's own states went.
/// While this iPhone's session leads, Home shows its song instead, and the
/// Mac's panel opens from a row below it, as it is: never greyed.
enum NowPlayingMode: Equatable {
    /// The Mac's state is live: the full remote.
    case live
    /// The Mac can't be reached: the last song, without controls.
    case lastKnown
}

/// The panel as a column of Home's wider layouts (14 December 2026): its
/// type a step or two larger than the portrait panel's, as the song is read
/// from further away.
struct WidePlayer: Equatable {
    enum Scale: Equatable {
        /// An iPhone on its side.
        case landscape
        /// An iPad, an open iPhone Duo, a large window.
        case expanded
    }

    var scale: Scale
    /// The volume row; left out on an iPhone on its side.
    var volume: Bool
    /// The Mac's Up Next line; on a short screen, a button in the label's row instead.
    var upNext: Bool
    /// An iPhone on its side, with the artwork beside the song: the song a
    /// little smaller to fit beside it.
    var besideArtwork = false

    var titleFont: Font { scale == .landscape ? .title.weight(.semibold) : .largeTitle.weight(.semibold) }
    var artistFont: Font { scale == .landscape ? .title2 : .title }
    var albumFont: Font { scale == .landscape ? .title3 : .title2 }
    var titleLines: Int { scale == .landscape ? 1 : 2 }
    var labelToTitle: CGFloat { scale == .landscape ? 0 : 6 }
    var songToControls: CGFloat { scale == .landscape ? 14 : 28 }
}

/// This iPhone's Apple Music, when the panel stands for it (14 December
/// 2026): its cover and where it plays, and Apple Music's own player behind
/// the controls.
struct PhonePanel {
    let artwork: CGImage?
    /// Above the title, as the Mac's: "Playing on iPhone" or "Paused on iPhone".
    let label: String
    let seek: (TimeInterval) -> Void
    let transport: (CommandKind) -> Void
}

/// The song and the remote, on Home. No card: the artwork gives it a shape
/// (21 November 2026 redesign).
///
/// 14 December 2026: one player for both devices. It's the Mac's unless
/// `phone` is given; then the same panel, controls and all, plays Apple
/// Music on this iPhone. What the iPhone can't do is left out: Up Next
/// (iOS doesn't let an app read Music's queue), and the volume is the
/// system's own slider.
struct NowPlayingPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.compactHome) private var compact
    @Environment(\.homeSpacing) private var homeSpacing
    let attributes: MacPlaybackAttributes?
    let mode: NowPlayingMode
    /// Add to Library, beside the song (7 December 2026; it was in the
    /// song's ••• menu); nil shows none.
    var songActions: SongActions? = nil
    /// The song's title, artist, album and artwork as links into Apple
    /// Music, for this panel's session (18 December 2026); nil, none.
    var links: SongLinks? = nil
    /// Opens the queue; nil leaves out the Up Next line.
    var showUpNext: (() -> Void)? = nil
    /// The Mac's card, while the Mac can't be reached: below the last song,
    /// where the controls were, so the song doesn't move (8 December 2026).
    var attentionCard: AnyView? = nil
    /// What the label above the title says while the Mac's session is live:
    /// "Playing on Mac" or "Paused on Mac" only from a current state.
    var liveWording: MacSessionWording = .unconfirmed
    /// With nothing anywhere, whether to say a song on this iPhone would show
    /// too: only once Apple Music here can be read.
    var emptyMentionsPhone = false
    /// Told of each tap on the transport, before it's sent: the Mac's sheet
    /// closes after its own Play, and only then (14 December 2026).
    var onTransport: ((CommandKind) -> Void)? = nil
    /// This iPhone's player, in place of the Mac's.
    var phone: PhonePanel? = nil
    /// Home's wider layouts (14 December 2026): the song and its controls
    /// as a column beside or below the artwork, which Home draws.
    var wide: WidePlayer? = nil
    /// On a wide layout, at the end of the label's row: Home's own buttons.
    var labelAccessory: AnyView? = nil
    /// An iPhone on its side: Home's row below the controls, spaced with
    /// the rest (Continue Listening's).
    var footer: AnyView? = nil
    /// An iPhone on its side: the song large, as StandBy's (alone, 36: two
    /// tenths down from 44, from review on an iPhone, 14 December 2026).
    @ScaledMetric(relativeTo: .largeTitle) private var standTitle: CGFloat = 36
    @ScaledMetric(relativeTo: .title2) private var standArtist: CGFloat = 26
    @ScaledMetric(relativeTo: .largeTitle) private var besideTitle: CGFloat = 33
    @ScaledMetric(relativeTo: .title2) private var besideArtist: CGFloat = 21
    /// The seek bar's height, its times included, so the volume can be
    /// spaced to match it (`controls`).
    @State private var seekBarHeight: CGFloat = 40
    /// On its side, how far below the screen's top the column starts.
    @State private var columnTop: CGFloat = 0

    var body: some View {
        if let wide, let attributes, let track = attributes.track {
            wideColumn(attributes: attributes, track: track, wide: wide)
        } else if let attributes, let track = attributes.track {
            VStack(alignment: .leading, spacing: spacing.songToControls) {
                header(track: track)
                switch mode {
                case .live:
                    controls(attributes: attributes, track: track)
                        .transition(.blurReplace)
                case .lastKnown:
                    if let attentionCard {
                        attentionCard.transition(.opacity)
                    }
                }
            }
        } else {
            emptyState
        }
    }

    /// Home's spacing, with its extra only while the controls show.
    private var spacing: HomeSpacing {
        switch mode {
        case .live: homeSpacing
        case .lastKnown: homeSpacing.plain
        }
    }

    /// Between the song's text and the +'s 44-point square: the glyph sits
    /// on the right margin and its square runs past it, so the text column
    /// keeps the width it had beside 120-point artwork.
    private var textToLibrary: CGFloat {
        let glyphFootprint = 22 + LibraryButton.glyph / 2
        return max(2, 4 + (44 - glyphFootprint) - (spacing.artwork - 120))
    }

    @ViewBuilder private func header(track: SessionTrack) -> some View {
        let stacked = typeSize.isAccessibilitySize
        HStack(alignment: stacked ? .top : .center, spacing: textToLibrary) {
            song(track: track)
            // Where Apple Music has its own song action, the star. Not for
            // the last song of a Mac that can't be reached.
            if let songActions, mode != .lastKnown {
                LibraryButton(state: songActions.libraryControl(for: track.id)) { [trackID = track.id] in
                    Task { await songActions.addToLibrary(expecting: trackID) }
                }
                .transition(.opacity)
            }
        }
    }

    /// Apple Music's order (7 December 2026): the position, the transport,
    /// the volume, then what plays next. A little tighter than Apple Music's
    /// spacing, and tighter still on a short screen, so Continue Listening
    /// stays in view on an iPhone SE.
    ///
    /// The transport sits midway between the seek bar and the volume, as in
    /// Apple Music (Alistair, 7 December 2026, from the first TestFlight
    /// build: the gap above the transport was 14 points more than the gap
    /// below, because the seek bar's times sit in it).
    ///
    /// 8 December 2026: wider gaps (`HomeSpacing`), with a little more on a
    /// tall screen.
    private func controls(attributes: MacPlaybackAttributes, track: SessionTrack, volume showsVolume: Bool = true,
                          upNext showsUpNextLine: Bool = true) -> some View {
        let transportGap = spacing.transportGap
        return VStack(spacing: 0) {
            seekBar(attributes: attributes, track: track)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { seekBarHeight = $0 }
            transport(attributes: attributes)
                .padding(.top, transportGap)
            if !showsVolume {
                // An iPhone on its side: the side buttons are the volume, and
                // the room goes to the song.
            } else if phone != nil {
                // The system's own volume, which an app may only offer, never set.
                SystemVolumeRow()
                    .padding(.top, max(0, seekBarHeight - 12 + transportGap - 16))
            } else if let volume = attributes.volume {
                VolumeRow(level: volume) { level in
                    Task { await model.setVolume(level) }
                }
                // As far below the transport's middle as the seek bar's line
                // is above it. That line sits 12 points into the bar's
                // 24-point strip, with the times below it; the volume's sits
                // 16 into its 32. Measured, so it holds at every text size.
                .padding(.top, max(0, seekBarHeight - 12 + transportGap - 16))
            }
            if let showUpNext, showsUpNextLine {
                // Clear of the volume's touch, which ends 6 points past its 32.
                // Without a volume, its share of the extra goes here.
                UpNextLine(action: showUpNext)
                    .padding(.top, spacing.volumeToUpNext + (attributes.volume == nil && phone == nil ? spacing.extra * 0.15 : 0))
            }
        }
    }

    private func song(track: SessionTrack) -> some View {
        SongBlock(artwork: cover, artworkSize: spacing.artwork, title: track.title, artist: track.artist,
                  album: track.album, label: label, labelOverhang: labelOverhang, quiet: mode == .lastKnown,
                  links: links, trackID: track.id)
    }

    // MARK: Wide layouts (14 December 2026)

    /// The label, the song in larger type for reading across a room, then
    /// the same controls as the column's. The artwork is Home's to place.
    @ViewBuilder
    private func wideColumn(attributes: MacPlaybackAttributes, track: SessionTrack, wide: WidePlayer) -> some View {
        if wide.scale == .landscape {
            centredColumn(attributes: attributes, track: track, wide: wide)
        } else {
            sideColumn(attributes: attributes, track: track, wide: wide)
        }
    }

    private func seekBar(attributes: MacPlaybackAttributes, track: SessionTrack) -> some View {
        SeekBar(attributes: attributes, duration: track.duration) { seconds in
            if let phone { return phone.seek(seconds) }
            Task { await model.seek(to: seconds) }
        }
    }

    private func transport(attributes: MacPlaybackAttributes, sideways: Bool = false) -> some View {
        TransportControls(isPlaying: attributes.isPlaying, compact: compact, sideways: sideways) { kind in
            if let phone { return phone.transport(kind) }
            onTransport?(kind)
            Task { await model.send(kind) }
        }
    }

    /// More shares of a column's spare height: SwiftUI shares it equally
    /// between its spacers.
    @ViewBuilder private static func shares(_ count: Int) -> some View {
        ForEach(0..<count, id: \.self) { _ in Spacer(minLength: 0) }
    }

    /// An iPhone on its side (14 December 2026, from review): the title and
    /// artist large and centred, as StandBy shows a song, with room around
    /// them; then the position and the transport. Beside the artwork, or
    /// alone with the artwork colouring the background (a setting). The
    /// spare height is shared out evenly, so Home must give the panel a
    /// height.
    private func centredColumn(attributes: MacPlaybackAttributes, track: SessionTrack, wide: WidePlayer) -> some View {
        // Evenly spaced (14 December 2026, from review): the scrubber, the
        // transport and Continue's row as far apart as the song is from the
        // top and from the scrubber, and the song centred between the
        // screen's top and the scrubber, a little above the column's
        // middle. As little as possible on its side: no "Playing on" words,
        // Settings or the other session, which are all upright; Full
        // Screen's arrows, when Home gives them, float in the corner.
        VStack(spacing: 0) {
            Spacer(minLength: 4)
            VStack(spacing: 6) {
                // Links into Apple Music, as upright (18 December 2026).
                SongLink(links: links, trackID: track.id, target: .song) {
                    Text(track.title)
                        .font(.system(size: wide.besideArtwork ? besideTitle : standTitle, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                SongLink(links: links, trackID: track.id, target: .artist) {
                    Text(track.artist)
                        .font(.system(size: wide.besideArtwork ? besideArtist : standArtist))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            // Clear of the arrows in the corner.
            .padding(.horizontal, labelAccessory == nil ? 24 : 56)
            .foregroundStyle(mode == .lastKnown ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .modifier(SongLinkAccessibility(links: links, trackID: track.id,
                                            spoken: SongLinkAccessibility.spoken([track.title, track.artist])))
            // Centred between the screen's top and the scrubber, then a
            // touch lower (14 December 2026, from review).
            .offset(y: 8 - columnTop / 2)
            Spacer(minLength: 4)
            switch mode {
            case .live:
                seekBar(attributes: attributes, track: track)
                    .frame(maxWidth: 560)
                    .transition(.blurReplace)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { seekBarHeight = $0 }
                Spacer(minLength: 4)
                // Midway between the bar itself and the row's buttons, as
                // seen: up by half of what's below the bar (its times; the
                // line ends 15.5 points down), less the row's 4 points of
                // touch area above its buttons (14 December 2026, from review).
                transport(attributes: attributes, sideways: true)
                    .frame(maxWidth: 560)
                    .offset(y: -max(0, seekBarHeight - 15.5 - 4) / 2)
                    .transition(.blurReplace)
            case .lastKnown:
                if let attentionCard {
                    attentionCard.frame(maxWidth: 560).transition(.opacity)
                }
            }
            if let footer {
                Spacer(minLength: 4)
                // The row's buttons are 36 to the eye in 44 to the finger:
                // down by the difference, so what's seen ends level with
                // the artwork's bottom.
                footer
                    .padding(.bottom, wide.besideArtwork ? -4 : 0)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let labelAccessory { labelAccessory.padding(.top, -4) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { columnTop = max(0, $0) }
    }

    private func sideColumn(attributes: MacPlaybackAttributes, track: SessionTrack, wide: WidePlayer) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                // The label gives way to the buttons beside it: it wraps,
                // as the column's does.
                if let wideLabel { wideLabel.layoutPriority(-1) }
                Spacer(minLength: 0)
                if let labelAccessory { labelAccessory }
            }
            .frame(minHeight: 44)
            // The buttons are 36 points to the eye in 44 to the finger: up
            // by the difference, so what's seen starts level with the
            // artwork's top.
            .padding(.top, -4)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    SongLink(links: links, trackID: track.id, target: .song) {
                        Text(track.title)
                            .font(wide.titleFont)
                            .lineLimit(wide.titleLines)
                            .minimumScaleFactor(0.85)
                    }
                    SongLink(links: links, trackID: track.id, target: .artist) {
                        Text(track.artist)
                            .font(wide.artistFont)
                            .lineLimit(1)
                    }
                    if !track.album.isEmpty {
                        SongLink(links: links, trackID: track.id, target: .album) {
                            Text(track.album)
                                .font(wide.albumFont)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .padding(.top, 2)
                    }
                }
                .foregroundStyle(mode == .lastKnown ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(SongLinkAccessibility(links: links, trackID: track.id,
                                                spoken: SongLinkAccessibility.spoken([track.title, track.artist, track.album])))
                if let songActions, mode != .lastKnown {
                    LibraryButton(state: songActions.libraryControl(for: track.id)) { [trackID = track.id] in
                        Task { await songActions.addToLibrary(expecting: trackID) }
                    }
                }
            }
            .padding(.top, wide.labelToTitle)
            switch mode {
            case .live:
                controls(attributes: attributes, track: track, volume: wide.volume, upNext: wide.upNext)
                    .padding(.top, wide.songToControls)
                    .transition(.blurReplace)
            case .lastKnown:
                if let attentionCard {
                    attentionCard
                        .padding(.top, wide.songToControls)
                        .transition(.opacity)
                }
            }
        }
    }

    /// The cover of the device the panel stands for: never the Mac's for
    /// this iPhone's song, even while its own is still being found.
    private var cover: CGImage? {
        if let phone { return phone.artwork }
        return model.artwork
    }

    /// How far the label above the title may run past the text column: over
    /// the +'s column, to the panel's edge. The + sits on the artwork's
    /// middle, below the label, so they don't meet (8 December 2026).
    private var labelOverhang: CGFloat {
        guard songActions != nil, mode != .lastKnown else { return 0 }
        // The +'s 44-point square, less the part past the right margin.
        return textToLibrary + 22 + LibraryButton.glyph / 2
    }

    /// Above the title, where the music is, in every state (8 December 2026,
    /// direction R of the playback-source review). The Mac's own session in
    /// plain words beside the Mac's symbol; a capsule when it's the last
    /// song of a Mac that can't be reached. The same height as every other
    /// session's words, so nothing moves (`SongBlock.sessionWords`).
    private var label: StatusCapsule? {
        if let phone {
            return StatusCapsule(symbol: ThisDevice.symbol, text: phone.label, style: .plain, heightOf: SongBlock.sessionWords)
        }
        return switch mode {
        case .live:
            StatusCapsule(symbol: "laptopcomputer", text: liveWording.text, style: .plain, heightOf: SongBlock.sessionWords)
        case .lastKnown: StatusCapsule(symbol: "clock", text: "Last played on Mac")
        }
    }

    /// The label on the wider layouts' top row, whose buttons set its
    /// height: it keeps none of its own for other words, so it sits on
    /// their middle.
    private var wideLabel: StatusCapsule? {
        guard var label else { return nil }
        label.heightOf = []
        return label
    }

    private var emptyState: some View {
        HStack(alignment: .center, spacing: 16) {
            Artwork(image: nil, size: spacing.artwork)
            VStack(alignment: .leading, spacing: 4) {
                // Either device's music shows here (14 December 2026).
                Text(emptyMentionsPhone ? "Nothing playing." : "Nothing playing on your Mac.")
                    .font(.title3.weight(.semibold))
                Text(emptyMentionsPhone ? "Play something in Music on your Mac or this \(ThisDevice.name), and it’ll appear here."
                                        : "Play something in Music and it’ll appear here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The words above the song's title, saying where the music is: in a
/// capsule, or plain at the capsule's height.
///
/// One line when it fits, which may run over the +'s column. When it
/// doesn't, a long song's name or a large text size, the words wrap onto
/// two lines, as the title does (four at accessibility sizes), and the
/// capsule keeps its corners and grows taller, never into an oval. Past
/// that, the song's name ends in an ellipsis, so a long one can't push the
/// player off the screen; VoiceOver reads it whole (8 December 2026).
struct StatusCapsule: View {
    enum Style { case capsule, plain }

    /// Words the label may show, with their symbol and style.
    struct Words: Hashable {
        let symbol: String
        let text: String
        let style: Style
    }

    let symbol: String
    let text: String
    var style: Style = .capsule
    /// Words this label changes to in place. It keeps the height of the
    /// tallest, each laid out as it would show, so a change of words never
    /// moves the song (9 December 2026).
    var heightOf: [Words] = []
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    /// A one-line capsule's half-height, or a little over: on one line the
    /// corners meet in a capsule, on more they stay a capsule's corners.
    @ScaledMetric(relativeTo: .caption) private var cornerRadius: CGFloat = 12

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(heightOf, id: \.self) { words in
                // At the width it would have: a capsule's is 16 points narrower.
                Label(words.text, systemImage: words.symbol)
                    .padding(.horizontal, Self.inset(words.style) - Self.inset(style))
                    .hidden()
                    .accessibilityHidden(true)
            }
            Label(text, systemImage: symbol)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(wordsStyle)
        .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Self.inset(style))
        .padding(.vertical, 3)
        .background(.fill.tertiary.opacity(style == .capsule ? 1 : 0),
                    in: .rect(cornerRadius: cornerRadius, style: .circular))
        .padding(.bottom, 2)
    }

    private static func inset(_ style: Style) -> CGFloat { style == .capsule ? 8 : 0 }

    /// The capsule's words are secondary, on its fill. Plain words have no
    /// fill behind them, so they're stronger: three-quarters of the primary
    /// colour (white over the artwork). Measured from the pixels, 9 to 11 : 1
    /// on every demo cover and at every size, where secondary was about
    /// 6 : 1 and Apple's accessibility audit flagged it. Still small, and
    /// quieter than the title (8 December 2026). With Increase Contrast on,
    /// the full primary colour, as secondary grows stronger then too.
    private var wordsStyle: AnyShapeStyle {
        guard style == .plain else { return AnyShapeStyle(.secondary) }
        return AnyShapeStyle(.primary.opacity(contrast == .increased ? 1 : 0.75))
    }
}

/// A song beside its artwork, with where it's playing above the title: the
/// Mac's on Home, and since 14 December 2026 this iPhone's, the same size in
/// the same place, so the music moving between them moves nothing else.
struct SongBlock: View {
    let artwork: CGImage?
    let artworkSize: CGFloat
    let title: String
    let artist: String
    let album: String
    let label: StatusCapsule?
    /// How far the label may run past the text column (the +'s column).
    var labelOverhang: CGFloat = 0
    /// The last song of a Mac that can't be reached: secondary text.
    var quiet = false
    /// The song's links into Apple Music (18 December 2026): the parts
    /// that open something are links; without them, all plain.
    var links: SongLinks? = nil
    var trackID: String? = nil
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The label above the title, as laid out.
    @State private var labelHeight: CGFloat = 24

    /// Every session's words above the title, at one height: the Mac's
    /// playing, paused or unconfirmed, and this iPhone's. At the larger
    /// accessibility sizes one may take two lines where another takes one,
    /// so the tallest sets it (9 December 2026).
    static var sessionWords: [StatusCapsule.Words] {
        MacSessionWording.allCases.map { StatusCapsule.Words(symbol: "laptopcomputer", text: $0.text, style: .plain) }
            + ["Playing on \(ThisDevice.name)", "Paused on \(ThisDevice.name)", "Last played on \(ThisDevice.name)"].map {
                StatusCapsule.Words(symbol: ThisDevice.symbol, text: $0, style: .plain)
            }
    }

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                             : AnyLayout(HStackLayout(alignment: .songMiddle, spacing: 16))
        let size = stacked ? 180 : artworkSize
        layout {
            HandoffArtwork {
                LinkedArtwork(links: links, trackID: trackID) {
                    Artwork(image: artwork, size: size)
                }
            }
            VStack(alignment: .leading, spacing: SongLabelPlacement.gap) {
                if let label {
                    label.transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
                        .padding(.trailing, -labelOverhang)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { labelHeight = $0 }
                }
                // Apple Music's player: the title and artist the same size,
                // the title semibold, set line on line. The album, which
                // Apple Music doesn't show, is a quieter third line
                // (measured against Apple Music, 7 December 2026).
                VStack(alignment: .leading, spacing: 0) {
                    SongLink(links: links, trackID: trackID, target: .song) {
                        Text(title)
                            .font(.title3.weight(.semibold))
                            .lineLimit(2)
                            // A title that nearly fits one line otherwise
                            // truncates at large text sizes instead of wrapping.
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    SongLink(links: links, trackID: trackID, target: .artist) {
                        Text(artist)
                            .font(.title3)
                            .lineLimit(1)
                    }
                    // Up to two lines in every state (8 December 2026): title 2,
                    // artist 1 and album 2 stay within the artwork's height.
                    if !album.isEmpty {
                        SongLink(links: links, trackID: trackID, target: .album) {
                            Text(album)
                                .font(.body)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.top, 3)
                    }
                }
                // The title, artist and album keep their middle on the
                // artwork's, with the label above them. The label never
                // starts above the artwork's top (9 December 2026): when
                // there isn't room, the text goes down instead.
                .alignmentGuide(.songMiddle) { block in
                    guard label != nil else { return block.height / 2 }
                    return SongLabelPlacement.textMiddle(textHeight: block.height, labelHeight: labelHeight, artwork: size)
                }
            }
            .foregroundStyle(quiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // One element, reading as it did when combined, with the links as actions.
        .modifier(SongLinkAccessibility(links: links, trackID: trackID,
                                        spoken: SongLinkAccessibility.spoken([label?.text, title, artist, album])))
    }
}

struct Artwork: View {
    let image: CGImage?
    let size: CGFloat
    /// Larger artwork, on the wider layouts, takes rounder corners.
    var cornerRadius: CGFloat = 10

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: size * 0.3))
                            .foregroundStyle(.secondary)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: cornerRadius))
        // A hairline, so dark artwork keeps its edge on a dark background.
        .overlay { RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.separator, lineWidth: 0.5) }
        .accessibilityHidden(true)
    }
}

/// The look both sliders share (7 December 2026): a capsule with no thumb,
/// filled to the value, which thickens and brightens while it's adjusted, as
/// Apple Music's do on iPhone.
struct ThumblessTrack: View {
    let fraction: Double
    let active: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                // As bright as Apple Music's over the darkened artwork.
                Capsule().fill(.primary.opacity(active ? 0.35 : 0.28))
                Capsule().fill(.primary.opacity(active ? 1 : 0.85))
                    .frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: active ? 12 : 7)
    }
}

/// The progress bar, draggable. While dragging it shows the finger's position;
/// when the drag ends the Mac is asked to seek there, and the bar stays where
/// the finger left it until the Mac's own state reaches that position. Then
/// it follows the Mac again.
///
/// The clock pauses during a drag.
///
/// 27 November 2026: no longer a `Slider`, which always draws a thumb. It is
/// a capsule with its own `DragGesture`, styled after Apple Music on iPhone.
/// The gesture's `onEnded` replaces the old 600 ms "values went quiet"
/// fallback, which was there because `Slider` on an iPhone (12 Nov 2026)
/// never reported the end of a drag.
///
/// 7 December 2026: on release the bar used to go back to the Mac's last
/// position, with the spring meant for its thickness. When the Mac's new
/// position arrived during that spring, the fill shot past it by the length
/// of the drag, often to the end of the bar, and sprang back. `dropped` holds
/// the position instead. Later that day: the times sit closer, in Apple
/// Music's weight, and the bar takes a touch 44 points tall.
struct SeekBar: View {
    let attributes: MacPlaybackAttributes
    let duration: TimeInterval
    let onSeek: (TimeInterval) -> Void
    @State private var dragging = false
    @State private var dragValue: TimeInterval = 0
    @State private var dragStart: TimeInterval = 0
    @State private var dropped: Dropped?
    @State private var now = Date()
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    /// Where the finger left the bar, while the Mac's seek is on its way.
    /// It stays still: the Mac's position starts from it when the seek
    /// lands, so running it on would step back when the Mac's state arrives.
    private struct Dropped {
        var seconds: TimeInterval
        var at: Date
        var trackID: String?

        /// The Mac counts as there once it's this close.
        static let closeEnough: TimeInterval = 2
        /// Show the Mac's own state after this long, there or not.
        static let patience: TimeInterval = 5
    }

    var body: some View {
        let elapsed = dragging ? dragValue : dropped?.seconds ?? attributes.elapsed(at: now)
        let range = max(duration, 1)
        VStack(spacing: 2) {
            // The drag is relative, as in Apple Music: it moves the position
            // from where it was, not to the finger.
            GeometryReader { geo in
                ThumblessTrack(fraction: elapsed / range, active: dragging)
                    .frame(maxHeight: .infinity)
                    // 44 points tall to the finger; 24 to the eye.
                    .contentShape(Rectangle().inset(by: -10))
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                guard duration > 0 else { return }
                                if !dragging {
                                    dragStart = elapsed
                                    dragValue = elapsed
                                    dragging = true
                                }
                                let delta = drag.translation.width / max(geo.size.width, 1) * range
                                dragValue = min(max(dragStart + delta, 0), range)
                            }
                            .onEnded { _ in finishDrag() }
                    )
            }
            .frame(height: 24)
            .animation(.spring(duration: 0.25), value: dragging)
            .disabled(duration <= 0)
            .accessibilityElement()
            .accessibilityLabel("Position in the song")
            .accessibilityValue(Text(Duration.seconds(elapsed), format: .time(pattern: .minuteSecond)))
            .accessibilityAdjustableAction { direction in
                guard duration > 0 else { return }
                let step: TimeInterval = direction == .increment ? 15 : -15
                onSeek(min(max(elapsed + step, 0), duration))
            }
            HStack {
                Text(Duration.seconds(elapsed), format: .time(pattern: .minuteSecond))
                Spacer()
                Text("−\(Text(Duration.seconds(max(0, duration - elapsed)), format: .time(pattern: .minuteSecond)))")
            }
            .font(.caption.monospacedDigit().weight(.medium))
            .foregroundStyle(dragging ? .primary : .secondary)
            .accessibilityHidden(true)
        }
        .onReceive(clock) { date in
            guard !dragging else { return }
            now = date
            letGoOfDroppedIfDone()
        }
        .onChange(of: attributes) { letGoOfDroppedIfDone() }
    }

    private func finishDrag() {
        guard dragging else { return }
        seekLog.debug("Seek bar drag ended, seeking to \(dragValue, privacy: .public)")
        now = Date()
        dropped = Dropped(seconds: dragValue, at: now, trackID: attributes.track?.id)
        dragging = false
        onSeek(dragValue)
    }

    /// Back to the Mac's own state once it has reached the dropped position,
    /// moved to another song, or taken too long.
    private func letGoOfDroppedIfDone() {
        guard let dropped else { return }
        let date = Date()
        if attributes.track?.id != dropped.trackID
            || abs(attributes.elapsed(at: date) - dropped.seconds) <= Dropped.closeEnough
            || date.timeIntervalSince(dropped.at) >= Dropped.patience {
            self.dropped = nil
        }
    }
}

/// Music's own volume on the Mac. Quieter than the transport: secondary
/// tint, small glyphs.
///
/// 7 December 2026: no longer a `Slider`, which drew a thumb. It is the seek
/// bar's capsule, with a relative drag. The level is sent once, when the drag
/// ends, as before, and the bar holds it until the Mac's own level arrives,
/// as the seek bar holds a position, so it never slides back first. One
/// adjustable element for VoiceOver, named on itself (it was named on its
/// container: Issue 7, 6 December 2026).
struct VolumeRow: View {
    let level: Double
    let onChange: (Double) -> Void
    @State private var dragging = false
    @State private var dragValue = 0.0
    @State private var dragStart = 0.0
    @State private var dropped: Dropped?
    @ScaledMetric(relativeTo: .caption) private var speakerSize: CGFloat = 14

    /// The level sent, while the Mac's own is on its way.
    private struct Dropped: Equatable {
        var level: Double
        var at: Date

        /// The Mac counts as there once it's this close.
        static let closeEnough = 0.02
        /// Show the Mac's own level after this long, there or not.
        static let patience: Duration = .seconds(5)
    }

    var body: some View {
        let shown = dragging ? dragValue : dropped?.level ?? level
        HStack(spacing: 14) {
            speaker("speaker.fill")
            GeometryReader { geo in
                ThumblessTrack(fraction: shown, active: dragging)
                    .frame(maxHeight: .infinity)
                    // 44 points tall to the finger; 32 to the eye.
                    .contentShape(Rectangle().inset(by: -6))
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                if !dragging {
                                    dragStart = shown
                                    dragValue = shown
                                    dragging = true
                                }
                                dragValue = min(max(dragStart + drag.translation.width / max(geo.size.width, 1), 0), 1)
                            }
                            .onEnded { _ in finishDrag() }
                    )
            }
            .frame(height: 32)
            speaker("speaker.wave.3.fill")
        }
        .animation(.spring(duration: 0.25), value: dragging)
        .onChange(of: level) {
            if let dropped, abs(level - dropped.level) <= Dropped.closeEnough { self.dropped = nil }
        }
        .task(id: dropped) {
            guard dropped != nil else { return }
            try? await Task.sleep(for: Dropped.patience)
            if !Task.isCancelled { dropped = nil }
        }
        .accessibilityElement()
        .accessibilityLabel("Volume on your Mac")
        .accessibilityValue(Text(shown, format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            let next = min(max(shown + (direction == .increment ? 0.1 : -0.1), 0), 1)
            dropped = Dropped(level: next, at: Date())
            onChange(next)
        }
    }

    private func speaker(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: min(speakerSize, 22), weight: .medium))
            .foregroundStyle(.primary.opacity(dragging ? 1 : 0.62))
            // Pictures, not buttons: VoiceOver adjusts the row itself.
            .accessibilityHidden(true)
    }

    private func finishDrag() {
        guard dragging else { return }
        dropped = Dropped(level: dragValue, at: Date())
        dragging = false
        onChange(dragValue)
    }
}

/// Previous, play or pause, next, in Apple Music's proportions (7 December
/// 2026): previous and next wide and lighter, play or pause taller, and the
/// three a little closer together than equal thirds. Neutral, not tinted:
/// the accent is kept for Continue Listening.
struct TransportControls: View {
    let isPlaying: Bool
    /// Home on a short screen: a little less height for each.
    var compact = false
    /// An iPhone on its side, sized with the rest of it (14 December 2026,
    /// from review).
    var sideways = false
    let action: (CommandKind) -> Void
    /// Each control's column: previous and next sit about where Apple Music's do.
    static let column: CGFloat = 107

    var body: some View {
        HStack(spacing: 0) {
            button("backward.fill", "Previous", .previous, size: sideways ? 29 : 30)
            button(isPlaying ? "pause.fill" : "play.fill", isPlaying ? "Pause" : "Play", isPlaying ? .pause : .play, size: sideways ? 42 : 43)
            button("forward.fill", "Next", .next, size: sideways ? 29 : 30)
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(.primary)
    }

    private func button(_ symbol: String, _ label: String, _ kind: CommandKind, size: CGFloat) -> some View {
        Button {
            action(kind)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Self.column, height: compact || sideways ? 48 : 56)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

extension VerticalAlignment {
    /// The song's middle beside its artwork: the title, artist and album's
    /// middle, not the middle of everything in the text column.
    private enum SongMiddle: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }
    static let songMiddle = VerticalAlignment(SongMiddle.self)
}
