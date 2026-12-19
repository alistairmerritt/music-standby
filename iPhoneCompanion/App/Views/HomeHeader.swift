import StandByKit
import SwiftUI
import UIKit

/// Home's header (8 December 2026): "Second Chair" as a large title, with a
/// small capsule on its right holding the Mac's connection and Settings.
/// Home has no bar of its own; the header scrolls with Home.
struct HomeTitleRow: View {
    let connection: ConnectionState
    let isDemo: Bool
    let openSettings: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    /// A step under a large title's 34, so the song leads (19 December 2026,
    /// from review).
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 30

    var body: some View {
        HStack(alignment: .capMiddle, spacing: 12) {
            Text("Second Chair")
                .font(.system(size: titleSize, weight: .bold))
                .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.8)
                .accessibilityAddTraits(.isHeader)
                // The capsule's middle on the middle of the capitals, as
                // App Store's Today puts its account button.
                .alignmentGuide(.capMiddle) { d in
                    d[.firstTextBaseline] - UIFont.systemFont(ofSize: titleSize, weight: .bold).capHeight / 2
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            StatusSettingsCapsule(connection: connection, isDemo: isDemo, besideTitle: true, action: openSettings)
                .fixedSize()
                .alignmentGuide(.capMiddle) { d in d[VerticalAlignment.center] }
        }
    }
}

extension VerticalAlignment {
    private enum CapMiddle: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] }
    }

    /// The middle of a line's capital letters.
    static let capMiddle = VerticalAlignment(CapMiddle.self)
}

/// The Mac's connection, then the Settings cog, in one Liquid Glass capsule.
/// The whole capsule is one button, which opens Settings; Settings names the
/// Mac and says more. Its size never changes: the connection shows in a slot
/// of its own before the cog, which stays put.
///
/// The slot says how the connection is, never whether music plays:
/// - connected: a green dot;
/// - connecting or reconnecting: a small orange spinner;
/// - the Mac asleep, or not connected on purpose (unpaired, before the
///   first connection: a lost network shows as reconnecting): grey;
/// - the Mac unavailable, Second Chair quit on it, or can't connect: red;
/// - the demo: a neutral dot.
///
/// With Differentiate Without Colour each has its own shape too. The card
/// below the song explains any problem in words.
struct StatusSettingsCapsule: View {
    let connection: ConnectionState
    let isDemo: Bool
    /// Beside Home's title, two points shorter than in a row of round
    /// buttons, to go with it.
    var besideTitle = false
    let action: () -> Void
    @Environment(\.accessibilityDifferentiateWithoutColor) private var withoutColour

    enum Indicator: Equatable {
        case connected, working, asleep, off, problem, demo
    }

    static func indicator(for connection: ConnectionState, isDemo: Bool) -> Indicator {
        if isDemo { return .demo }
        return switch connection {
        case .connected: .connected
        case .connecting, .reconnecting: .working
        case .macOffline(_, away: .asleep): .asleep
        // Only unpairing or the first moments before connecting: a network
        // that drops shows as reconnecting.
        case .disconnected: .off
        case .macOffline, .failed: .problem
        }
    }

    private var indicator: Indicator { Self.indicator(for: connection, isDemo: isDemo) }

    /// Said after "Settings" by VoiceOver.
    static func stateText(for connection: ConnectionState, isDemo: Bool) -> String {
        if isDemo { return "Demo Mac" }
        return switch connection {
        case .connected: "Mac connected"
        case .connecting: "Connecting to Mac"
        case .reconnecting: "Reconnecting to Mac"
        case .macOffline(_, away: .asleep): "Mac asleep"
        case .macOffline: "Mac unavailable"
        case .disconnected: "Not connected"
        case .failed: "Can’t connect"
        }
    }

    /// Text sizes scale the capsule a little, never past 1.6 times.
    private var scale: CGFloat { min(UIFontMetrics(forTextStyle: .body).scaledValue(for: 1), 1.6) }

    var body: some View {
        let height = (besideTitle ? 34 : 36) * scale
        return Button(action: action) {
            HStack(spacing: (besideTitle ? 9 : 10) * scale) {
                mark
                    .frame(width: 8 * scale, height: 8 * scale)
                Image(systemName: "gearshape")
                    .font(.system(size: (besideTitle ? 16.5 : 17) * scale, weight: .regular))
                    .foregroundStyle(.primary.opacity(0.92))
            }
            .padding(.leading, (besideTitle ? 12 : 13) * scale)
            .padding(.trailing, (besideTitle ? 10 : 11) * scale)
            .frame(height: height)
            .background { Capsule().fill(.clear).glassEffect(.regular, in: .capsule) }
            // 44 points to the finger, whatever it is to the eye.
            .padding(.vertical, max(0, (44 - height) / 2))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(.smooth(duration: 0.35), value: indicator)
        .accessibilityLabel("Settings")
        .accessibilityValue(Self.stateText(for: connection, isDemo: isDemo))
        .accessibilityShowsLargeContentViewer {
            Label("Settings", systemImage: "gearshape")
        }
    }

    /// The slot's content. Each change fades; the slot itself never moves.
    @ViewBuilder private var mark: some View {
        ZStack {
            switch indicator {
            case .working:
                ProgressView()
                    .controlSize(.mini)
                    .tint(.orange)
                    .scaleEffect(0.8)
                    .transition(.opacity)
            case .connected:
                Circle().fill(.green).transition(.opacity)
            case .asleep:
                if withoutColour {
                    symbol("moon.fill", .secondary)
                } else {
                    Circle().fill(Color(white: 0.62)).transition(.opacity)
                }
            case .off:
                if withoutColour {
                    // Hollow: nothing's wrong, it just isn't connected.
                    Circle().strokeBorder(Color(white: 0.62), lineWidth: 1.5 * scale).transition(.opacity)
                } else {
                    Circle().fill(Color(white: 0.62)).transition(.opacity)
                }
            case .problem:
                if withoutColour {
                    symbol("exclamationmark", .red)
                } else {
                    Circle().fill(.red).transition(.opacity)
                }
            case .demo:
                Circle().fill(.secondary).transition(.opacity)
            }
        }
        .accessibilityHidden(true)
    }

    /// A glyph in the dot's place, a little larger than the dot so it reads,
    /// centred where the dot is.
    private func symbol(_ name: String, _ style: some ShapeStyle) -> some View {
        Image(systemName: name)
            .font(.system(size: 10 * scale, weight: .heavy))
            .foregroundStyle(style)
            .fixedSize()
            .transition(.opacity)
    }
}
