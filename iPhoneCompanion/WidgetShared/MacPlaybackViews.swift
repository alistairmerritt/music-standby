import StandByKit
import SwiftUI
import UIKit
import WidgetKit

// The Mac Playback widget's views (13 December 2026): a remote for the Mac's
// music from the Home Screen. It controls the Mac where it plays, and never
// moves the music: that's Continue Listening's job, and the two look alike
// but act differently (transport glyphs here, a Continue pill there).
// Shared so the app can draw them for review (`-widgetPreview`).

struct MacPlaybackView: View {
    let entry: MusicWidgetEntry
    var familyOverride: WidgetFamily?
    @Environment(\.widgetFamily) private var environmentFamily
    private var family: WidgetFamily { familyOverride ?? environmentFamily }

    private var snapshot: WidgetSnapshot? { entry.snapshot }
    private var phase: WidgetPhase { entry.phase }

    var body: some View {
        Group {
            switch family {
            case .systemLarge: MacPlaybackLargeView(entry: entry)
            case .systemMedium: medium
            default: small
            }
        }
        .dynamicTypeSize(...WidgetDesign.largestType)
    }

    // MARK: Small

    private var small: some View {
        GeometryReader { proxy in
            let side = (proxy.size.height * WidgetDesign.smallArtworkShare).rounded()
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    WidgetArtwork(image: entry.artwork, side: side)
                        .invalidatableContent()
                    Spacer(minLength: 4)
                    WidgetDeviceSymbol(phase: phase)
                        .invalidatableContent()
                }
                Spacer(minLength: 2)
                VStack(alignment: .leading, spacing: 0) {
                    Text(snapshot?.title ?? entry.emptyTitle)
                        .font(WidgetDesign.smallTitle)
                        .foregroundStyle(WidgetDesign.primary)
                    if let note = entry.note {
                        WidgetNoteText(note: note, font: WidgetDesign.smallSubtitle)
                    } else {
                        Text(smallSecondary)
                            .font(WidgetDesign.smallSubtitle)
                            .foregroundStyle(WidgetDesign.secondary)
                    }
                }
                .lineLimit(1)
                .invalidatableContent()
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilityText)
                if entry.hasSong {
                    Spacer(minLength: 2)
                    controls(compact: true)
                        .frame(height: WidgetDesign.buttonHeight)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Medium

    private var medium: some View {
        GeometryReader { proxy in
            HStack(alignment: .top, spacing: WidgetDesign.columnSpacing) {
                WidgetArtwork(image: entry.artwork, side: proxy.size.height)
                    .invalidatableContent()
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        WidgetDeviceSymbol(phase: phase)
                            .invalidatableContent()
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 0) {
                        if let note = entry.note {
                            WidgetNoteText(note: note, font: WidgetDesign.label)
                                .textCase(.uppercase)
                        } else {
                            Text(phase.label)
                                .font(WidgetDesign.label)
                                .textCase(.uppercase)
                                .foregroundStyle(WidgetDesign.secondary)
                        }
                        Text(snapshot?.title ?? entry.emptyTitle)
                            .font(WidgetDesign.mediumTitle)
                            .foregroundStyle(WidgetDesign.primary)
                        if entry.hasSong {
                            Text(snapshot?.artist ?? "")
                                .font(WidgetDesign.mediumSubtitle)
                                .foregroundStyle(WidgetDesign.secondary)
                        }
                    }
                    .lineLimit(1)
                    .invalidatableContent()
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(accessibilityText)
                    if entry.hasSong {
                        controls(compact: false)
                            .frame(height: WidgetDesign.buttonHeight)
                            .padding(.top, WidgetDesign.buttonGap)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Parts

    private var smallSecondary: String {
        guard let snapshot, snapshot.title != nil else { return entry.emptySubtitle }
        switch phase {
        case .lastKnown, .macAway: return phase.label
        default: return snapshot.artist ?? ""
        }
    }

    private var accessibilityText: String {
        guard let snapshot, let title = snapshot.title else { return "\(entry.emptyTitle), \(entry.emptySubtitle)" }
        return [phase.label, title, snapshot.artist].compactMap { $0 }.joined(separator: ", ")
    }

    /// Previous, play or pause, and next, as plain glyphs: no capsule round
    /// each. With the Mac away, one Try Again instead, since nothing would
    /// reach it; with no song, nothing.
    @ViewBuilder private func controls(compact: Bool) -> some View {
        switch phase {
        case .notPaired, .nothingPlaying:
            Color.clear
        case .macAway:
            Button(intent: MacCheckAgainIntent()) {
                WidgetPillLabel(symbol: "arrow.clockwise", text: "Try Again")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Check the Mac again")
        default:
            MacTransport(phase: phase, snapshot: snapshot, compact: compact)
        }
    }
}

/// The three transport buttons. In the small size they span the width,
/// the outer two on the content edges; in the medium they sit under the
/// text, from its leading edge, as Music's Play button does.
struct MacTransport: View {
    let phase: WidgetPhase
    let snapshot: WidgetSnapshot?
    let compact: Bool

    /// Play or pause as the Mac was last known; while that's no longer
    /// known, the glyph that says either: the tap reads the Mac first.
    private var playSymbol: String {
        switch phase {
        case .playing: "pause.fill"
        case .lastKnown: "playpause.fill"
        default: "play.fill"
        }
    }

    private var playLabel: String {
        switch phase {
        case .playing: "Pause on Mac"
        case .lastKnown: "Play or Pause on Mac"
        default: "Play on Mac"
        }
    }

    private var playSize: CGFloat { compact ? 19 : 22 }
    private var skipSize: CGFloat { compact ? 15 : 17 }
    private var hitWidth: CGFloat { compact ? 38 : 44 }

    var body: some View {
        HStack(spacing: 0) {
            Button(intent: MacPreviousTrackIntent()) {
                glyph("backward.fill", size: skipSize, alignment: compact ? .leading : .center)
            }
            .disabled(snapshot?.canGoPrevious == false)
            .opacity(snapshot?.canGoPrevious == false ? 0.35 : 1)
            .accessibilityLabel("Previous Song on Mac")
            if compact { Spacer(minLength: 0) }
            // No invalidatableContent() in a button's label: with it, a tap
            // on the button reached the widget instead and opened the app
            // (seen in the simulator, 13 December 2026). The lines above
            // carry the pending state.
            Button(intent: MacPlayPauseIntent()) {
                glyph(playSymbol, size: playSize, alignment: .center)
            }
            .accessibilityLabel(playLabel)
            if compact { Spacer(minLength: 0) }
            Button(intent: MacNextTrackIntent()) {
                glyph("forward.fill", size: skipSize, alignment: compact ? .trailing : .center)
            }
            .disabled(snapshot?.canGoNext == false)
            .opacity(snapshot?.canGoNext == false ? 0.35 : 1)
            .accessibilityLabel("Next Song on Mac")
        }
        .buttonStyle(.plain)
        .foregroundStyle(WidgetDesign.primary)
        // The medium's glyphs start at the text's edge, as the pill does.
        // (backward.fill's ink is about 1.4 times its point size wide.)
        .padding(.leading, compact ? 0 : -(hitWidth - skipSize * 1.4) / 2)
    }

    private func glyph(_ name: String, size: CGFloat, alignment: Alignment) -> some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .semibold))
            .frame(width: hitWidth, height: WidgetDesign.buttonHeight + 6, alignment: alignment)
            .contentShape(.rect)
            .widgetAccentable()
    }
}
