import StandByKit
import SwiftUI

// Home's two sessions (14 December 2026, adaptive listening). The one that
// leads takes the player (`NowPlayingPanel`, for either device); the other
// is a compact row below it, the way Apple Music's mini player stands for
// what's playing.

/// The session that doesn't lead, as one card: its cover, where and how it
/// is, its song. It opens the session's player, upwards; looking at it never
/// touches the music.
///
/// When the other device has the same song as the one above, after a
/// hand-over, it doesn't name the song again: the device's symbol takes the
/// cover's place, with where the song stands there. The card keeps its size
/// (19 December 2026, from review; it was a shorter row), so what's above it
/// never moves. The cover is as tall as the words, with the same margin all
/// round, and its corners follow the card's.
private struct SessionCard: View {
    let session: DeviceSession
    let artwork: CGImage?
    /// The words above the song, where they say more than the label does.
    let status: String
    let symbol: String
    /// The same song as above: what to say instead.
    var sameSong: (title: String, status: String)?
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .subheadline) private var artworkSide: CGFloat = 54

    var body: some View {
        let side = min(artworkSide, 72)
        HStack(spacing: 12) {
            ZStack {
                if sameSong == nil {
                    Artwork(image: artwork, size: side, cornerRadius: 8)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 20))
                        .secondInk()
                        .frame(width: side, height: side)
                        .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 8))
                }
            }
            ZStack(alignment: .leading) {
                // Kept, unseen, for its height.
                VStack(alignment: .leading, spacing: 1) {
                    SessionWords(text: status, symbol: symbol).padding(.bottom, 1)
                    ZStack(alignment: .leading) {
                        lines(session.track.title, session.track.artist.isEmpty ? " " : session.track.artist)
                            .id([session.track.title, session.track.artist])
                            .transition(.giveWay)
                    }
                }
                .opacity(sameSong == nil ? 1 : 0)
                .animation(sameSong == nil ? .easeOut(duration: 0.28).delay(0.09) : .easeOut(duration: 0.12), value: sameSong == nil)
                .accessibilityHidden(sameSong != nil)
                if let sameSong {
                    lines(sameSong.title, sameSong.status).transition(.giveWay)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.up")
                .font(.footnote.weight(.semibold))
                .markInk()
        }
        .padding(10)
        .padding(.trailing, 6)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.065), in: .rect(cornerRadius: 18))
        .contentShape(.rect(cornerRadius: 18))
    }

    private func lines(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail).font(.subheadline).secondInk()
        }
    }
}

/// The Mac's session below this iPhone's: opens the Mac's own player, as it
/// is on Home when the Mac leads. Opening it plays, pauses and moves nothing.
struct MacSessionRow: View {
    let session: DeviceSession
    let artwork: CGImage?
    /// The connection, for the card's words while the Mac is away.
    let connection: ConnectionState
    /// Where the Mac's song is, for the card's other words: shown when this iPhone
    /// has the same song, after a hand-over (14 December 2026, review §5).
    var sameSongPosition: TimeInterval? = nil
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            // The same song as above, so no song again: the Mac's session,
            // and where it stands there. "Mac session", "Paused at 1:12".
            SessionCard(session: session, artwork: artwork, status: status, symbol: "laptopcomputer",
                        sameSong: sameSongPosition.map { ("Mac session", sameSongStatus(at: $0)) })
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows your Mac’s player.")
    }

    private func sameSongStatus(at position: TimeInterval) -> String {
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
    /// Where this iPhone's song is, for the card's other words: shown when the Mac
    /// has the same song, after a hand-over.
    var sameSongPosition: TimeInterval? = nil
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            SessionCard(session: session, artwork: artwork, status: session.label, symbol: ThisDevice.symbol,
                        sameSong: sameSongPosition.map {
                            ("\(ThisDevice.name) session", session.isPlaying ? "Playing" : "Paused at \(Self.time($0))")
                        })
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
    @Environment(\.dynamicTypeSize) private var typeSize
    let artwork: CGImage?
    let songActions: SongActions
    /// The session's song links, whose notices show here too.
    let links: SongLinks
    /// Add to Library's confirmation and alert show here, unless a sheet
    /// over this one has them.
    let feedbackInFront: Bool
    /// The sheet's parts, for `HomeColumn`: the player, then Continue.
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack {
            GeometryReader { screen in
                let size = HomeScreenSize(screen)
                ScrollView {
                    HomeColumn(height: screen.size.height, closes: !typeSize.isAccessibilitySize) { content() }
                        .environment(\.compactHome, size.isShort)
                        .environment(\.songArtworkSize, size.artwork)
                        // On an iPhone on its side the song's lines are links,
                        // the artwork isn't, as on Home there.
                        .environment(\.artworkLinksEnabled, verticalSizeClass != .compact)
                        .environment(\.songLinkSurface, .sheet)
                        // A column, with its words, whichever way Home is held.
                        .environment(\.continueInline, false)
                        .padding(.horizontal, 20)
                }
                .scrollBounceBehavior(.basedOnSize)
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
            NowPlayingPanel(attributes: attributes, mode: mode, songActions: songActions, links: links,
                            showUpNext: mode == .live ? { showsUpNext = true } : nil, isFirst: true,
                            attentionCard: attentionCard, liveWording: liveWording, onTransport: onTransport)
            if let continueArea { continueArea.space(.rest) }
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
            if let attributes, let panel {
                NowPlayingPanel(attributes: attributes, mode: .live, songActions: songActions, links: links, isFirst: true, phone: panel)
            }
            if let continueArea { continueArea.space(.rest) }
        }
        .sheet(item: $runner.libraryPrompt, onDismiss: { runner.libraryPromptClosed() }) { LibraryChoiceSheet(prompt: $0) }
    }
}
