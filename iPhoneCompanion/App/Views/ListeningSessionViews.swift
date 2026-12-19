import StandByKit
import SwiftUI

// Home's two sessions (14 December 2026, adaptive listening). The one that
// leads takes the player (`NowPlayingPanel`, for either device); the other
// is a compact row below it, the way Apple Music's mini player stands for
// what's playing.

/// The session that doesn't lead, as one row: its cover, where and how it
/// is, its song. Looking at it never touches the music.
private struct SessionRow<Trailing: View>: View {
    let session: DeviceSession
    let artwork: CGImage?
    /// The words above the song, where they say more than the label does.
    let status: String
    let symbol: String
    @ViewBuilder let trailing: () -> Trailing
    @ScaledMetric(relativeTo: .subheadline) private var artworkSide: CGFloat = 48

    var body: some View {
        HStack(spacing: 12) {
            Artwork(image: artwork, size: min(artworkSide, 72))
            VStack(alignment: .leading, spacing: 1) {
                Label(status, systemImage: symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(session.track.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(session.track.artist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(10)
        .padding(.trailing, 6)
        .background(.fill.tertiary, in: .rect(cornerRadius: 18))
        .contentShape(.rect(cornerRadius: 18))
    }
}

/// The other device's session, on the same song as the one above (after a
/// hand-over): where it is and where it stands there, not the song again.
private struct SameSongRow: View {
    let symbol: String
    let title: String
    let status: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(status)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            SessionChevron()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .padding(.trailing, 2)
        .background(.fill.tertiary, in: .rect(cornerRadius: 18))
        .contentShape(.rect(cornerRadius: 18))
    }
}

/// A row opens its session's player, upwards.
private struct SessionChevron: View {
    var body: some View {
        Image(systemName: "chevron.up")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
    }
}

/// The Mac's session below this iPhone's: opens the Mac's own player, as it
/// is on Home when the Mac leads. Opening it plays, pauses and moves nothing.
struct MacSessionRow: View {
    let session: DeviceSession
    let artwork: CGImage?
    /// The connection, for the row's words while the Mac is away.
    let connection: ConnectionState
    /// Where the Mac's song is, for the compact row: shown when this iPhone
    /// has the same song, after a hand-over (14 December 2026, review §5).
    var sameSongPosition: TimeInterval? = nil
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            if let sameSongPosition {
                compact(at: sameSongPosition)
            } else {
                SessionRow(session: session, artwork: artwork, status: status, symbol: "laptopcomputer") {
                    SessionChevron()
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows your Mac’s player.")
    }

    /// The same song as above, so no song again: the Mac's session, and
    /// where it stands there. "Mac session", "Paused at 1:12".
    private func compact(at position: TimeInterval) -> some View {
        SameSongRow(symbol: "laptopcomputer", title: "Mac session", status: compactStatus(at: position))
    }

    private func compactStatus(at position: TimeInterval) -> String {
        let time = Duration.seconds(max(0, position)).formatted(.time(pattern: .minuteSecond))
        switch connection {
        case .macOffline(_, away: .asleep): return "Asleep, paused at \(time)"
        case .macOffline: return "Last at \(time)"
        default:
            switch session.freshness {
            case .live: return session.playback == .playing ? "Playing" : "Paused at \(time)"
            case .unconfirmed: return "At \(time)"
            case .stale, .unavailable: return "Last at \(time)"
            }
        }
    }

    /// The label's words, or why the Mac can't be reached.
    private var status: String {
        switch connection {
        case .macOffline(_, away: .asleep): "Mac asleep"
        case .macOffline: "Last played on Mac"
        default: session.label
        }
    }
}

/// This iPhone's session below the Mac's, playing or paused: opens this
/// iPhone's own player, as it is on Home when the iPhone leads, the way the
/// Mac's row opens the Mac's. Opening it plays, pauses and moves nothing
/// (14 December 2026, from review; until then it opened Apple Music, and
/// showed only while this iPhone played).
struct PhoneSessionRow: View {
    let session: DeviceSession
    let artwork: CGImage?
    /// Where this iPhone's song is, for the compact row: shown when the Mac
    /// has the same song, after a hand-over.
    var sameSongPosition: TimeInterval? = nil
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            if let sameSongPosition {
                SameSongRow(symbol: ThisDevice.symbol, title: "\(ThisDevice.name) session",
                            status: session.isPlaying ? "Playing" : "Paused at \(Self.time(sameSongPosition))")
            } else {
                SessionRow(session: session, artwork: artwork, status: session.label, symbol: ThisDevice.symbol) {
                    SessionChevron()
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows this \(ThisDevice.name)’s player.")
    }

    private static func time(_ position: TimeInterval) -> String {
        Duration.seconds(max(0, position)).formatted(.time(pattern: .minuteSecond))
    }
}

/// The other device's player in a sheet, over the session that leads: the
/// same panel Home shows when that device leads, then its Continue, over its
/// artwork. Either session opens and plays on its own (14 December 2026,
/// from review). It fills the screen, as Apple Music's player does, the
/// player at the top and Continue on the floor, as on Home (15 December
/// 2026, from review: it was sized to fit, about half the screen).
private struct SessionSheetFrame<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    let artwork: CGImage?
    let songActions: SongActions
    /// The session's song links, whose notices show here too.
    let links: SongLinks
    /// Add to Library's confirmation and alert show here, unless a sheet
    /// over this one has them.
    let feedbackInFront: Bool
    @ViewBuilder let content: () -> Content
    @State private var viewportHeight: CGFloat = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                content()
                    // The sheet's height, so Continue sits on its floor;
                    // taller than the sheet, it scrolls.
                    .environment(\.sessionSheetHeight, max(0, viewportHeight - 4 - 24))
                    // On an iPhone on its side the song's lines are links,
                    // the artwork isn't, as on Home there.
                    .environment(\.artworkLinksEnabled, verticalSizeClass != .compact)
                    .environment(\.songLinkSurface, .sheet)
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height } action: { _, height in
                viewportHeight = height
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground {
            HomeBackground(artwork: artwork, style: HomeBackground.style)
        }
        .environment(\.colorScheme, artwork != nil && HomeBackground.style != .none ? .dark : colorScheme)
        .modifier(LibraryFeedback(songActions: songActions, isInFront: feedbackInFront))
        .modifier(LinkFeedback(links: links, isInFront: feedbackInFront))
    }
}

private extension EnvironmentValues {
    /// The room inside a session sheet, for its column's floor.
    @Entry var sessionSheetHeight: CGFloat = 0
}

/// The player and Continue in a sheet, spaced as on Home: the player at the
/// top and Continue on the floor.
private struct SessionSheetColumn<Panel: View>: View {
    @Environment(\.sessionSheetHeight) private var height
    let continueArea: AnyView?
    @ViewBuilder let panel: () -> Panel

    var body: some View {
        let spacing = HomeSpacing(compact: false, extra: 0)
        FootAnchoredStack(minHeight: height, minGap: spacing.minAboveContinue) {
            panel()
                .environment(\.homeSpacing, spacing)
            if let continueArea {
                // A column, with its words, whichever way Home is held.
                continueArea.environment(\.continueInline, false)
            }
        }
    }
}

/// The Mac's player in a sheet, while this iPhone's session leads: the same
/// panel Home shows when the Mac leads, its controls and all, over the
/// Mac's artwork.
struct MacSessionSheet: View {
    @Environment(AppModel.self) private var model
    let attributes: MacPlaybackAttributes?
    let mode: NowPlayingMode
    let songActions: SongActions
    /// The Mac's song's links: a tap here opens the Mac's song, whatever
    /// this iPhone plays (18 December 2026).
    let links: SongLinks
    let liveWording: MacSessionWording
    let attentionCard: AnyView?
    /// Each tap on the transport (`NowPlayingPanel.onTransport`).
    var onTransport: ((CommandKind) -> Void)? = nil
    /// Open in Apple Music and Continue on iPhone for the Mac's song, under
    /// its player, as on Home (14 and 19 December 2026, from review).
    var continueArea: AnyView? = nil
    @State private var showsUpNext = false

    var body: some View {
        SessionSheetFrame(artwork: model.artwork, songActions: songActions, links: links, feedbackInFront: !showsUpNext) {
            SessionSheetColumn(continueArea: continueArea) {
                NowPlayingPanel(attributes: attributes, mode: mode, songActions: songActions, links: links,
                                showUpNext: mode == .live ? { showsUpNext = true } : nil,
                                attentionCard: attentionCard, liveWording: liveWording, onTransport: onTransport)
            }
        }
        .sheet(isPresented: $showsUpNext) {
            UpNextSheet(songActions: songActions).preferredColorScheme(.dark)
        }
    }
}

/// This iPhone's player in a sheet, while the Mac's session leads: the same
/// panel Home shows when this iPhone leads (its transport, progress, the
/// system's volume and Add to Library; iOS doesn't let an app read Music's
/// Up Next), then Open in Apple Music and Continue on Mac (14 December 2026,
/// from review).
struct PhoneSessionSheet: View {
    let attributes: MacPlaybackAttributes?
    let panel: PhonePanel?
    let songActions: SongActions
    /// This iPhone's song's links, whatever the Mac plays.
    let links: SongLinks
    /// Home's hand-over, for Continue on Mac's question about the library,
    /// asked over this sheet while it's open.
    @Bindable var runner: ContinueListeningRun
    var continueArea: AnyView? = nil

    var body: some View {
        SessionSheetFrame(artwork: panel?.artwork, songActions: songActions, links: links, feedbackInFront: runner.libraryPrompt == nil) {
            SessionSheetColumn(continueArea: continueArea) {
                if let attributes, let panel {
                    NowPlayingPanel(attributes: attributes, mode: .live, songActions: songActions, links: links, phone: panel)
                }
            }
        }
        .sheet(item: $runner.libraryPrompt, onDismiss: { runner.libraryPromptClosed() }) { LibraryChoiceSheet(prompt: $0) }
    }
}
