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
struct UpNextSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var detent: PresentationDetent = .medium

    var body: some View {
        NavigationStack {
            Group {
                if macIsReachable, let upNext = model.macUpNext, let track = model.macTrack {
                    list(upNext, track: track)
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
        #if DEBUG
        .onAppear { if ProcessInfo.processInfo.arguments.contains("-screenshotQueueLarge") { detent = .large } }
        #endif
    }

    // MARK: The list

    private func list(_ upNext: MacUpNext, track: TrackMetadata) -> some View {
        List {
            Section {
                QueueRow(title: track.title, artist: track.artist, cover: .current(model.artwork),
                         current: model.macIsPlaying ? .playing : .paused)
                    .listRowSeparator(.hidden)
            } header: {
                QueueHeading(title: "Now Playing", context: nil)
            }
            Section {
                if upNext.songs.isEmpty {
                    Text("Nothing is queued after this song.")
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                }
                ForEach(upNext.rows) { row in
                    QueueRow(title: row.song.title, artist: row.song.artist,
                             cover: .queued(row.song, isDemo: model.isDemo || isScreenshot))
                }
            } header: {
                QueueHeading(title: "Up Next", context: upNext.context)
            } footer: {
                if let note = note(upNext) {
                    Text(note)
                }
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(4)
        .headerProminence(.increased)
        .contentMargins(.top, 0, for: .scrollContent)
        .environment(\.defaultMinListHeaderHeight, 0)
        .animation(.smooth(duration: 0.35), value: upNext.rows.map(\.id))
        .task(id: upNext.songs.compactMap(\.catalogID)) {
            await CatalogArtwork.shared.load(upNext.songs.compactMap(\.catalogID))
        }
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

    private var isScreenshot: Bool {
        #if DEBUG
        ScreenshotMode.isOn
        #else
        false
        #endif
    }
}

/// A section's bold heading, as Apple Music's queue has them, with an
/// optional line of context under it.
private struct QueueHeading: View {
    let title: String
    let context: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(Color.primary)
            if let context {
                Text(context)
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(2)
            }
        }
        .textCase(nil)
        .padding(.top, 2)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One song in the queue: its cover, title and artist.
private struct QueueRow: View {
    enum Cover {
        /// The song playing, with the artwork Home shows.
        case current(CGImage?)
        case queued(QueuedTrack, isDemo: Bool)
    }

    enum Current { case playing, paused }

    let title: String
    let artist: String
    let cover: Cover
    /// Set for the song playing now.
    var current: Current?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            coverView
                .frame(width: current == nil ? 44 : 48, height: current == nil ? 44 : 48)
                .clipShape(.rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator, lineWidth: 0.5) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(current == nil ? .body : .body.weight(.semibold))
                    .lineLimit(lines)
                Text(artist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(lines)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let current {
                // A mark, not a control: dimmed while paused.
                Image(systemName: "waveform")
                    .font(.subheadline)
                    .foregroundStyle(current == .playing ? HierarchicalShapeStyle.secondary : .quaternary)
                    .accessibilityLabel(current == .playing ? "Now Playing" : "Paused")
            }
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
