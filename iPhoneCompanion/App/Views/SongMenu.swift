import SwiftUI

/// The Mac's song's More button on Home (5 December 2026): Up Next. One
/// small button beside the title, as in Apple Music's player, so Home keeps
/// its one remote and someone who never opens it sees nothing new.
struct SongMenu: View {
    let showUpNext: () -> Void

    var body: some View {
        Menu {
            Button("Up Next", systemImage: "list.bullet", action: showUpNext)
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
        .accessibilityHint("Up Next.")
    }
}
