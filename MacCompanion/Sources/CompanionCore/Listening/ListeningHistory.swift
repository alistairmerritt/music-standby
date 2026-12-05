import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The private listening history (6 December 2026): a journal of the songs
/// this Mac played, kept only on this Mac, for as long as the person
/// chooses. Off unless turned on, and apart from any listening service.
///
/// Each listen is one line added to the end of a file, so a song costs a
/// write of a few hundred bytes however long the history is. Covers are a
/// small copy of each album's artwork, made once per album from the
/// artwork the companion already has: nothing is fetched for the history.
public actor ListeningHistory {
    /// One song heard, as the history shows it.
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        /// The listen's ID (`Listen.id`): the song and when it began.
        public var id: String
        public var title: String
        public var artist: String
        public var album: String
        /// Apple Music's ID, for opening the song there.
        public var catalogID: String?
        public var startedAt: Date
        public var duration: TimeInterval
        /// The cover in `artworkFolder`, by `ArtworkID`.
        public var artworkID: String?

        public init(_ listen: Listen, artworkID: String?) {
            id = listen.id
            title = listen.track.title
            artist = listen.track.artist
            album = listen.track.album
            catalogID = listen.track.catalogID
            startedAt = listen.startedAt
            duration = listen.track.duration
            self.artworkID = artworkID
        }
    }

    /// How long listens are kept.
    public enum Retention: String, CaseIterable, Codable, Sendable {
        case month, year, forever

        public var interval: TimeInterval? {
            switch self {
            case .month: 31 * 86_400
            case .year: 366 * 86_400
            case .forever: nil
            }
        }
    }

    /// Covers' longest side in pixels: rows are 36 points, drawn at 2×.
    static let coverPixels = 96

    public let folder: URL
    var fileURL: URL { folder.appendingPathComponent("history.jsonl") }
    var artworkFolder: URL { folder.appendingPathComponent("Artwork", isDirectory: true) }

    public init(folder: URL) {
        self.folder = folder
    }

    /// Adds a listen at the end, and its cover if this album has none yet.
    public func append(_ entry: Entry, artwork: Data?) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var line = try Self.encoder.encode(entry)
        line.append(0x0A)
        if let handle = try? FileHandle(forUpdating: fileURL) {
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            // A write cut short left a line without its end: start afresh
            // on a new line, so this listen isn't lost with that one.
            if end > 0 {
                try handle.seek(toOffset: end - 1)
                if try handle.read(upToCount: 1) != Data([0x0A]) { line.insert(0x0A, at: 0) }
                try handle.seekToEnd()
            }
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: fileURL, options: .atomic)
        }
        if let id = entry.artworkID, let artwork { saveCover(artwork, id: id) }
    }

    /// Every listen kept, oldest first. Listens past `retention` are dropped
    /// from the file, with any cover no listen uses any more. A line that
    /// can't be read is skipped but kept: it may be a later version's, after
    /// going back to this one (review, 6 December 2026).
    public func load(now: Date, retention: Retention) -> [Entry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        var entries: [Entry] = []
        var unreadable: [Data] = []
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            if let entry = try? Self.decoder.decode(Entry.self, from: Data(line)) {
                entries.append(entry)
            } else {
                unreadable.append(Data(line))
            }
        }
        let kept = retention.interval.map { interval in
            let oldest = now.addingTimeInterval(-interval)
            return entries.filter { $0.startedAt >= oldest }
        } ?? entries
        if kept.count != entries.count {
            rewrite(kept, keeping: unreadable)
        }
        return kept.sorted { $0.startedAt < $1.startedAt }
    }

    /// Drops listens past `retention`, as `load` does, without handing them
    /// back: so the time chosen holds whether or not the history is opened.
    public func prune(now: Date, retention: Retention) {
        guard retention.interval != nil else { return }
        _ = load(now: now, retention: retention)
    }

    /// The cover for a listen, if one was saved.
    public nonisolated func coverURL(for artworkID: String) -> URL? {
        let url = folder.appendingPathComponent("Artwork", isDirectory: true).appendingPathComponent("\(artworkID).jpg")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Clear History, or turning it off: the file and every cover go.
    public func erase() throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    // MARK: Private

    private func rewrite(_ entries: [Entry], keeping unreadable: [Data]) {
        var data = Data()
        for line in unreadable {
            data.append(line)
            data.append(0x0A)
        }
        for entry in entries {
            guard let line = try? Self.encoder.encode(entry) else { continue }
            data.append(line)
            data.append(0x0A)
        }
        try? data.write(to: fileURL, options: .atomic)
        // Covers no kept listen uses.
        let used = Set(entries.compactMap(\.artworkID))
        let files = (try? FileManager.default.contentsOfDirectory(at: artworkFolder, includingPropertiesForKeys: nil)) ?? []
        for file in files where !used.contains(file.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func saveCover(_ artwork: Data, id: String) {
        let url = artworkFolder.appendingPathComponent("\(id).jpg")
        guard !FileManager.default.fileExists(atPath: url.path),
              let jpeg = Self.cover(from: artwork) else { return }
        try? FileManager.default.createDirectory(at: artworkFolder, withIntermediateDirectories: true)
        try? jpeg.write(to: url, options: .atomic)
    }

    /// A small JPEG of the artwork; nil when it can't be read as an image.
    static func cover(from artwork: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(artwork as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: coverPixels,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()
}
