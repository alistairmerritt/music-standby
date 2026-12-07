import StandByKit
import SwiftUI

/// What the Mac plays next, in one quiet line under the volume; tapping it
/// opens the queue (7 December 2026; Up Next was in the song's ••• menu).
/// The Mac is often across the room, so the next song is worth seeing at a
/// glance. The line is always there, so nothing moves: with no next song to
/// name (nothing queued, or Music on the Mac not connected yet) it says just
/// "Up Next", and the queue says why.
struct UpNextLine: View {
    let upNext: MacUpNext?
    /// The song playing: under Repeat One it's also the one that plays next.
    let currentTitle: String
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.compactHome) private var compact
    @ScaledMetric(relativeTo: .subheadline) private var iconSize: CGFloat = 15

    private var detail: String? { upNext?.nextLine(currentTitle: currentTitle) }

    var body: some View {
        Button(action: action) {
            HStack(alignment: typeSize.isAccessibilitySize ? .firstTextBaseline : .center, spacing: 10) {
                Image(systemName: "list.bullet")
                    .font(.system(size: min(iconSize, 24), weight: .medium))
                if let detail, typeSize.isAccessibilitySize {
                    // At these sizes a line holds only a word or two: the
                    // song takes its own.
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Up Next").fontWeight(.semibold)
                        Text(detail).lineLimit(2)
                    }
                } else if let detail {
                    Text("\(Text("Up Next").fontWeight(.semibold))  \(detail)")
                        .lineLimit(1)
                } else {
                    Text("Up Next").fontWeight(.semibold)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(minHeight: compact ? 34 : 38)
            // 44 points tall to the finger, all of it below the top: above
            // it is the volume's own 44 points, which this mustn't take.
            .contentShape(Rectangle().inset(by: compact ? -5 : -3).offset(y: compact ? 5 : 3))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(detail.map { "Up Next: \($0)" } ?? "Up Next")
        .accessibilityHint("Shows what your Mac plays next.")
    }
}
