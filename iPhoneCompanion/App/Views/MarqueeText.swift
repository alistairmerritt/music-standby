import SwiftUI

/// One line of text at a fixed size that scrolls when it's too long for its
/// space, as Apple Music's player does with a long title (21 December 2026,
/// from review): it rests at the start, scrolls left at an even pace until
/// a second copy, a gap behind, takes its place, then rests again. The far
/// edge fades while there's more to come; the near edge fades only while it
/// moves. Text that fits is ordinary text. Under Reduce Motion it doesn't
/// move: the far edge fades where it's cut.
struct MarqueeText: View {
    let text: String
    let font: Font
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The text's own width, on one line.
    @State private var full: CGFloat = 0
    /// The width it's given.
    @State private var box: CGFloat = 0
    /// When the current text arrived: each new song rests first.
    @State private var start = Date()

    static let gap: CGFloat = 48
    /// Points a second.
    static let speed: CGFloat = 30
    static let rest: TimeInterval = 2.5
    static let fade: CGFloat = 16

    var body: some View {
        let overflows = box > 0 && full > box + 0.5
        Text(text)
            .font(font)
            .lineLimit(1)
            // Laid out as ordinary text, so it takes no more than its space;
            // unseen while the scrolling copy stands in for it.
            .opacity(overflows ? 0 : 1)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { box = $0 }
            .background {
                Text(text).font(font).lineLimit(1).fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { full = $0 }
            }
            .overlay(alignment: .leading) {
                if overflows { scrolling }
            }
            .onChange(of: text) { start = Date() }
    }

    private var scrolling: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let x = reduceMotion ? 0 : offset(at: context.date)
            let distance = full + Self.gap
            // The near edge fades in as it leaves its rest, and out as the
            // second copy arrives there.
            let near = max(0, min(1, x / Self.fade, (distance - x) / Self.fade))
            HStack(spacing: Self.gap) {
                Text(text)
                if !reduceMotion { Text(text) }
            }
            .font(font)
            .lineLimit(1)
            .fixedSize()
            .offset(x: -x)
            .frame(width: box, alignment: .leading)
            .mask(edges(near: near))
        }
        .accessibilityHidden(true)
    }

    private func offset(at date: Date) -> CGFloat {
        let distance = full + Self.gap
        let cycle = Self.rest + Double(distance / Self.speed)
        let t = max(0, date.timeIntervalSince(start)).truncatingRemainder(dividingBy: cycle)
        return t < Self.rest ? 0 : CGFloat(t - Self.rest) * Self.speed
    }

    private func edges(near: CGFloat) -> some View {
        let f = min(0.25, Self.fade / max(box, 1))
        return LinearGradient(stops: [
            .init(color: .black.opacity(1 - near), location: 0),
            .init(color: .black, location: f),
            .init(color: .black, location: 1 - f),
            .init(color: .clear, location: 1),
        ], startPoint: .leading, endPoint: .trailing)
    }
}
