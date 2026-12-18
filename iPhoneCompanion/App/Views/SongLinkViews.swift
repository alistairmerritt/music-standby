import StandByKit
import SwiftUI

// The song's title, artist, album and artwork as links into Apple Music
// (18 December 2026). Nothing new is drawn: no colour, no underline, no
// button. The parts that open something dim while pressed, as Apple's own
// plain buttons do; the rest stay plain text. VoiceOver reads the song as
// one element, as before, with the links as its actions. Long-pressing the
// artwork lists them.

extension EnvironmentValues {
    /// Off where the song is for reading across a room: an iPhone on its
    /// side, and Full Screen, where a tap only wakes the screen.
    @Entry var songLinksEnabled = true
    /// Where a song's lines are shown, so the choice of artists opens where
    /// the artist was tapped: on Home, or in a session's sheet over it.
    @Entry var songLinkSurface = SongLinks.Surface.home
}

/// Dims while pressed, and nothing else.
struct SongLinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.5 : 1)
            .animation(configuration.isPressed ? nil : .easeOut(duration: 0.2), value: configuration.isPressed)
            .contentShape(.rect)
    }
}

/// A part of the song, as a link when it opens something for the song
/// shown; otherwise just as it was.
struct SongLink<Label: View>: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.songLinksEnabled) private var enabled
    @Environment(\.songLinkSurface) private var surface
    let links: SongLinks?
    let trackID: String?
    let target: SongLinkTarget
    @ViewBuilder let label: () -> Label

    var body: some View {
        if enabled, let links, let trackID, links.offers(target, for: trackID) {
            Button {
                Task { await links.open(target, expecting: trackID, from: surface, with: openURL) }
            } label: {
                label()
            }
            .buttonStyle(SongLinkButtonStyle())
        } else {
            label()
        }
    }
}

/// The artwork as a link to where the music plays from, with the song's
/// links in its menu.
struct LinkedArtwork<Content: View>: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.songLinksEnabled) private var enabled
    let links: SongLinks?
    let trackID: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        if enabled, let links, let trackID, links.trackID == trackID, !links.offer.targets.isEmpty {
            SongLink(links: links, trackID: trackID, target: .artwork, label: content)
                .contextMenu { SongLinkMenu(links: links, trackID: trackID) }
        } else {
            content()
        }
    }
}

/// The artwork's menu: the playlist the music plays from, when it's known,
/// then the album and the artist.
struct SongLinkMenu: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.songLinkSurface) private var surface
    let links: SongLinks
    let trackID: String

    var body: some View {
        Section(links.trackTitle ?? "") {
            if let playlist = links.offer.playlist, links.offers(.artwork, for: trackID) {
                Button {
                    open(.artwork)
                } label: {
                    Label(SongLinkWords.action(.artwork, playlist: true), systemImage: SongLinkWords.symbol(.artwork, playlist: true))
                    Text(playlist.name)
                }
            }
            if links.offers(.album, for: trackID) {
                Button(SongLinkWords.action(.album, playlist: false), systemImage: SongLinkWords.symbol(.album, playlist: false)) {
                    open(.album)
                }
            }
            if links.offers(.artist, for: trackID) {
                Button(SongLinkWords.action(.artist, playlist: false), systemImage: SongLinkWords.symbol(.artist, playlist: false)) {
                    open(.artist)
                }
            }
        }
    }

    private func open(_ target: SongLinkTarget) {
        Task { await links.open(target, expecting: trackID, from: surface, with: openURL) }
    }
}

/// The song as one VoiceOver element, saying what it said before, with
/// its links as actions; and the choice of artists for a song by several.
struct SongLinkAccessibility: ViewModifier {
    @Environment(\.openURL) private var openURL
    @Environment(\.songLinksEnabled) private var enabled
    @Environment(\.songLinkSurface) private var surface
    let links: SongLinks?
    let trackID: String?
    /// What VoiceOver reads: the words above the song, the title, the
    /// artist and the album, as it read them combined.
    let spoken: String

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityActions {
                if enabled, let links, let trackID {
                    ForEach(Self.actions(links, trackID: trackID), id: \.self) { target in
                        Button(SongLinkWords.action(target, playlist: target == .artwork)) {
                            Task { await links.open(target, expecting: trackID, from: surface, with: openURL) }
                        }
                    }
                }
            }
            // Only where the artist was tapped, though Home and a sheet over
            // it can both show the same session's song.
            .confirmationDialog(SongLinkWords.chooseArtist, isPresented: choosing, titleVisibility: .visible,
                                presenting: links?.artistChoice) { choice in
                ForEach(choice.artists) { artist in
                    Button(artist.name) { links?.open(artist, with: openURL) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { choice in
                Text(choice.songTitle)
            }
    }

    /// The song, the album and the artist; the playlist when the artwork
    /// opens one (otherwise the artwork is the album again).
    static func actions(_ links: SongLinks, trackID: String) -> [SongLinkTarget] {
        let parts = [SongLinkTarget.song, .album, .artist].filter { links.offers($0, for: trackID) }
        return parts + (links.offer.playlist != nil && links.offers(.artwork, for: trackID) ? [.artwork] : [])
    }

    private var choosing: Binding<Bool> {
        Binding(get: { links?.artistChoice?.surface == surface }, set: { if !$0 { links?.artistChoice = nil } })
    }

    /// The words joined as VoiceOver joins a combined element's.
    static func spoken(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// A tap that opened nothing, said briefly at the foot of the screen, as
/// Add to Library's confirmation is.
struct LinkFeedback: ViewModifier {
    let links: SongLinks
    let isInFront: Bool

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if isInFront, let notice = links.notice {
                    ConfirmationCapsule(text: notice, symbol: "exclamationmark.circle")
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.smooth(duration: 0.35), value: links.notice)
            .sensoryFeedback(.warning, trigger: links.notice) { _, new in isInFront && new != nil }
            .onChange(of: links.notice) { _, new in
                if isInFront, let new { AccessibilityNotification.Announcement(new).post() }
            }
    }
}
