import CoreGraphics
import Foundation
import MusicKit
import Observation
import StandByKit

/// Covers for the Mac's Up Next, from Apple Music's catalogue by catalogue
/// ID (5 December 2026). The Mac sends no artwork for Up Next, only IDs, so
/// the phone asks Apple Music: one request for the songs it hasn't asked
/// about, made only while the Up Next sheet is open. Without Apple Music
/// access, or for a song with no catalogue ID (a song of the Mac's own,
/// outside Apple Music), there's no cover and the row shows a placeholder.
/// Kept in memory only, for at most about `limit` songs.
@MainActor
@Observable
final class CatalogArtwork {
    static let shared = CatalogArtwork()

    /// Cover URLs by catalogue ID, for the songs Apple Music answered for.
    private(set) var urls: [String: URL] = [:]
    @ObservationIgnored private var asked: Set<String> = []

    /// Points: rows are 44, drawn at up to 3×.
    static let pixelSide = 132
    /// Past this many songs, only the ones shown now are kept.
    static let limit = 400

    func load(_ catalogIDs: [String]) async {
        guard MusicAuthorization.currentStatus == .authorized else { return }
        if asked.count > Self.limit {
            let shown = Set(catalogIDs)
            urls = urls.filter { shown.contains($0.key) }
            asked.formIntersection(shown)
        }
        let missing = Array(Set(catalogIDs).subtracting(asked)).sorted()
        guard !missing.isEmpty else { return }
        asked.formUnion(missing)
        do {
            let request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: missing.map { MusicItemID($0) })
            let songs = try await request.response().items
            for song in songs {
                if let url = song.artwork?.url(width: Self.pixelSide, height: Self.pixelSide) { urls[song.id.rawValue] = url }
            }
        } catch {
            // Asked again the next time the sheet opens.
            asked.subtract(missing)
        }
    }

    /// The demo's bundled cover for one of its invented songs, decoded once.
    static func demoCover(title: String, artist: String) -> CGImage? {
        guard let song = MockLibrary.standard.tracks.first(where: { $0.title == title && $0.artist == artist }),
              let id = song.artworkID else { return nil }
        if let cached = demoCovers[id] { return cached }
        let image = MockArtwork.cover(id: id).flatMap(MockArtwork.decode)
        demoCovers[id] = image
        return image
    }
    private static var demoCovers: [String: CGImage] = [:]
}
