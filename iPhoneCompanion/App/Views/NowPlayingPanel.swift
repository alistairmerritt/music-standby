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
    let attributes: MacPlaybackAttributes?
    let mode: NowPlayingMode
    /// The song's More menu (5 December 2026); nil shows none.
    var songActions: SongActions? = nil
    /// Opens Up Next; nil leaves it out of the menu.
    var showUpNext: (() -> Void)? = nil

    var body: some View {
        if let attributes, let track = attributes.track {
            VStack(alignment: .leading, spacing: 20) {
                header(track: track)
                switch mode {
                case .live, .iPhonePlaysOther:
                    VStack(spacing: 14) {
                        SeekBar(attributes: attributes, duration: track.duration) { seconds in
                            Task { await model.seek(to: seconds) }
                        }
                        TransportControls(isPlaying: attributes.isPlaying) { kind in
                            Task { await model.send(kind) }
                        }
                        if let volume = attributes.volume {
                            VolumeRow(level: volume) { level in
                                Task { await model.setVolume(level) }
                            }
                        }
                    }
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
                    EmptyView()
                }
            }
        } else {
            emptyState
        }
    }

    @ViewBuilder private func header(track: SessionTrack) -> some View {
        let stacked = typeSize.isAccessibilitySize
        HStack(alignment: stacked ? .top : .center, spacing: 4) {
            song(track: track, stacked: stacked)
            // Not for the last song of a Mac that can't be reached.
            if let songActions, mode != .lastKnown {
                SongMenu(actions: songActions, trackID: track.id, showUpNext: showUpNext)
                    .transition(.opacity)
            }
        }
    }

    @ViewBuilder private func song(track: SessionTrack, stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                             : AnyLayout(HStackLayout(alignment: .center, spacing: 16))
        layout {
            HandoffArtwork {
                Artwork(image: model.artwork, size: stacked ? 180 : 120)
            }
                // Greyed while the iPhone plays and the Mac is paused: this is
                // the Mac's song, not what's playing (Alistair, 21 November 2026).
                .saturation(dimsMacSong ? 0 : 1)
                .opacity(dimsMacSong ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 4) {
                if let label {
                    label.transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title)
                        .font(.title3.weight(.semibold))
                        .lineLimit(2)
                    Text(track.artist)
                        .font(.body)
                        .lineLimit(1)
                    Text(track.album)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .opacity(dimsMacSong ? 0.45 : 1)
            }
            .foregroundStyle(mode == .lastKnown ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    /// The iPhone plays while the Mac is paused: the Mac's song greys out.
    private var dimsMacSong: Bool {
        switch mode {
        case .onIPhone, .iPhonePlaysOther: true
        case .live, .lastKnown: false
        }
    }

    /// A small capsule above the title, saying where the music is.
    private var label: StatusCapsule? {
        switch mode {
        case .live: nil
        case .onIPhone: StatusCapsule(symbol: "iphone", text: "Playing on iPhone")
        case .iPhonePlaysOther(let title):
            StatusCapsule(symbol: "iphone", text: title.map { "iPhone is playing “\($0)”" } ?? "iPhone is playing")
        case .lastKnown: StatusCapsule(symbol: "clock", text: "Last played on Mac")
        }
    }

    private var emptyState: some View {
        HStack(alignment: .center, spacing: 16) {
            Artwork(image: nil, size: 120)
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

struct StatusCapsule: View {
    let symbol: String
    let text: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.fill.tertiary, in: .capsule)
            .padding(.bottom, 2)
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
/// the position instead.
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
        VStack(spacing: 6) {
            // Apple Music's look (iPhone): a capsule with no thumb, which
            // thickens while dragged. The drag is relative, as in Music: it
            // moves the position from where it was, not to the finger.
            GeometryReader { geo in
                let fraction = min(max(elapsed / range, 0), 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.2))
                    Capsule().fill(.primary.opacity(dragging ? 1 : 0.75))
                        .frame(width: geo.size.width * fraction)
                }
                .frame(height: dragging ? 12 : 7)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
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
                Text("−") + Text(Duration.seconds(max(0, duration - elapsed)), format: .time(pattern: .minuteSecond))
            }
            .font(.caption.monospacedDigit())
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

/// Music's own volume on the Mac. Sent once when the drag ends. Quieter
/// than the transport: secondary tint, small glyphs.
struct VolumeRow: View {
    let level: Double
    let onChange: (Double) -> Void
    @State private var dragging = false
    @State private var dragValue = 0.0

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").font(.caption).foregroundStyle(.secondary)
            Slider(
                value: Binding(get: { dragging ? dragValue : level }, set: { dragValue = $0 }),
                in: 0...1,
                onEditingChanged: { editing in
                    if editing {
                        dragValue = level
                    } else {
                        onChange(dragValue)
                    }
                    dragging = editing
                }
            )
            .tint(.secondary)
            Image(systemName: "speaker.wave.3.fill").font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Volume on your Mac")
    }
}

/// Previous, play or pause, next. Neutral, not tinted: the accent is kept
/// for Continue Listening.
struct TransportControls: View {
    let isPlaying: Bool
    let action: (CommandKind) -> Void

    var body: some View {
        HStack(spacing: 0) {
            button("backward.fill", "Previous", .previous, size: 26)
            button(isPlaying ? "pause.fill" : "play.fill", isPlaying ? "Pause" : "Play", isPlaying ? .pause : .play, size: 40)
            button("forward.fill", "Next", .next, size: 26)
        }
        .foregroundStyle(.primary)
    }

    private func button(_ symbol: String, _ label: String, _ kind: CommandKind, size: CGFloat) -> some View {
        Button {
            action(kind)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size))
                .contentTransition(.symbolEffect(.replace))
                .frame(maxWidth: .infinity, minHeight: 60)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
