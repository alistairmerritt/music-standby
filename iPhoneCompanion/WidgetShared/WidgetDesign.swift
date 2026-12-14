import StandByKit
import SwiftUI
import UIKit
import WidgetKit

// Second Chair's widget design system (13 December 2026), measured against
// Apple Music's own widgets on an iPhone 15 Pro running iOS 27, side by side
// on one Home Screen page (`References/widgets-13-dec` in the project
// folder). Music's widgets use Apple's text styles, the system's content
// margins and a background taken from the artwork; so do these.
//
// Measured (points, on a 162-point small widget and a 344 × 162 medium):
// - content margins: the system's own, about 17.7 on every side;
// - small artwork 60.5 square, top leading (0.477 of the content height),
//   corners about 4.5; medium artwork the full content height (126.9),
//   corners about 7;
// - the app's symbol in a frame about 26 square at the top trailing corner;
// - small: title caption semibold (12), artist caption (12), white and white
//   at about 0.76; the space either side of the two lines equal;
// - medium: a caption2 semibold capitals label (11), title headline (17),
//   artist body (17), 16 from the artwork, then the button 8 below,
//   the block centred in the space under the symbol's row;
// - button: 27.5 tall capsule, white at about 0.11 over the background,
//   subheadline semibold (15), glyph about 10 × 11, 13.7 from the leading
//   edge, 8 to the word, 16.6 after it.

enum WidgetDesign {
    // MARK: Type

    static let smallTitle = Font.caption.weight(.semibold)
    static let smallSubtitle = Font.caption
    static let label = Font.caption2.weight(.semibold)
    static let mediumTitle = Font.headline
    static let mediumSubtitle = Font.body
    static let buttonText = Font.subheadline.weight(.semibold)

    // MARK: Ink, over the artwork's colour

    static let primary = Color.white
    /// Apple Music's artist line and label measured 0.76–0.79.
    static let secondary = Color.white.opacity(0.77)
    /// For a symbol or line that describes something no longer current.
    static let dim = Color.white.opacity(0.5)
    static let buttonFill = Color.white.opacity(0.11)

    // MARK: Geometry

    static let smallArtworkShare: CGFloat = 0.477
    static let symbolFrame: CGFloat = 26
    static let columnSpacing: CGFloat = 16
    static let buttonHeight: CGFloat = 27.5
    static let buttonGap: CGFloat = 8

    /// About 4.5 at 60 points and 7 at 127, as Music's artwork.
    static func artworkRadius(for side: CGFloat) -> CGFloat {
        2.2 + side * 0.038
    }

    /// Widgets follow Dynamic Type as Music's do, up to where a small
    /// widget's three lines and a button still fit.
    static let largestType = DynamicTypeSize.xxLarge
}

// MARK: - Background

/// The artwork's muted colour behind the widget, or Apple Music's neutral
/// dark grey without artwork. In the tinted and clear Home Screen
/// appearances the system removes it and draws its own, as it should.
struct WidgetTintBackground: View {
    let tint: ArtworkTint?

    var body: some View {
        let tint = tint ?? .neutral
        Color(.sRGB, red: tint.red, green: tint.green, blue: tint.blue, opacity: 1)
    }
}

// MARK: - Artwork

/// The cover, or a plain square with a note when there isn't one. Kept in
/// full colour in the tinted and clear appearances, as Apple asks of album
/// artwork. Greyed, as in the app, when the music isn't the Mac's now.
struct WidgetArtwork: View {
    let image: UIImage?
    let side: CGFloat
    var greyed = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .widgetAccentedRenderingMode(.fullColor)
                    .scaledToFill()
            } else {
                Rectangle()
                    .fill(.white.opacity(0.12))
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: side * 0.3, weight: .medium))
                            .foregroundStyle(WidgetDesign.secondary)
                    }
            }
        }
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: WidgetDesign.artworkRadius(for: side), style: .continuous))
        .saturation(greyed ? 0 : 1)
        .opacity(greyed ? 0.6 : 1)
        .accessibilityHidden(true)
    }
}

// MARK: - Where the music is

/// Where Apple Music puts its own symbol, the device the music is on: the
/// Mac, or this iPhone after Continue on iPhone. Dimmed when what the widget
/// knows of the Mac is no longer current.
struct WidgetDeviceSymbol: View {
    let phase: WidgetPhase
    /// This iPhone's session, when it's the one shown (14 December 2026),
    /// and whether it's current.
    var iPhone: DeviceSession? = nil

    private var showsIPhone: Bool { iPhone != nil || phase == .onIPhone }

    private var name: String {
        if showsIPhone { return "iphone" }
        return switch phase {
        case .macAway: "laptopcomputer.slash"
        default: "laptopcomputer"
        }
    }

    private var isLive: Bool { iPhone.map(\.isLive) ?? phase.isLive }

    var body: some View {
        Image(systemName: name)
            // About the optical size of Music's note: 22 × 12.5 for the Mac.
            .font(.system(size: showsIPhone ? 18 : 15, weight: .semibold))
            .foregroundStyle(isLive ? WidgetDesign.primary : WidgetDesign.dim)
            .frame(width: WidgetDesign.symbolFrame, height: WidgetDesign.symbolFrame)
            .widgetAccentable()
            .accessibilityHidden(true)
    }
}

// MARK: - The pill button

/// The label of Apple Music's Play button, for our own actions: a glyph and
/// one word on a faint capsule, sized to its content.
struct WidgetPillLabel: View {
    let symbol: String?
    let text: String

    var body: some View {
        // Measured in a render against Music's Play: the glyph's ink 13.7
        // from the edge, 8 to the word, the word's ink 16.6 from the end.
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
            }
            Text(text)
                .font(WidgetDesign.buttonText)
                .lineLimit(1)
        }
        .padding(.leading, symbol == nil ? 16 : 12)
        .padding(.trailing, 16)
        .frame(height: WidgetDesign.buttonHeight)
        .background(WidgetDesign.buttonFill, in: .capsule)
        .foregroundStyle(WidgetDesign.primary)
        .contentShape(.capsule)
    }
}

// MARK: - Notes

/// A widget button's word, in place of the secondary line for a moment.
struct WidgetNoteText: View {
    let note: WidgetNote
    let font: Font

    var body: some View {
        Group {
            if note.isError {
                Text("\(Image(systemName: "exclamationmark.circle.fill")) \(note.message)")
            } else {
                Text(note.message)
            }
        }
        .font(font)
        .foregroundStyle(WidgetDesign.secondary)
        .lineLimit(1)
    }
}

// MARK: - Imagery

/// The cover and its colour, read for a widget. A widget has little memory,
/// so the cover is read no larger than it's drawn (60 points small, about
/// 130 medium, 3× pixels), and the colour is worked out once per cover.
enum WidgetImagery {
    static func load(artworkID: String?, pixels: CGFloat = 400) -> (image: UIImage?, tint: ArtworkTint?) {
        guard let artworkID else { return (nil, nil) }
        let data = MockArtwork.cover(id: artworkID) ?? ArtworkStore(container: SharedContainer.appGroup()).load(id: artworkID)
        let image = data.flatMap(UIImage.init(data:))?.preparingThumbnail(of: CGSize(width: pixels, height: pixels))
        let tint = ArtworkTint.cached(id: artworkID, in: WidgetSnapshot.defaults) { image?.cgImage }
        return (image, tint)
    }

    /// Up Next's covers, by place, as cached (`QueueArtwork`): read here,
    /// never fetched, since a widget's view can't wait. The demo's songs
    /// have their bundled covers. A song with neither draws a plain square.
    static func queueCovers(for upNext: WidgetUpNext?, pixels: CGFloat = 150) -> [Int: UIImage] {
        guard let upNext else { return [:] }
        let store = QueueArtwork(container: SharedContainer.appGroup())
        var covers: [Int: UIImage] = [:]
        for song in upNext.songs {
            let data = song.catalogID.flatMap(store.cover(catalogID:)) ?? demoCover(title: song.title, artist: song.artist)
            covers[song.position] = data.flatMap(UIImage.init(data:))?.preparingThumbnail(of: CGSize(width: pixels, height: pixels))
        }
        return covers
    }

    /// This iPhone's cover, as the app saved it (`PhoneSnapshot.artworkFile`),
    /// only when it's this song's (14 December 2026). The demo's bundled
    /// covers too, for review.
    static func phone(_ snapshot: PhoneSnapshot) -> (image: UIImage?, tint: ArtworkTint?) {
        guard let id = snapshot.artworkID else { return (nil, nil) }
        let data = MockArtwork.cover(id: id)
            ?? (id == snapshot.track.key ? try? Data(contentsOf: PhoneSnapshot.artworkFile(in: .appGroup())) : nil)
        let image = data.flatMap(UIImage.init(data:))?.preparingThumbnail(of: CGSize(width: 400, height: 400))
        let tint = image == nil ? nil : ArtworkTint.cached(id: "phone-\(id)", in: WidgetSnapshot.defaults) { image?.cgImage }
        return (image, tint)
    }

    /// The bundled cover of one of the demo's invented songs.
    private static func demoCover(title: String, artist: String) -> Data? {
        MockLibrary.standard.tracks.first { $0.title == title && $0.artist == artist }?.artworkID.flatMap(MockArtwork.cover(id:))
    }
}
