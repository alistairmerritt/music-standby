import os
import StandByKit
import SwiftUI

private let seekLog = Logger(subsystem: "com.alistairmerritt.MusicStandBy", category: "seekbar")

/// Where the Mac's song stands, for the panel's top label and its controls.
enum NowPlayingMode: Equatable {
    /// The Mac's state is live: the full remote.
    case live
    /// Apple Music on this iPhone plays the Mac's song, as after Continue on
    /// iPhone. The Mac is paused, so its controls would mislead: hidden.
    case onIPhone
    /// Apple Music on this iPhone plays a different song. The Mac's song,
    /// paused, with the remote as usual.
    case iPhonePlaysOther(String?)
    /// The Mac can't be reached: the last song, without controls.
    case lastKnown
}

/// The Mac's song and the remote, on Home. No card: the artwork gives it a
/// shape (21 November 2026 redesign).
struct NowPlayingPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.compactHome) private var compact
    @Environment(\.homeSpacing) private var homeSpacing
    let attributes: MacPlaybackAttributes?
    let mode: NowPlayingMode
    /// Add to Library, beside the song (7 December 2026; it was in the
    /// song's ••• menu); nil shows none.
    var songActions: SongActions? = nil
    /// Opens the queue; nil leaves out the Up Next line.
    var showUpNext: (() -> Void)? = nil
    /// The Mac's card, while the Mac can't be reached: below the last song,
    /// where the controls were, so the song doesn't move (8 December 2026).
    var attentionCard: AnyView? = nil
    /// The gap above the panel (under the title row, or a banner, or the
    /// Mac's card): the capsule above the title may rise into it, to 8
    /// points short of what's above.
    var roomAbove: CGFloat = 0
    /// What the label above the title says while the Mac's session is live:
    /// "Playing on Mac" or "Paused on Mac" only from a current state.
    var liveWording: MacSessionWording = .unconfirmed
    /// The seek bar's height, its times included, so the volume can be
    /// spaced to match it (`controls`).
    @State private var seekBarHeight: CGFloat = 40
    /// The label above the title ("Playing on Mac"), as laid out.
    @State private var labelHeight: CGFloat = 24
    /// The title, artist and album, as laid out.
    @State private var textHeight: CGFloat = 0

    var body: some View {
        if let attributes, let track = attributes.track {
            VStack(alignment: .leading, spacing: spacing.songToControls) {
                header(track: track)
                switch mode {
                case .live, .iPhonePlaysOther:
                    controls(attributes: attributes, track: track)
                    // The Mac's paused song while the iPhone plays another: its
                    // controls aren't what's playing, so they step back (as
                    // before the redesign, 17 November 2026).
                    .disabled(dimsMacSong)
                    .opacity(dimsMacSong ? 0.4 : 1)
                    .transition(.blurReplace)
                case .onIPhone:
                    // The song's controls are in Apple Music now, so the way
                    // there takes the remote's place, as Home's one accent;
                    // Continue on Mac steps back (Alistair, 23 November 2026).
                    VStack(spacing: 10) {
                        Button {
                            openURL(SystemMusicPhonePlayer.appURL)
                        } label: {
                            Label("Open Apple Music", systemImage: "arrow.up.forward.app")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        Text("Paused on Mac at \(Duration.seconds(attributes.elapsed(at: Date())), format: .time(pattern: .minuteSecond))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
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
        case .live, .iPhonePlaysOther: homeSpacing
        case .onIPhone, .lastKnown: homeSpacing.plain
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
            song(track: track, stacked: stacked)
            // Where Apple Music has its own song action, the star. Not for
            // the last song of a Mac that can't be reached.
            if let songActions, mode != .lastKnown {
                LibraryButton(state: libraryState(of: track, songActions)) { [trackID = track.id] in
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
    private func controls(attributes: MacPlaybackAttributes, track: SessionTrack) -> some View {
        let transportGap = spacing.transportGap
        return VStack(spacing: 0) {
            SeekBar(attributes: attributes, duration: track.duration) { seconds in
                Task { await model.seek(to: seconds) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { seekBarHeight = $0 }
            TransportControls(isPlaying: attributes.isPlaying, compact: compact) { kind in
                Task { await model.send(kind) }
            }
            .padding(.top, transportGap)
            if let volume = attributes.volume {
                VolumeRow(level: volume) { level in
                    Task { await model.setVolume(level) }
                }
                // As far below the transport's middle as the seek bar's line
                // is above it. That line sits 12 points into the bar's
                // 24-point strip, with the times below it; the volume's sits
                // 16 into its 32. Measured, so it holds at every text size.
                .padding(.top, max(0, seekBarHeight - 12 + transportGap - 16))
            }
            if let showUpNext {
                // Clear of the volume's touch, which ends 6 points past its 32.
                // Without a volume, its share of the extra goes here.
                UpNextLine(action: showUpNext)
                    .padding(.top, spacing.volumeToUpNext + (attributes.volume == nil ? spacing.extra * 0.15 : 0))
            }
        }
    }

    /// What the + shows for this song: only what can be told for sure.
    private func libraryState(of track: SessionTrack, _ actions: SongActions) -> LibraryControlState {
        guard actions.isAbout(track.id) else { return .checking }
        switch (actions.library, actions.adding) {
        case (_, .adding): return .adding
        case (.inLibrary, _): return actions.adding == .added ? .added : .inLibrary
        case (.notInLibrary, _): return actions.canAddToLibrary ? .available : .unavailable
        // Unknown: not looked up yet, or it can't be told (no Apple Music
        // access, a song Apple Music doesn't have, or the Mac's own file).
        case (.unknown, _): return actions.checked ? .unavailable : .checking
        }
    }

    @ViewBuilder private func song(track: SessionTrack, stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                             : AnyLayout(HStackLayout(alignment: .songMiddle, spacing: 16))
        let artworkSize = stacked ? 180 : spacing.artwork
        // How far the capsule rises past the artwork's top, so a song whose
        // text is as tall as the artwork keeps its place too (8 December
        // 2026, seen on an iPhone 15 Pro: the title dropped 21 points).
        let rise = stacked || label == nil ? 0
            : SongLabelPlacement.rise(labelHeight: labelHeight, textHeight: textHeight,
                                      artwork: artworkSize, roomAbove: roomAbove)
        layout {
            HandoffArtwork {
                Artwork(image: model.artwork, size: artworkSize)
            }
                // Greyed while the iPhone plays and the Mac is paused: this is
                // the Mac's song, not what's playing (Alistair, 21 November 2026).
                .saturation(dimsMacSong ? 0 : 1)
                .opacity(dimsMacSong ? 0.5 : 1)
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
                    Text(track.title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                        // A title that nearly fits one line otherwise
                        // truncates at large text sizes instead of wrapping.
                        .fixedSize(horizontal: false, vertical: true)
                    Text(track.artist)
                        .font(.title3)
                        .lineLimit(1)
                    // Up to two lines in every state (8 December 2026): title 2,
                    // artist 1 and album 2 stay within the artwork's height.
                    Text(track.album)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 3)
                }
                .opacity(dimsMacSong ? 0.45 : 1)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
                // The song stays where it was when the capsule comes above it
                // (8 December 2026): the title, artist and album keep their
                // middle on the artwork's, and the capsule takes room above
                // them, rising past the artwork's top as far as `roomAbove`
                // allows. Only past that does the text go down.
                .alignmentGuide(.songMiddle) { block in
                    guard label != nil else { return block.height / 2 }
                    return min(block.height / 2, artworkSize / 2 - (labelHeight + SongLabelPlacement.gap) + rise)
                }
            }
            // The rise takes no room: the artwork stays level with the
            // panel's top, and the capsule draws above it.
            .padding(.top, -rise)
            .foregroundStyle(mode == .lastKnown ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    /// How far the label above the title may run past the text column: over
    /// the +'s column, to the panel's edge. The + sits on the artwork's
    /// middle, below the label, so they don't meet (8 December 2026).
    private var labelOverhang: CGFloat {
        guard songActions != nil, mode != .lastKnown else { return 0 }
        // The +'s 44-point square, less the part past the right margin.
        return textToLibrary + 22 + LibraryButton.glyph / 2
    }

    /// The iPhone plays while the Mac is paused: the Mac's song greys out.
    private var dimsMacSong: Bool {
        switch mode {
        case .onIPhone, .iPhonePlaysOther: true
        case .live, .lastKnown: false
        }
    }

    /// Above the title, where the music is, in every state (8 December 2026,
    /// direction R of the playback-source review). The Mac's own session in
    /// plain words beside the Mac's symbol; a capsule when the music isn't
    /// where it usually is. The same height either way, so nothing moves.
    private var label: StatusCapsule? {
        switch mode {
        case .live:
            StatusCapsule(symbol: "laptopcomputer", text: liveWording.text, style: .plain, heightOf: Self.handOverWords)
        case .onIPhone: StatusCapsule(symbol: "iphone", text: "Playing on iPhone", heightOf: Self.handOverWords)
        case .iPhonePlaysOther(let title):
            StatusCapsule(symbol: "iphone", text: title.map { "iPhone is playing “\($0)”" } ?? "iPhone is playing")
        case .lastKnown: StatusCapsule(symbol: "clock", text: "Last played on Mac")
        }
    }

    /// What the label says as the Mac plays, pauses and hands over, each
    /// as it shows. They share one height, so none of those moves the song:
    /// at the larger accessibility sizes the capsule's "Playing on iPhone"
    /// takes two lines where "Playing on Mac" takes one (9 December 2026).
    private static let handOverWords: [StatusCapsule.Words] =
        MacSessionWording.allCases.map { StatusCapsule.Words(symbol: "laptopcomputer", text: $0.text, style: .plain) }
            + [StatusCapsule.Words(symbol: "iphone", text: "Playing on iPhone", style: .capsule)]

    private var emptyState: some View {
        HStack(alignment: .center, spacing: 16) {
            Artwork(image: nil, size: spacing.artwork)
            VStack(alignment: .leading, spacing: 4) {
                Text("Nothing playing on your Mac.")
                    .font(.title3.weight(.semibold))
                Text("Play something in Music and it’ll appear here.")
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

private struct Artwork: View {
    let image: CGImage?
    let size: CGFloat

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
        .clipShape(.rect(cornerRadius: 10))
        // A hairline, so dark artwork keeps its edge on a dark background.
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator, lineWidth: 0.5) }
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
    let action: (CommandKind) -> Void
    /// Each control's column: previous and next sit about where Apple Music's do.
    static let column: CGFloat = 107

    var body: some View {
        HStack(spacing: 0) {
            button("backward.fill", "Previous", .previous, size: 30)
            button(isPlaying ? "pause.fill" : "play.fill", isPlaying ? "Pause" : "Play", isPlaying ? .pause : .play, size: 43)
            button("forward.fill", "Next", .next, size: 30)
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
                .frame(width: Self.column, height: compact ? 48 : 56)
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
