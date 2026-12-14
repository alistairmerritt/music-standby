import StandByKit
import SwiftUI
import UIKit
import WidgetKit

// The Mac Playback widget's large size (14 December 2026): the Mac's song,
// with a Play or Pause pill, over the first songs of its Up Next, each with
// a round play button. Laid out as Apple Music's large widget, measured on
// an iPhone 15 Pro (`References/widgets-13-dec`): a lighter band behind the
// song at the top, a 104-point cover, then rows like Music's Recently
// Played, 50-point covers 62.4 points apart. The queue is only ever the one
// that follows the Mac's current song, while that's current: never an old
// one (`WidgetSnapshot.upNext(at:)`).

enum UpNextLayout {
    static let artwork: CGFloat = 104
    /// The band ends this far below the cover, as Music's does.
    static let bandBelowArtwork: CGFloat = 12
    /// Music's band: the base colour with about 5.5 % white over it.
    static let bandLift = 0.055
    /// The content's top margin on the reference Home Screen, for drawing
    /// outside a widget, where the system's margins aren't known.
    static let referenceTopMargin: CGFloat = 18
    static let rowCover: CGFloat = 50
    static let rowGap: CGFloat = 12.4
    static let rowButton: CGFloat = 27.5
    static let roundFill = Color.white.opacity(0.15)
    static let headingAbove: CGFloat = 25
    static let headingBelow: CGFloat = 8
    /// The heading's caption2 line, about.
    static let headingHeight: CGFloat = 13

    static func bandHeight(topMargin: CGFloat) -> CGFloat {
        (topMargin > 0 ? topMargin : referenceTopMargin) + artwork + bandBelowArtwork
    }

    /// How many rows fit in `height` of content: three on an iPhone 15 Pro,
    /// fewer on a smaller Home Screen rather than a clipped row.
    /// A point or two short is allowed: the last row's gap below isn't drawn,
    /// and the heading's line is a little under `headingHeight`.
    static func rowsFitting(contentHeight height: CGFloat) -> Int {
        let below = height - artwork - headingAbove - headingHeight - headingBelow
        return max(0, min(WidgetUpNext.shown, Int(((below + rowGap + 2) / (rowCover + rowGap)).rounded(.down))))
    }
}

/// The widget's background: the artwork's colour, with Music's lighter band
/// behind the song in the large size. It's the container background, so the
/// system removes both in the tinted and clear appearances.
struct MacPlaybackBackground: View {
    let tint: ArtworkTint?
    var familyOverride: WidgetFamily?
    @Environment(\.widgetFamily) private var environmentFamily
    @Environment(\.widgetContentMargins) private var margins

    var body: some View {
        WidgetTintBackground(tint: tint)
            .overlay(alignment: .top) {
                if (familyOverride ?? environmentFamily) == .systemLarge {
                    Color.white.opacity(UpNextLayout.bandLift)
                        .frame(height: UpNextLayout.bandHeight(topMargin: margins.top))
                }
            }
    }
}

struct MacPlaybackLargeView: View {
    let entry: MusicWidgetEntry

    private var phase: WidgetPhase { entry.phase }

    var body: some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 0) {
                header
                upNext(rows: UpNextLayout.rowsFitting(contentHeight: proxy.size.height))
                Spacer(minLength: 0)
            }
        }
        .dynamicTypeSize(...WidgetDesign.largestType)
    }

    // MARK: The song

    private var header: some View {
        HStack(alignment: .center, spacing: WidgetDesign.columnSpacing) {
            WidgetArtwork(image: entry.artwork, side: UpNextLayout.artwork, greyed: phase == .onIPhone)
                .invalidatableContent()
            VStack(alignment: .leading, spacing: 0) {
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
                    Text(entry.snapshot?.title ?? entry.emptyTitle)
                        .font(WidgetDesign.mediumTitle)
                        .foregroundStyle(WidgetDesign.primary)
                    if entry.hasSong {
                        Text(entry.snapshot?.artist ?? "")
                            .font(WidgetDesign.mediumSubtitle)
                            .foregroundStyle(WidgetDesign.secondary)
                    }
                }
                .lineLimit(1)
                .invalidatableContent()
                .accessibilityElement(children: .combine)
                pill
                    .padding(.top, WidgetDesign.buttonGap)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: UpNextLayout.artwork)
        .overlay(alignment: .topTrailing) {
            WidgetDeviceSymbol(phase: phase)
                .offset(x: 3, y: -3)
                .invalidatableContent()
        }
    }

    /// Music's single pill, for the Mac: Pause or Play, as the Mac was last
    /// known; while that's no longer known, either, since the tap reads the
    /// Mac first. Try Again while the Mac is away; nothing without a song.
    @ViewBuilder private var pill: some View {
        switch phase {
        case .notPaired, .nothingPlaying:
            EmptyView()
        case .macAway:
            Button(intent: MacCheckAgainIntent()) {
                WidgetPillLabel(symbol: "arrow.clockwise", text: "Try Again")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Check the Mac again")
        case .playing:
            Button(intent: MacPlayPauseIntent()) { WidgetPillLabel(symbol: "pause.fill", text: "Pause") }
                .buttonStyle(.plain)
                .accessibilityLabel("Pause on Mac")
        case .lastKnown:
            Button(intent: MacPlayPauseIntent()) { WidgetPillLabel(symbol: "playpause.fill", text: "Play or Pause") }
                .buttonStyle(.plain)
                .accessibilityLabel("Play or Pause on Mac")
        default:
            Button(intent: MacPlayPauseIntent()) { WidgetPillLabel(symbol: "play.fill", text: "Play") }
                .buttonStyle(.plain)
                .accessibilityLabel("Play on Mac")
        }
    }

    // MARK: Up Next

    /// The queue's rows, or a line saying why there are none.
    @ViewBuilder private func upNext(rows: Int) -> some View {
        if let message = emptyMessage {
            if entry.hasSong {
                heading
            }
            Text(message)
                .font(.subheadline)
                .foregroundStyle(WidgetDesign.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .invalidatableContent()
        } else if let queue = entry.upNext, rows > 0 {
            heading
            VStack(alignment: .leading, spacing: UpNextLayout.rowGap) {
                ForEach(queue.songs.prefix(rows), id: \.position) { song in
                    UpNextRow(song: song, cover: entry.queueCovers[song.position], playable: queue.takesCommands)
                }
            }
        }
    }

    private var heading: some View {
        Text("Up Next")
            .font(WidgetDesign.label)
            .textCase(.uppercase)
            .foregroundStyle(WidgetDesign.secondary)
            .padding(.top, UpNextLayout.headingAbove)
            .padding(.bottom, UpNextLayout.headingBelow)
            .accessibilityAddTraits(.isHeader)
    }

    /// Why there's no queue to show, if there isn't one: only the Mac's
    /// current queue is ever shown.
    private var emptyMessage: String? {
        switch phase {
        case .notPaired: return "Pair with your Mac in Second Chair."
        case .nothingPlaying: return "Nothing is playing on your Mac."
        case .onIPhone: return "The music is on this \(ThisDevice.name) now."
        case .lastKnown: return "Your Mac’s Up Next shows here while it’s playing."
        case .macAway: return "Your Mac’s Up Next shows here when it’s connected."
        case .playing, .paused:
            guard let queue = entry.upNext else { return "Up Next isn’t available right now." }
            if !queue.readable { return "Connect Second Chair on your Mac to Music to see Up Next." }
            return queue.songs.isEmpty ? "Nothing is queued on your Mac." : nil
        }
    }
}

/// One song in Up Next, as a row of Music's Recently Played: its cover, its
/// name and artist, and a round play button when the Mac takes it.
struct UpNextRow: View {
    let song: WidgetUpNext.Song
    let cover: UIImage?
    let playable: Bool

    var body: some View {
        HStack(spacing: 13) {
            WidgetArtwork(image: cover, side: UpNextLayout.rowCover)
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title)
                    .font(.subheadline)
                    .foregroundStyle(WidgetDesign.primary)
                Text(song.artist)
                    .font(.subheadline)
                    .foregroundStyle(WidgetDesign.secondary)
            }
            .lineLimit(1)
            .invalidatableContent()
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if playable {
                // No invalidatableContent() in a button's label: a tap then
                // reached the widget instead (13 December 2026).
                Button(intent: MacPlayUpNextSongIntent(song: song)) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(WidgetDesign.primary)
                        .frame(width: UpNextLayout.rowButton, height: UpNextLayout.rowButton)
                        .background(UpNextLayout.roundFill, in: .circle)
                        .frame(width: UpNextLayout.rowCover, height: UpNextLayout.rowCover, alignment: .trailing)
                        .contentShape(.rect)
                        .widgetAccentable()
                }
                .buttonStyle(.plain)
                .padding(.trailing, -5)
                .accessibilityLabel("Play \(song.title) on Mac")
            }
        }
        .frame(height: UpNextLayout.rowCover)
    }
}
