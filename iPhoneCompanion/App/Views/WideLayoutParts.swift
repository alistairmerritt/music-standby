import StandByKit
import SwiftUI

/// The parts Home's wider layouts add to the column's (14 December 2026).

/// The directions explored for the wider layouts (14 December 2026): A,
/// the artwork beside the player, was chosen, and C is A with room for
/// more. B stays for comparison, in development builds only:
/// `-wideDirection immersive`.
enum WideDirection {
    case artworkLed, immersive

    static var current: WideDirection {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("immersive") { return .immersive }
        #endif
        return .artworkLed
    }
}

/// Whether an iPhone on its side shows the artwork beside the song (on, by
/// default) or only the song, centred (14 December 2026, from review).
enum LandscapeArtwork {
    static let key = "landscapeArtwork"
    static let standard = true
}

/// The other device's session as a small button, in the label's row on an
/// iPhone on its side and in Full Screen: its cover, dimmed while it's
/// paused, and its device. It opens what the row would: the Mac's player,
/// or Apple Music. Opening it never plays or moves anything.
struct SessionChip: View {
    let session: DeviceSession
    let artwork: CGImage?
    let symbol: String
    let action: () -> Void
    @ScaledMetric(relativeTo: .subheadline) private var scale: CGFloat = 1

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                // Nothing animates: Full Screen may be left on for hours, and
                // a repeating waveform here kept the CPU busy (6.5% against
                // 1.2% upright, in the simulator, 14 December 2026).
                Artwork(image: artwork, size: 26 * min(scale, 1.4), cornerRadius: 5)
                    .opacity(session.isPlaying ? 1 : 0.5)
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.leading, 5)
            .padding(.trailing, 12)
            .frame(height: 36 * min(scale, 1.4))
            .background { Capsule().fill(.clear).glassEffect(.regular, in: .capsule) }
            .padding(.vertical, max(0, (44 - 36 * min(scale, 1.4)) / 2))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // The button's own label, so VoiceOver finds one button, not a
        // second one named for the device's symbol (found on an iPhone,
        // 14 December 2026).
        .accessibilityLabel("\(session.label): \(session.track.title), \(session.track.artist)")
    }
}

/// A symbol in a round Liquid Glass button, as the Settings capsule is drawn.
struct RoundGlassButton: View {
    let symbol: String
    let label: String
    /// 36 in the top row, beside the Settings capsule; 44 beside Continue's
    /// pills, so the row is one height.
    var diameter: CGFloat = 36
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        let size = diameter * min(scale, 1.4)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: size, height: size)
                .background { Circle().fill(.clear).glassEffect(.regular, in: .circle) }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Full Screen's dimming (14 December 2026): after `DisplayDimming.after`
/// untouched, Home is drawn darker; the screen's own brightness is never
/// changed. The first touch only brings it back, so it can't skip a song by
/// accident. One wait per touch: nothing runs on a timer.
struct FullScreenDimming: ViewModifier {
    let isOn: Bool
    @Binding var lastTouch: Date
    @Binding var dimmed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            // Any touch, buttons included, restarts the wait.
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in touched() }, isEnabled: isOn && !dimmed)
            .overlay {
                if isOn, dimmed {
                    Color.black.opacity(1 - DisplayDimming.level)
                        .ignoresSafeArea()
                        .contentShape(.rect)
                        .onTapGesture { touched() }
                        .accessibilityLabel("Dimmed")
                        .accessibilityHint("Tap to brighten.")
                        .accessibilityAddTraits(.isButton)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? .linear(duration: 0.2) : .easeInOut(duration: dimmed ? 1.2 : 0.3), value: dimmed)
            .task(id: TaskKey(isOn: isOn, lastTouch: lastTouch, active: phase == .active)) {
                guard isOn, phase == .active else { dimmed = false; return }
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                dimmed = DisplayDimming.isDimmed(lastTouch: lastTouch, now: Date(), enabled: isOn, after: delay)
            }
    }

    /// `-dimAfter 5` in development builds, to see it without waiting.
    private var delay: TimeInterval {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-dimAfter"), arguments.count > at + 1,
           let seconds = TimeInterval(arguments[at + 1]) { return seconds }
        #endif
        return DisplayDimming.after
    }

    private struct TaskKey: Equatable {
        var isOn: Bool
        var lastTouch: Date
        var active: Bool
    }

    private func touched() {
        lastTouch = Date()
        dimmed = false
    }
}
