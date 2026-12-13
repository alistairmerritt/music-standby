import Foundation

/// Covers for the songs in the large widget's Up Next (14 December 2026).
///
/// The Mac sends Up Next without artwork, only catalogue IDs. The app asks
/// Apple Music for covers through MusicKit (`CatalogArtwork`), which a widget
/// extension can't count on, so the widget asks Apple's public catalogue
/// lookup (the iTunes Search API's), which needs no account or token: one
/// request for the songs it hasn't got, then each small cover, from Apple's
/// image host only. Kept in the App Group, at most `keep`, the oldest removed
/// first. A song without a catalogue ID, or one the lookup doesn't know (a
/// song of the Mac's own), draws a plain square, as the app's Up Next does.
public struct QueueArtwork: Sendable {
    /// Covers kept: a few queues' worth.
    public static let keep = 30
    /// Rows are 50 points, drawn at 3×.
    static let pixels = 150
    static let lookupLimit = 256 * 1024
    static let imageLimit = 512 * 1024
    static let lookupHost = "itunes.apple.com"
    static let imageHostSuffix = ".mzstatic.com"

    private let container: SharedContainer
    private let http: (any HTTPSending)?
    private let country: String?

    /// With no `http`, only cached covers are available.
    public init(container: SharedContainer, http: (any HTTPSending)? = nil, country: String? = QueueArtwork.deviceCountry) {
        self.container = container
        self.http = http
        self.country = country
    }

    /// The store to look in: this iPhone's region, which is almost always its
    /// Apple Music storefront. A song the store doesn't have gets no cover.
    public static var deviceCountry: String? {
        guard let code = Locale.current.region?.identifier, code.count == 2, code.allSatisfy(\.isLetter) else { return nil }
        return code.lowercased()
    }

    /// A catalogue ID is digits. Anything else (none, the demo's) isn't looked up.
    static func isValid(_ catalogID: String) -> Bool {
        (1...20).contains(catalogID.count) && catalogID.allSatisfy(\.isASCII) && catalogID.allSatisfy(\.isNumber)
    }

    private func file(_ catalogID: String) -> URL { container.file("queue-art-\(catalogID)") }
    private var indexFile: URL { container.file("queue-art-index.json") }

    /// The cached cover, if there is one.
    public func cover(catalogID: String) -> Data? {
        guard Self.isValid(catalogID) else { return nil }
        return try? Data(contentsOf: file(catalogID))
    }

    public func isCached(_ catalogID: String) -> Bool {
        Self.isValid(catalogID) && FileManager.default.fileExists(atPath: file(catalogID).path)
    }

    /// Fetches the covers not cached yet. Any failure just leaves a song
    /// without its cover; a later reload tries again.
    public func fetchMissing(_ catalogIDs: [String], timeout: TimeInterval = 4) async {
        guard let http else { return }
        var missing: [String] = []
        for id in catalogIDs where Self.isValid(id) && !missing.contains(id) && !isCached(id) { missing.append(id) }
        guard !missing.isEmpty, let url = lookupURL(for: missing) else { return }
        guard let answer = try? await http.send(URLRequest(url: url, timeoutInterval: timeout), maxBytes: Self.lookupLimit),
              answer.1.statusCode == 200, let lookup = try? JSONDecoder().decode(Lookup.self, from: answer.0) else { return }
        var saved: [String] = []
        for result in lookup.results {
            guard let trackID = result.trackId.map(String.init), missing.contains(trackID), !saved.contains(trackID),
                  let artwork = result.artworkUrl100, let imageURL = Self.coverURL(from: artwork) else { continue }
            guard let cover = try? await http.send(URLRequest(url: imageURL, timeoutInterval: timeout), maxBytes: Self.imageLimit),
                  cover.1.statusCode == 200, cover.1.mimeType?.hasPrefix("image/") ?? false, !cover.0.isEmpty,
                  (try? cover.0.write(to: file(trackID), options: .atomic)) != nil else { continue }
            saved.append(trackID)
        }
        remember(saved)
    }

    func lookupURL(for catalogIDs: [String]) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.lookupHost
        components.path = "/lookup"
        components.queryItems = [URLQueryItem(name: "id", value: catalogIDs.joined(separator: ","))]
            + (country.map { [URLQueryItem(name: "country", value: $0)] } ?? [])
        return components.url
    }

    /// The lookup's 100-pixel cover, asked for at `pixels`, from Apple's
    /// image host only: never a host the answer names otherwise.
    static func coverURL(from string: String) -> URL? {
        guard let url = URL(string: string), url.scheme == "https", let host = url.host?.lowercased(),
              host.hasSuffix(imageHostSuffix) else { return nil }
        let sized = string.replacingOccurrences(of: "/100x100bb.", with: "/\(pixels)x\(pixels)bb.")
        return URL(string: sized)
    }

    /// Records the covers saved, newest last, and removes the oldest past `keep`.
    private func remember(_ saved: [String]) {
        guard !saved.isEmpty else { return }
        var index = (try? Data(contentsOf: indexFile)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        index.removeAll { saved.contains($0) }
        index.append(contentsOf: saved)
        while index.count > Self.keep {
            let oldest = index.removeFirst()
            if Self.isValid(oldest) { try? FileManager.default.removeItem(at: file(oldest)) }
        }
        if let data = try? JSONEncoder().encode(index) { try? data.write(to: indexFile, options: .atomic) }
    }

    /// The parts of Apple's lookup answer used here.
    struct Lookup: Decodable {
        struct Result: Decodable {
            var trackId: Int?
            var artworkUrl100: String?
        }
        var results: [Result]
    }
}
