import StandByKit
import SwiftUI

/// What Music on the Mac plays next, read-only (5 December 2026). Opened
/// from the song's More menu on Home, so Home itself doesn't change. It
/// follows the Mac while open: a song change at once, an edit to Up Next
/// within about 20 s (the Mac re-reads its queue every 15 s, the app polls
/// every 5 s).
struct UpNextSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if macIsReachable, let upNext = model.macUpNext {
                    list(upNext)
                } else {
                    unavailable
                }
            }
            .navigationTitle("Up Next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        // Opaque, not glass: through glass, Home's bright Continue on iPhone
        // button showed as a blue band across the list (6 December 2026).
        .presentationBackground(Color(uiColor: .systemBackground))
    }

    // MARK: The list

    private func list(_ upNext: MacUpNext) -> some View {
        List {
            if let track = model.macTrack {
                // At the large size Home's song is covered: it heads the list,
                // as in Music.
                Section {
                    UpNextRow(title: track.title, artist: track.artist, cover: .current(model.artwork),
                              current: model.macIsPlaying ? .playing : .paused)
                }
            }
            Section {
                if upNext.songs.isEmpty {
                    Text("Nothing is queued after this song.")
                        .foregroundStyle(.secondary)
                }
                ForEach(upNext.rows) { row in
                    UpNextRow(title: row.song.title, artist: row.song.artist,
                              cover: .queued(row.song, isDemo: model.isDemo || isScreenshot))
                }
            } header: {
                header(upNext)
            } footer: {
                if let note = note(upNext) {
                    Text(note)
                }
            }
        }
        .listStyle(.plain)
        .animation(.smooth(duration: 0.35), value: upNext.rows.map(\.id))
        .task(id: upNext.songs.compactMap(\.catalogID)) {
            await CatalogArtwork.shared.load(upNext.songs.compactMap(\.catalogID))
        }
    }

    /// Where the music plays from, then shuffle and repeat, as Music has them.
    @ViewBuilder private func header(_ upNext: MacUpNext) -> some View {
        let source = sourceText(upNext.source)
        if source != nil || upNext.isShuffled || upNext.repeatMode != .off {
            VStack(alignment: .leading, spacing: 8) {
                if let source {
                    Text(source)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .textCase(nil)
                }
                if upNext.isShuffled || upNext.repeatMode != .off {
                    HStack(spacing: 6) {
                        if upNext.isShuffled { StatusCapsule(symbol: "shuffle", text: "Shuffle") }
                        switch upNext.repeatMode {
                        case .one: StatusCapsule(symbol: "repeat.1", text: "Repeat One")
                        case .all: StatusCapsule(symbol: "repeat", text: "Repeat")
                        default: EmptyView()
                        }
                    }
                    .textCase(nil)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func sourceText(_ source: MacUpNext.Source?) -> String? {
        switch source {
        case .playlist(let name)?: "Playing from \(name)"
        case .album(let title)?: "Playing from \(title)"
        case .library?: "Playing from your library"
        case .appleMusic?: "Playing from Apple Music"
        case nil: nil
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
            Label("Up Next", systemImage: "list.bullet")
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

/// One song in Up Next: its cover, title and artist.
private struct UpNextRow: View {
    enum Cover {
        /// The song playing, with the artwork Home shows.
        case current(CGImage?)
        case queued(QueuedTrack, isDemo: Bool)
    }

    enum Current { case playing, paused }

    let title: String
    let artist: String
    let cover: Cover
    /// Set for the song playing now, which heads the list.
    var current: Current?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            coverView
                .frame(width: 44, height: 44)
                .clipShape(.rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator, lineWidth: 0.5) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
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
        .padding(.vertical, 2)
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
