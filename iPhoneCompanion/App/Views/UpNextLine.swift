import StandByKit
import SwiftUI

/// What the Mac plays next, under the volume; tapping it opens the queue
/// (7 December 2026; Up Next was in the song's ••• menu). The Mac is often
/// across the room, so the next song is worth seeing at a glance.
///
/// 8 December 2026: three lines, the song leading: a small "Up Next", the
/// next song's title (up to two lines) and its artist. Under Repeat One the
/// song playing, with "Repeat One" in the artist's place. With no song to
/// name, a short state in the title's place, keeping the row's height; the
/// Queue explains it. It reads the queue the Queue shows, so the two agree
/// as soon as Shuffle, Repeat, Clear or a tapped song changes it
/// (`UpNextSummary`).
struct UpNextLine: View {
    let action: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var iconSize: CGFloat = 16
    /// The song whose queue didn't come within `UpNextSummary.patience`.
    /// By song, so the next one doesn't start out "unavailable".
    @State private var timedOutTrackID: String?
    /// The Mac hadn't sent Up Next once by then: a Mac from before Up Next,
    /// which never will, so its next songs don't wait.
    @State private var macNeverSent = false

    private var waitedTooLong: Bool {
        (timedOutTrackID != nil && timedOutTrackID == model.macTrack?.id) || (macNeverSent && !model.macSendsUpNext)
    }

    private var summary: UpNextSummary {
        #if DEBUG
        switch HomeScreenshot.upNextState {
        case "loading": return .loading
        case "unavailable": return .unavailable
        case "empty": return .empty
        case "repeatOne": return .repeatOne(title: model.macTrack?.title ?? "")
        default: break
        }
        #endif
        return model.upNextSummary(waitedTooLong: waitedTooLong)
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 0) {
                Image(systemName: "list.bullet")
                    .font(.system(size: min(iconSize, 24), weight: .medium))
                    .foregroundStyle(.secondary)
                    // 18 points, or the glyph's width at large text sizes:
                    // the text then starts where the volume's track does.
                    .frame(minWidth: 18, alignment: .leading)
                    .padding(.trailing, 10)
                lines
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 12)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(summary.spokenText)
        .accessibilityHint("Shows your Mac’s queue.")
        // The wait is for this song's queue: a new song starts it again.
        .task(id: WaitKey(trackID: model.macTrack?.id, waiting: model.upNextSummary() == .loading)) {
            guard model.upNextSummary() == .loading else { return }
            try? await Task.sleep(for: UpNextSummary.patience)
            guard !Task.isCancelled else { return }
            timedOutTrackID = model.macTrack?.id
            if !model.macSendsUpNext { macNeverSent = true }
        }
    }

    private struct WaitKey: Equatable {
        var trackID: String?
        var waiting: Bool
    }

    @ViewBuilder private var lines: some View {
        let titleLines = typeSize.isAccessibilitySize ? 3 : 2
        VStack(alignment: .leading, spacing: 2) {
            Text("Up Next")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            switch summary {
            case .song(let title, let artist):
                songTitle(title, lines: titleLines)
                if !artist.isEmpty {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            case .repeatOne(let title):
                songTitle(title, lines: titleLines)
                Text("Repeat One")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            case .loading, .empty, .unavailable:
                // Two lines kept, so the row keeps a song's height.
                Text(summary.note ?? "")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: summary)
    }

    private func songTitle(_ title: String, lines: Int) -> some View {
        Text(title)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(lines)
            // A title that nearly fits one line otherwise truncates at large
            // text sizes instead of wrapping.
            .fixedSize(horizontal: false, vertical: true)
    }
}
