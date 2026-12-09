import StandByKit
import SwiftUI

/// What Music on the Mac plays next, read-only (5 December 2026). Opened
/// from the Up Next line on Home. It follows the Mac while open: a song
/// change at once, an edit to Up Next within about 20 s (the Mac re-reads
/// its queue every 15 s, the app polls every 5 s).
///
/// 7 December 2026: titled Queue, with Now Playing above the song playing and
/// Up Next above what follows, as bold headings; where the music plays from,
/// and shuffle and repeat, as one line of words under Up Next; no divider
/// above the song playing, and no space to spare before the list.
///
/// Later on 7 December 2026, the queue's controls, as Apple Music's queue
/// has them, for a Mac that takes them: Shuffle and Repeat buttons under
/// the song playing, a song tapped plays now, and Clear empties Up Next.
/// Each shows done at once; the Mac's state then stands.
///
/// 8 December 2026: sized as Apple Music's queue, measured from a
/// screenshot of it on an iPhone 15 Pro, with every gap a third wider than
/// Apple's; 9 December 2026, the margins a third narrower than Apple's
/// 32 points, at 21⅓. The song playing at the top with a 72-point
/// cover and no heading; Shuffle and Repeat 20 points under it; Up Next as a
/// 17-point heading; rows of 48-point covers every 58⅔ points, with no
/// separators. Add to Library sits where Apple Music has its star. The heading stays Up Next, not Continue
/// Playing, as asked; no reordering, favourites or fade.
struct UpNextSheet: View {
    /// Home's, so the + here and on Home are one.
    let songActions: SongActions
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var detent: PresentationDetent = .medium
    @State private var failure: QueueFailure?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            Group {
                if macIsReachable, let upNext = model.queueUpNext, let track = model.macTrack {
                    list(staged(upNext), track: track)
                } else {
                    unavailable
                }
            }
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        // Opaque, not glass: through glass, Home's bright Continue on iPhone
        // button showed as a blue band across the list (6 December 2026).
        .presentationBackground(Color(uiColor: .systemBackground))
        // Add to Library's capsule, or its alert: Home's are under this sheet.
        .modifier(LibraryFeedback(songActions: songActions, isInFront: true))
        .alert(failure?.title ?? "", isPresented: failureShown, presenting: failure) { _ in
            Button("OK") {}
        } message: { failure in
            Text(failure.message)
        }
        #if DEBUG
        .onAppear { if ProcessInfo.processInfo.arguments.contains("-screenshotQueueLarge") { detent = .large } }
        #endif
    }

    // MARK: The list

    private func list(_ upNext: MacUpNext, track: TrackMetadata) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                nowPlaying(upNext, track: track)
                    .padding(.horizontal, QueueMetrics.margin)
                    .padding(.top, QueueMetrics.top)
                if upNext.takesCommands {
                    QueueModes(isShuffled: upNext.isShuffled, repeatMode: upNext.repeatMode,
                               canShuffle: upNext.canShuffle, canRepeat: upNext.canRepeat) { act($0) }
                        .padding(.horizontal, QueueMetrics.margin)
                        .padding(.top, QueueMetrics.coverToModes)
                }
                QueueHeading(title: "Up Next", context: upNext.context) {
                    if upNext.takesCommands, upNext.clearable, !upNext.songs.isEmpty {
                        Button("Clear") { act(.clear) }
                            .font(.body)
                            .buttonStyle(.borderless)
                            .accessibilityHint("Removes every song from Up Next.")
                    }
                }
                .padding(.horizontal, QueueMetrics.margin)
                .padding(.top, upNext.takesCommands ? QueueMetrics.modesToHeading : QueueMetrics.coverToHeading)
                .padding(.bottom, QueueMetrics.headingToRows)
                if upNext.songs.isEmpty {
                    Text("Nothing is queued after this song.")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, QueueMetrics.margin)
                        .padding(.vertical, QueueMetrics.rowPadding)
                }
                ForEach(upNext.rows) { row in
                    let song = QueueRow(title: row.song.title, artist: row.song.artist,
                                        cover: .queued(row.song, isDemo: model.isDemo || isScreenshot))
                        .padding(.horizontal, QueueMetrics.margin)
                        .padding(.vertical, QueueMetrics.rowPadding)
                    if upNext.takesCommands {
                        Button { act(.play(row)) } label: { song }
                            .buttonStyle(QueueRowButtonStyle())
                            .accessibilityHint("Plays this song now.")
                    } else {
                        song
                    }
                }
                if let note = note(upNext) {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, QueueMetrics.margin)
                        .padding(.top, 12 * QueueMetrics.spread)
                }
            }
            .padding(.bottom, 24 * QueueMetrics.spread)
            .animation(.smooth(duration: 0.35), value: upNext.rows.map(\.id))
        }
        .task(id: upNext.songs.compactMap(\.catalogID)) {
            await CatalogArtwork.shared.load(upNext.songs.compactMap(\.catalogID))
        }
    }

    /// The song playing, where Apple Music has it, with no heading; or the
    /// song just tapped, until the Mac says it plays. Add to Library where
    /// Apple Music has its star: only for the Mac's song, as on Home. At
    /// the accessibility text sizes the song's words go under its cover, as
    /// on Home, and the + stays level with the cover.
    @ViewBuilder
    private func nowPlaying(_ upNext: MacUpNext, track: TrackMetadata) -> some View {
        let stacked = typeSize.isAccessibilitySize
        let song = Group {
            if let starting = model.queueSongStarting {
                QueueRow(title: starting.title, artist: starting.artist,
                         cover: .queued(starting, isDemo: model.isDemo || isScreenshot), isCurrent: true, stacked: stacked)
            } else {
                QueueRow(title: track.title, artist: track.artist, cover: .current(model.artwork),
                         isCurrent: true, stacked: stacked)
            }
        }
        .accessibilityValue(model.queueSongStarting != nil || model.macIsPlaying ? "Now Playing" : "Paused")
        let library = LibraryButton(state: model.queueSongStarting == nil ? songActions.libraryControl(for: track.id) : .checking) {
            [trackID = track.id] in
            Task { await songActions.addToLibrary(expecting: trackID) }
        }
        if stacked {
            // Beside the cover only, so the words below have the width.
            song.overlay(alignment: .topTrailing) { library.frame(height: QueueMetrics.currentCover) }
        } else {
            HStack(spacing: 4) {
                song
                library
            }
        }
    }

    private func act(_ action: QueueAction) {
        Task {
            if let failure = await model.perform(action) { self.failure = failure }
        }
    }

    private var failureShown: Binding<Bool> {
        Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    }

    private func note(_ upNext: MacUpNext) -> String? {
        if upNext.repeatsCurrentSong { return "Repeat One is on, so this song plays again first." }
        if upNext.mayHaveMore { return "Showing the next \(upNext.songs.count) songs." }
        return nil
    }

    // MARK: Unavailable

    private var unavailable: some View {
        ContentUnavailableView {
            Label("Queue", systemImage: "list.bullet")
        } description: {
            Text(unavailableText)
        }
    }

    /// As Home has it: while the Mac can't be reached, its last list may
    /// no longer be what's next, so none is shown.
    private var macIsReachable: Bool {
        switch model.connection {
        case .macOffline, .disconnected, .failed: false
        case .connected, .connecting, .reconnecting: true
        }
    }

    private var unavailableText: String {
        guard macIsReachable else { return "Your Mac can’t be reached right now." }
        guard model.macTrack != nil else { return "Nothing is playing on your Mac." }
        switch model.macMusicConnection {
        case .forgotten?: return "Music on your Mac no longer recognises Second Chair."
        case .connected?: return "Your Mac hasn’t said what’s next yet."
        default: return "Connect Music on your Mac to see what’s up next."
        }
    }

    /// `-screenshotQueueScene playlist|station|autoplay`, development builds
    /// only: the demo's queue as Music has it in those cases, which the demo
    /// Mac doesn't play: from a named playlist; a station (no shuffle, repeat
    /// or Clear); Autoplay after two songs of Up Next's own.
    private func staged(_ upNext: MacUpNext) -> MacUpNext {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard model.isDemo, let at = arguments.firstIndex(of: "-screenshotQueueScene"), arguments.count > at + 1 else { return upNext }
        var staged = upNext
        switch arguments[at + 1] {
        case "playlist":
            staged.source = .playlist(name: "Late Trains")
        case "station":
            staged.source = .appleMusic
            staged.canShuffle = false
            staged.canRepeat = false
        case "autoplay":
            staged.source = .appleMusic
            staged.canShuffle = false
            staged.canRepeat = false
            staged.autoplayFrom = min(2, staged.songs.count)
        default: break
        }
        return staged
        #else
        upNext
        #endif
    }

    private var isScreenshot: Bool {
        #if DEBUG
        ScreenshotMode.isOn
        #else
        false
        #endif
    }
}

/// Apple Music's queue, measured from a screenshot of it on an iPhone 15
/// Pro (8 December 2026), then every gap a third wider, as Apple's felt
/// tight (asked on 8 December 2026): the covers, the buttons and the text
/// keep Apple's sizes. Points; fonts are text styles, so they grow with the
/// text size, and these stay.
private enum QueueMetrics {
    /// Every gap, against Apple Music's.
    static let spread: CGFloat = 4.0 / 3.0
    /// Each side: Apple Music's 32 points, less a third (asked on 9
    /// December 2026, from the iPhone: the list felt too inset).
    static let margin: CGFloat = appleMargin * 2 / 3
    /// Apple Music's queue's own margins, which the capsules' width follows.
    private static let appleMargin: CGFloat = 32
    /// Under the bar, before the song playing.
    static let top: CGFloat = 8 * spread
    static let currentCover: CGFloat = 72
    static let currentCorner: CGFloat = 10
    static let rowCover: CGFloat = 48
    static let rowCorner: CGFloat = 5
    static let coverToText: CGFloat = 12 * spread
    static let coverToModes: CGFloat = 15 * spread
    /// Room above the heading's capitals in its line, and under the source
    /// line's baseline in its: the gaps below are measured to the letters.
    private static let aboveCapitals: CGFloat = 4.67
    private static let belowBaseline: CGFloat = 3.67
    /// From the buttons to the top of Up Next's capitals (Apple: 21⅔).
    static let modesToHeading: CGFloat = 21.67 * spread - aboveCapitals
    /// The same, without the buttons (a Mac before 0.5.0).
    static let coverToHeading: CGFloat = 24.67 * spread - aboveCapitals
    /// Above and below each row (Apple: 48-point covers every 56 points).
    static let rowPadding: CGFloat = 4 * spread
    /// From the line under the heading to the first cover (Apple: 18⅔).
    static let headingToRows: CGFloat = 18.67 * spread - belowBaseline - rowPadding
    /// Between a row's title and artist.
    static let rowLines: CGFloat = 2 * spread
    /// The capsules: as wide as a quarter of the row with Apple's 13-point
    /// gaps, as Apple Music has Shuffle, Repeat, Autoplay and AutoMix; there
    /// are two here, the gap between them a third wider.
    static let modeHeight: CGFloat = 37
    static let modeGap: CGFloat = 13 * spread
    /// Measured from Apple's row, so the narrower margins don't widen them.
    static func modeWidth(in width: CGFloat) -> CGFloat {
        max(56, (width - 2 * appleMargin - 3 * 13) / 4)
    }
}

/// A section's heading, as Apple Music's queue has them: 17-point
/// semibold, with an optional line of context under it, and a button at
/// its end.
private struct QueueHeading<Trailing: View>: View {
    let title: String
    let context: String?
    let trailing: Trailing

    init(title: String, context: String?, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.title = title
        self.context = context
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Color.primary)
                if let context {
                    Text(context)
                        .font(.footnote)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            trailing
        }
    }
}

/// Shuffle and Repeat, as Apple Music's queue has them (7 December 2026):
/// capsules 37 points high, 13 apart, as wide as a quarter of the row.
/// Off, a faint fill under the symbol; on, the symbol cut out of a solid
/// one. Repeat goes round off, all, one, as Apple Music's does. When Music
/// won't change them for what's playing, as in Autoplay, only the symbol
/// fades and the fill stays, as Apple Music shows it (8 December 2026).
private struct QueueModes: View {
    let isShuffled: Bool
    let repeatMode: RepeatMode
    let canShuffle: Bool
    let canRepeat: Bool
    let act: (QueueAction) -> Void

    var body: some View {
        HStack(spacing: QueueMetrics.modeGap) {
            QueueModeButton(symbol: "shuffle", isOn: isShuffled) { act(.shuffle(!isShuffled)) }
                .disabled(!canShuffle)
                .accessibilityLabel("Shuffle")
                .accessibilityValue(isShuffled ? "On" : "Off")
            QueueModeButton(symbol: repeatMode == .one ? "repeat.1" : "repeat", isOn: repeatMode != .off) {
                act(.repeatMode(QueueAction.nextRepeat(after: repeatMode)))
            }
            .disabled(!canRepeat)
            .accessibilityLabel("Repeat")
            .accessibilityValue(repeatMode == .one ? "One" : repeatMode == .all ? "All" : "Off")
            Spacer(minLength: 0)
        }
    }
}

private struct QueueModeButton: View {
    let symbol: String
    let isOn: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(symbolStyle)
                .frame(height: QueueMetrics.modeHeight)
                .containerRelativeFrame(.horizontal) { width, _ in QueueMetrics.modeWidth(in: width) }
                .background(isOn ? AnyShapeStyle(Color.primary.opacity(isEnabled ? 1 : 0.35))
                                 : AnyShapeStyle(Color(uiColor: .tertiarySystemFill)), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(QueueModeButtonStyle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .animation(.smooth(duration: 0.2), value: isOn)
    }

    private var symbolStyle: AnyShapeStyle {
        if isOn { return AnyShapeStyle(Color(uiColor: .systemBackground)) }
        return isEnabled ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.quaternary)
    }
}

/// Dims while pressed, as Apple Music's buttons do.
private struct QueueModeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// A queued song, as a button: the whole row, edge to edge, lights while
/// pressed, as a list's row does.
private struct QueueRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .background(Color.primary.opacity(configuration.isPressed ? 0.1 : 0))
            .foregroundStyle(Color.primary)
    }
}

/// One song in the queue: its cover, title and artist. The song playing has
/// a larger cover and a bolder title.
private struct QueueRow: View {
    enum Cover {
        /// The song playing, with the artwork Home shows.
        case current(CGImage?)
        case queued(QueuedTrack, isDemo: Bool)
    }

    let title: String
    let artist: String
    let cover: Cover
    var isCurrent = false
    /// The words under the cover, not beside it.
    var stacked = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let side = isCurrent ? QueueMetrics.currentCover : QueueMetrics.rowCover
        let corner = isCurrent ? QueueMetrics.currentCorner : QueueMetrics.rowCorner
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: QueueMetrics.coverToText))
                             : AnyLayout(HStackLayout(spacing: QueueMetrics.coverToText))
        layout {
            coverView
                .frame(width: side, height: side)
                .clipShape(.rect(cornerRadius: corner))
                .overlay { RoundedRectangle(cornerRadius: corner).strokeBorder(.separator, lineWidth: 0.5) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: isCurrent ? 0 : QueueMetrics.rowLines) {
                Text(title)
                    .font(isCurrent ? .body.weight(.semibold) : .body)
                    .lineLimit(lines)
                Text(artist)
                    .font(isCurrent ? .subheadline : .footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(lines)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    /// Long names keep to a line, except at the largest text sizes, where a
    /// line holds only a word or two.
    private var lines: Int { typeSize.isAccessibilitySize ? 3 : 1 }

    @ViewBuilder private var coverView: some View {
        switch cover {
        case .current(let image?):
            Image(decorative: image, scale: 1).resizable().scaledToFill()
        case .current(nil):
            placeholder
        case .queued(let song, let isDemo):
            if isDemo, let image = CatalogArtwork.demoCover(title: song.title, artist: song.artist) {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else if let id = song.catalogID, let url = CatalogArtwork.shared.urls[id] {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    placeholder
                }
            } else {
                placeholder
            }
        }
    }

    private var placeholder: some View {
        Rectangle().fill(.quaternary)
            .overlay {
                Image(systemName: "music.note")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
    }
}
