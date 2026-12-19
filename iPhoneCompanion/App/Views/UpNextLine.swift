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
///
/// 19 December 2026: the queue's icon and the chevron are on the title's
/// first line, so a title that takes two moves neither.
struct UpNextLine: View {
    let action: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var iconSize: CGFloat = 16
    /// The icon's column, shared with the volume's speaker, so the volume's
    /// line and these words start on one line.
    static let column: CGFloat = 28, widestColumn: CGFloat = 40
    @ScaledMetric(relativeTo: .subheadline) private var iconColumn: CGFloat = UpNextLine.column
    /// Half a capital's height, in the title's size.
    @ScaledMetric(relativeTo: .callout) private var capMiddle: CGFloat = 5.6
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
            HStack(alignment: .nextTitle, spacing: 0) {
                Image(systemName: "list.bullet")
                    .font(.system(size: min(iconSize, 24), weight: .medium))
                    .secondInk()
                    // Two points out, past the symbol's own margin: onto the
                    // artwork's edge, as the speaker above it is.
                    .offset(x: -2)
                    .frame(minWidth: min(iconColumn, Self.widestColumn), alignment: .leading)
                    .alignmentGuide(.nextTitle) { $0[VerticalAlignment.center] }
                lines
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .markInk()
                    .padding(.leading, 12)
                    .alignmentGuide(.nextTitle) { $0[VerticalAlignment.center] }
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
        VStack(alignment: .leading, spacing: 3) {
            Text("Up Next").eyebrow()
            // One song's words give way to the next's, together.
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    switch summary {
                    case .song(let title, let artist):
                        songTitle(title, lines: titleLines)
                        if !artist.isEmpty { quietLine(artist) }
                    case .repeatOne(let title):
                        songTitle(title, lines: titleLines)
                        quietLine("Repeat One")
                    case .loading, .empty, .unavailable:
                        // Two lines kept, so the row keeps a song's height.
                        Text(summary.note ?? "")
                            .font(.callout)
                            .secondInk()
                            .lineLimit(2, reservesSpace: true)
                            .alignmentGuide(.nextTitle) { $0[.firstTextBaseline] - capMiddle }
                    }
                }
                .id(summary.spokenText)
                .transition(.giveWay)
            }
        }
        .multilineTextAlignment(.leading)
        .animation(.smooth(duration: 0.45), value: summary)
    }

    private func quietLine(_ text: String) -> some View {
        Text(text).font(.subheadline).secondInk().lineLimit(1)
    }

    private func songTitle(_ title: String, lines: Int) -> some View {
        Text(title)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(lines)
            // A title that nearly fits one line otherwise truncates at large
            // text sizes instead of wrapping.
            .fixedSize(horizontal: false, vertical: true)
            .alignmentGuide(.nextTitle) { $0[.firstTextBaseline] - capMiddle }
    }
}

private extension VerticalAlignment {
    private enum NextTitle: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }
    /// The middle of the capitals on the next song's first line.
    static let nextTitle = VerticalAlignment(NextTitle.self)
}
