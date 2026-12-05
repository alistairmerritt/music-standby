import Foundation

/// The history as the Listening History window shows it (6 December 2026):
/// newest first, a section a day, and a song played several times in a row
/// as one row. A journal: no counts beyond that, no totals.
public enum ListeningJournal {
    public struct Row: Identifiable, Equatable, Sendable {
        /// The latest of the plays.
        public var entry: ListeningHistory.Entry
        /// Plays of the same song one after another, shown once.
        public var plays: Int
        public var id: String { entry.id }
    }

    public struct Day: Identifiable, Equatable, Sendable {
        /// The day's start, in the calendar given.
        public var id: Date
        public var rows: [Row]
    }

    /// `entries` oldest first, as the store gives them. `query` matches the
    /// title, artist or album, ignoring case and accents.
    public static func days(_ entries: [ListeningHistory.Entry], matching query: String = "",
                            calendar: Calendar = .current) -> [Day] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = query.isEmpty ? entries : entries.filter { entry in
            [entry.title, entry.artist, entry.album].contains {
                $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
        var days: [Day] = []
        for entry in matching.reversed() {
            let start = calendar.startOfDay(for: entry.startedAt)
            if days.last?.id != start { days.append(Day(id: start, rows: [])) }
            let day = days.count - 1
            if let last = days[day].rows.last?.entry, sameSong(last, entry) {
                days[day].rows[days[day].rows.count - 1].plays += 1
            } else {
                days[day].rows.append(Row(entry: entry, plays: 1))
            }
        }
        return days
    }

    static func sameSong(_ a: ListeningHistory.Entry, _ b: ListeningHistory.Entry) -> Bool {
        a.title == b.title && a.artist == b.artist && a.album == b.album
    }

    /// The song in Music, for one with an Apple Music ID; nil for the
    /// person's own files.
    public static func appleMusicURL(for entry: ListeningHistory.Entry, region: String? = Locale.current.region?.identifier) -> URL? {
        guard let id = entry.catalogID, !id.isEmpty, id.count <= 20, id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let storefront = (region ?? "us").lowercased().filter { $0.isASCII && $0.isLetter }
        return URL(string: "music://music.apple.com/\(storefront.count == 2 ? storefront : "us")/song/\(id)")
    }
}
