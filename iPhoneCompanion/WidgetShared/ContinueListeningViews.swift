import StandByKit
import SwiftUI
import UIKit
import WidgetKit

// The Continue Listening widget's views (22 November 2026; refined 13
// December 2026 against Apple Music's widget, `WidgetDesign`). Shared so the
// app can draw them for review (`-widgetPreview`, development builds).

/// One moment of either widget: the snapshot as it stood, and how it's drawn
/// at `date` (a timeline carries an entry for each moment the picture ages).
struct MusicWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    let artwork: UIImage?
    let tint: ArtworkTint?
    /// Up Next's covers, by the song's place in it: the large size only.
    let queueCovers: [Int: UIImage]

    var phase: WidgetPhase { snapshot.phase(at: date) }
    /// The Mac's Up Next, only while it's current (`WidgetSnapshot.upNext(at:)`).
    var upNext: WidgetUpNext? { snapshot?.upNext(at: date) }
    var note: WidgetNote? { snapshot?.note(at: date) }
    var hasSong: Bool { snapshot?.title != nil }

    init(date: Date, snapshot: WidgetSnapshot?, artwork: UIImage?, tint: ArtworkTint?, queueCovers: [Int: UIImage] = [:]) {
        self.date = date
        self.snapshot = snapshot
        self.artwork = artwork
        self.tint = tint
        self.queueCovers = queueCovers
    }

    /// Reads the cover and its colour for `snapshot`, and with `upNext`, the
    /// covers of the songs after it.
    init(date: Date, snapshot: WidgetSnapshot?, upNext: Bool = false) {
        let imagery = WidgetImagery.load(artworkID: snapshot?.artworkID)
        let covers = upNext ? WidgetImagery.queueCovers(for: snapshot?.upNext) : [:]
        self.init(date: date, snapshot: snapshot, artwork: imagery.image, tint: imagery.tint, queueCovers: covers)
    }

    static var placeholder: MusicWidgetEntry {
        let now = Date()
        return MusicWidgetEntry(
            date: now,
            snapshot: WidgetSnapshot(macName: "Mac", title: "Low Sun", artist: "Drift Hotel", album: "Breakwater",
                                     artworkID: "mock-art-low-sun", macPlaying: true, updatedAt: now,
                                     elapsed: 30, capturedAt: now, duration: 214, canGoNext: true, canGoPrevious: true,
                                     upNext: demoUpNext(after: "Low Sun", artist: "Drift Hotel")),
            upNext: true)
    }

    /// The demo's songs after one of them, for the gallery and for review.
    static func demoUpNext(after title: String, artist: String) -> WidgetUpNext {
        let tracks = MockLibrary.standard.tracks
        let start = (tracks.firstIndex { $0.title == title } ?? 0) + 1
        let songs = (0..<WidgetUpNext.shown).map { offset in
            let track = tracks[(start + offset) % tracks.count]
            return WidgetUpNext.Song(position: offset, title: track.title, artist: track.artist)
        }
        return WidgetUpNext(afterTitle: title, afterArtist: artist, songs: songs, takesCommands: true)
    }

    /// The title when there's no song, and, in the small size, the line
    /// under it (the medium has the state's capitals above instead).
    var emptyTitle: String { phase == .notPaired ? "Pair with Mac" : "Not Playing" }
    var emptySubtitle: String { phase.label }
}

typealias ContinueListeningEntry = MusicWidgetEntry

struct ContinueListeningView: View {
    let entry: MusicWidgetEntry
    /// Set when drawn outside a widget, for review.
    var familyOverride: WidgetFamily?
    @Environment(\.widgetFamily) private var environmentFamily
    private var family: WidgetFamily { familyOverride ?? environmentFamily }

    private var snapshot: WidgetSnapshot? { entry.snapshot }
    private var phase: WidgetPhase { entry.phase }

    var body: some View {
        Group {
            if family == .systemMedium { medium } else { small }
        }
        .dynamicTypeSize(...WidgetDesign.largestType)
    }

    // MARK: Small

    private var small: some View {
        GeometryReader { proxy in
            let side = (proxy.size.height * WidgetDesign.smallArtworkShare).rounded()
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    WidgetArtwork(image: entry.artwork, side: side, greyed: phase == .onIPhone)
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
                    secondaryLine(font: WidgetDesign.smallSubtitle)
                }
                .lineLimit(1)
                .invalidatableContent()
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilityText)
                if entry.hasSong {
                    Spacer(minLength: 2)
                    button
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
                WidgetArtwork(image: entry.artwork, side: proxy.size.height, greyed: phase == .onIPhone)
                    .invalidatableContent()
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        WidgetDeviceSymbol(phase: phase)
                            .invalidatableContent()
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 0) {
                        stateLine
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
                        button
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

    /// The medium size's capitals: where the music is, as Home says it, or a
    /// button's note for a moment.
    @ViewBuilder private var stateLine: some View {
        if let note = entry.note {
            WidgetNoteText(note: note, font: WidgetDesign.label)
                .textCase(.uppercase)
        } else {
            Text(phase.label)
                .font(WidgetDesign.label)
                .textCase(.uppercase)
                .foregroundStyle(WidgetDesign.secondary)
        }
    }

    /// The small size's second line: the artist, as Apple Music's has. The
    /// device symbol says where the music is; this says so in words only
    /// when the Mac's state is no longer known, or a button has a note.
    @ViewBuilder private func secondaryLine(font: Font) -> some View {
        if let note = entry.note {
            WidgetNoteText(note: note, font: font)
        } else {
            Text(smallSecondary)
                .font(font)
                .foregroundStyle(WidgetDesign.secondary)
        }
    }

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

    /// Continue, toward the device the music isn't on: the iPhone's glyph to
    /// bring it here, the Mac's to send it back. One word, as Music's Play.
    @ViewBuilder private var button: some View {
        if entry.hasSong {
            if phase == .onIPhone {
                Button(intent: WidgetContinueOnMacIntent()) {
                    WidgetPillLabel(symbol: "laptopcomputer", text: "Continue")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Continue on Mac")
            } else {
                Button(intent: WidgetContinueOnIPhoneIntent()) {
                    WidgetPillLabel(symbol: "iphone", text: "Continue")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Continue on iPhone")
            }
        } else {
            Color.clear
        }
    }
}
