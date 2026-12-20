import StandByKit
import SwiftUI

/// The paired Mac and whether it's reachable, as a card with a coloured
/// pill (21 November 2026, after a widget app Alistair liked). On Home and
/// at the top of Settings. It says only what the connection says: never
/// that the Lock Screen player is showing.
struct ConnectionCard: View {
    let macName: String
    let connection: ConnectionState
    var isDemo = false
    /// On Home, where blue is kept for the one thing to do with the song,
    /// Reconnect is neutral (19 December 2026).
    var isOnHome = false
    /// Inside the Mac's own player on Home (20 December 2026, Direction
    /// E.3): no card of its own, as the player's card holds it.
    var plain = false
    /// Offered when the Mac can't be reached. Nil hides the button.
    var reconnect: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At the largest text sizes the icon goes above the name, so the
        // words get the card's whole width (8 December 2026).
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                                  : AnyLayout(HStackLayout(spacing: 12))
        VStack(alignment: .leading, spacing: 12) {
            layout {
                Image(systemName: "laptopcomputer")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(tone.color)
                    .frame(width: 40, height: 40)
                    .background(tone.color.opacity(0.15), in: .circle)
                    .accessibilityHidden(true)
                // The pill beside the name while the name fits on one line
                // beside it; otherwise under the name, which then takes two
                // lines (8 December 2026). At the largest text sizes, always
                // under (22 November 2026: it squeezed the name to "Mac…").
                if typeSize.isAccessibilitySize {
                    pillUnderName
                } else {
                    ViewThatFits(in: .horizontal) {
                        pillBesideName
                        pillUnderName
                    }
                }
            }
            if needsAttention, let reconnect {
                Button("Reconnect", action: reconnect)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(isOnHome ? Color.primary : nil)
                    .padding(.leading, typeSize.isAccessibilitySize ? 0 : 52)
            }
        }
        .padding(plain ? 0 : 14)
        .background(.fill.quaternary.opacity(plain ? 0 : 1), in: .rect(cornerRadius: 18))
        .accessibilityElement(children: .combine)
        // With the line under the name, which says what to do: the label
        // alone left VoiceOver without it (8 December 2026).
        .accessibilityLabel(detail.map { "\(macName), \(label). \($0)" } ?? "\(macName), \(label)")
    }

    private var pill: some View {
        StatusPill(text: label, color: tone.color, isWorking: tone == .working)
    }

    /// As the card has always been: the name and any detail, the pill on the right.
    private var pillBesideName: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(macName)
                    .font(.headline)
                    .lineLimit(1)
                detailText
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            pill
        }
    }

    private var pillUnderName: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(macName)
                .font(.headline)
                .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                .fixedSize(horizontal: false, vertical: true)
            pill.padding(.top, 4)
            detailText
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Wraps to the card's width. Its ideal width is nothing, so only the
    /// name and the pill decide whether they share a line.
    @ViewBuilder private var detailText: some View {
        if let detail {
            Text(detail)
                .font(.subheadline)
                .secondInk()
                .fixedSize(horizontal: false, vertical: true)
                .frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }

    private enum Tone: Equatable {
        case good, working, problem, neutral

        var color: Color {
            switch self {
            case .good: .green
            case .working: .orange
            case .problem: .red
            case .neutral: .secondary
            }
        }
    }

    private var tone: Tone {
        if isDemo { return .neutral }
        return switch connection {
        case .connected: .good
        case .connecting, .reconnecting: .working
        // A sleeping Mac isn't a fault: grey, with nothing to reconnect.
        case .macOffline(_, away: .asleep): .neutral
        // Nor is not being connected: the app is only ever disconnected on
        // purpose, or for a moment before it connects; a network that drops
        // shows as reconnecting (8 December 2026, with Home's capsule). It
        // can still be reconnected.
        case .disconnected: .neutral
        case .macOffline, .failed: .problem
        }
    }

    private var label: String {
        isDemo ? "Demo" : connection.summary
    }

    private var needsAttention: Bool { tone == .problem || (!isDemo && connection == .disconnected) }

    /// A line under the name, only when there's something to do.
    private var detail: String? {
        if isDemo { return "A simulated Mac" }
        return switch connection {
        case .macOffline(_, away: .asleep): "Second Chair will reconnect when your Mac wakes."
        case .macOffline(_, away: .quit): "Open Second Chair on your Mac."
        case .macOffline: "Wake your Mac and check Second Chair is open on it."
        case .disconnected: "Check this \(ThisDevice.name) is online."
        case .failed(let reason): reason
        case .connected, .connecting, .reconnecting: nil
        }
    }
}

/// "● Connected": a dot and a word on a tinted capsule.
struct StatusPill: View {
    let text: String
    let color: Color
    var isWorking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                // A slow pulse while connecting; still with Reduce Motion.
                .phaseAnimator(isWorking && !reduceMotion ? [1.0, 0.35] : [1.0]) { dot, opacity in dot.opacity(opacity) }
                    animation: { _ in .easeInOut(duration: 0.8) }
            Text(text)
                .font(.footnote.weight(.medium))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.15), in: .capsule)
        .fixedSize()
    }
}
