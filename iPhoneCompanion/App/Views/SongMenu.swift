import StandByKit
import SwiftUI

/// The Mac's song's More button on Home (5 December 2026): Up Next, then
/// what Apple Music here can do with the song. One small button beside the
/// title, as in Apple Music's player, so Home keeps its one remote and
/// someone who never opens it sees nothing new.
struct SongMenu: View {
    @Environment(\.openURL) private var openURL
    let actions: SongActions
    /// The song Home shows beside the button: only its items are offered.
    let trackID: String
    /// Nil hides Up Next: the Mac's queue isn't what plays while the iPhone has the music.
    let showUpNext: (() -> Void)?

    var body: some View {
        Menu {
            if let showUpNext {
                Button("Up Next", systemImage: "list.bullet", action: showUpNext)
            }
            // Nothing of a song that has gone: while the new one is looked
            // up, the menu has Up Next only.
            if actions.isAbout(trackID), actions.songURL != nil || actions.artistURL != nil || hasLibraryItem {
                // The song by name: the open menu covers the title. Add to
                // Library sits under it too, so it can't be read as adding
                // the playlist or album.
                Section(actions.trackTitle ?? "Apple Music") {
                    // These open Apple Music here, so their names say so:
                    // nothing about them works the Mac. The symbols are
                    // Apple Music's own for an album and an artist
                    // (6 December 2026, night).
                    if let url = actions.songURL {
                        Button("View Album in Apple Music", systemImage: "square.stack") { openURL(url) }
                    }
                    if let url = actions.artistURL {
                        Button("View Artist in Apple Music", systemImage: "music.microphone") { openURL(url) }
                    }
                    libraryItem
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .background(.fill.secondary, in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        // Neutral, like the remote: the accent is kept for Continue Listening.
        .tint(.primary)
        .accessibilityLabel("More")
        .accessibilityHint("Up Next, and this song in Apple Music.")
    }

    private var hasLibraryItem: Bool {
        switch (actions.library, actions.adding) {
        case (_, .adding), (.inLibrary, _): true
        case (.notInLibrary, _): actions.canAddToLibrary
        case (.unknown, _): false
        }
    }

    /// Only what can be told for sure (`SongLibraryState`): nothing when it can't.
    @ViewBuilder private var libraryItem: some View {
        switch (actions.library, actions.adding) {
        case (_, .adding):
            Button("Adding to Library…", systemImage: "plus") {}
                .disabled(true)
        case (.inLibrary, _):
            Button(actions.adding == .added ? "Added to Library" : "In Library", systemImage: "checkmark") {}
                .disabled(true)
        case (.notInLibrary, _) where actions.canAddToLibrary:
            Button("Add to Library", systemImage: "plus") { [trackID] in
                Task { await actions.addToLibrary(expecting: trackID) }
            }
        case (.notInLibrary, _), (.unknown, _):
            // Unknown, or Sync Library is off here: an Add would only fail.
            EmptyView()
        }
    }
}

/// A short confirmation at the foot of Home, as Apple Music shows one.
struct ConfirmationCapsule: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "checkmark")
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: .capsule)
            .accessibilityAddTraits(.isStaticText)
    }
}
