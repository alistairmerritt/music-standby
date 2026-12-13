import StandByKit
import SwiftUI

// Home's two sessions (14 December 2026, adaptive listening). The one that
// leads takes the player's place; the other is a compact row below it, the
// way Apple Music's mini player stands for what's playing.

/// This iPhone's song, leading: in the Mac's song's place, the same size,
/// with where it's playing above the title.
struct PhoneSessionHeader: View {
    let session: DeviceSession
    let artwork: CGImage?
    @Environment(\.homeSpacing) private var spacing

    var body: some View {
        SongBlock(artwork: artwork, artworkSize: spacing.artwork, title: session.track.title, artist: session.track.artist,
                  album: session.track.album,
                  label: StatusCapsule(symbol: "iphone", text: session.label, style: .plain, heightOf: SongBlock.sessionWords))
    }
}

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

/// The Mac's session below this iPhone's: opens the Mac's own player, as it
/// is on Home when the Mac leads. Opening it plays, pauses and moves nothing.
struct MacSessionRow: View {
    let session: DeviceSession
    let artwork: CGImage?
    /// The connection, for the row's words while the Mac is away.
    let connection: ConnectionState
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            SessionRow(session: session, artwork: artwork, status: status, symbol: "laptopcomputer") {
                Image(systemName: "chevron.up")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows your Mac’s player.")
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

/// This iPhone's session below the Mac's, while both play: Apple Music has
/// its controls, so the row opens it.
struct PhoneSessionRow: View {
    let session: DeviceSession
    let artwork: CGImage?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            openURL(SystemMusicPhonePlayer.appURL)
        } label: {
            SessionRow(session: session, artwork: artwork, status: session.label, symbol: "iphone") {
                Image(systemName: "arrow.up.forward.app")
                    .font(.body)
                    .foregroundStyle(.tint)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens Apple Music.")
    }
}

/// The Mac's player in a sheet, while this iPhone's session leads: the same
/// panel Home shows when the Mac leads, its controls and all, over the
/// Mac's artwork.
struct MacSessionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let attributes: MacPlaybackAttributes?
    let mode: NowPlayingMode
    let songActions: SongActions
    let liveWording: MacSessionWording
    let attentionCard: AnyView?
    @State private var showsUpNext = false
    @State private var contentHeight: CGFloat = 480

    var body: some View {
        NavigationStack {
            ScrollView {
                NowPlayingPanel(attributes: attributes, mode: mode, songActions: songActions,
                                showUpNext: mode == .live ? { showsUpNext = true } : nil,
                                attentionCard: attentionCard, liveWording: liveWording)
                    .environment(\.homeSpacing, HomeSpacing(compact: false, extra: 0))
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.height(contentHeight + 64), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground {
            HomeBackground(artwork: model.artwork, style: HomeBackground.style)
        }
        .environment(\.colorScheme, model.artwork != nil && HomeBackground.style != .none ? .dark : colorScheme)
        .sheet(isPresented: $showsUpNext) {
            UpNextSheet(songActions: songActions).preferredColorScheme(.dark)
        }
    }

    @Environment(\.colorScheme) private var colorScheme
}
