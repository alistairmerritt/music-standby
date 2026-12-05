import AppKit
import CompanionCore
import SwiftUI

/// The listening history as a quiet journal (6 December 2026): newest
/// first, a section a day, searchable. No counts, charts or totals.
struct ListeningHistoryView: View {
    /// Oldest first, as the store gives them; nil while loading.
    let entries: [ListeningHistory.Entry]?
    let historyOn: Bool
    var now = Date()
    var cover: (String) -> NSImage? = { _ in nil }
    var open: (ListeningHistory.Entry) -> Void = { _ in }
    var showSettings: () -> Void = {}

    @State private var query: String

    init(entries: [ListeningHistory.Entry]?, historyOn: Bool, now: Date = Date(), query: String = "",
         cover: @escaping (String) -> NSImage? = { _ in nil },
         open: @escaping (ListeningHistory.Entry) -> Void = { _ in },
         showSettings: @escaping () -> Void = {}) {
        self.entries = entries
        self.historyOn = historyOn
        self.now = now
        self.cover = cover
        self.open = open
        self.showSettings = showSettings
        _query = State(initialValue: query)
    }

    var body: some View {
        VStack(spacing: 0) {
            if historyOn, let entries, !entries.isEmpty {
                searchField
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                Divider()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 380, idealWidth: 420, minHeight: 320, idealHeight: 560)
    }

    @ViewBuilder
    private var content: some View {
        if !historyOn {
            ContentUnavailableView {
                Label("Listening History Is Off", systemImage: "clock")
            } description: {
                Text("Turn it on to keep a private journal of the songs this Mac plays.")
            } actions: {
                Button("Listening Settings…", action: showSettings)
            }
        } else if let entries {
            if entries.isEmpty {
                ContentUnavailableView {
                    Label("No Songs Yet", systemImage: "music.note")
                } description: {
                    Text("Songs this Mac plays appear here once you’ve heard half of one, or four minutes.")
                }
            } else {
                let days = Self.days(entries, matching: query, now: now)
                if days.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    list(days)
                }
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: $query)
                .textFieldStyle(.plain)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
    }

    private func list(_ days: [Day]) -> some View {
        List {
            ForEach(days) { day in
                Section(day.title) {
                    ForEach(day.rows) { row in
                        HistoryRow(row: row, cover: row.entry.artworkID.flatMap(cover))
                            .contentShape(Rectangle())
                            .contextMenu {
                                if ListeningJournal.appleMusicURL(for: row.entry) != nil {
                                    Button("Open in Apple Music") { open(row.entry) }
                                }
                            }
                            .onTapGesture(count: 2) { open(row.entry) }
                    }
                }
            }
        }
        .listStyle(.inset)
        .alternatingRowBackgrounds(.disabled)
    }

    // MARK: Days

    typealias Row = ListeningJournal.Row

    struct Day: Identifiable {
        var id: Date
        var title: String
        var rows: [Row]
    }

    static func days(_ entries: [ListeningHistory.Entry], matching query: String, now: Date,
                     calendar: Calendar = .current) -> [Day] {
        ListeningJournal.days(entries, matching: query, calendar: calendar).map {
            Day(id: $0.id, title: title(for: $0.id, now: now, calendar: calendar), rows: $0.rows)
        }
    }

    static func title(for day: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: now)
        return sameYear ? day.formatted(.dateTime.weekday(.wide).day().month(.wide))
            : day.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }
}

private struct HistoryRow: View {
    let row: ListeningHistoryView.Row
    let cover: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let cover {
                    Image(nsImage: cover).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        Rectangle().fill(.quaternary)
                        Image(systemName: "music.note").foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.entry.title).lineLimit(1)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(row.entry.startedAt.formatted(date: .omitted, time: .shortened))
                    .monospacedDigit()
                if row.plays > 1 {
                    Text("×\(row.plays)").font(.callout)
                }
            }
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var subtitle: String {
        [row.entry.artist, row.entry.album].filter { !$0.isEmpty }.joined(separator: " — ")
    }

    private var accessibilityText: String {
        var parts = [row.entry.title, subtitle, row.entry.startedAt.formatted(date: .omitted, time: .shortened)]
        if row.plays > 1 { parts.append("played \(row.plays) times") }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// The live window, on the controller. Reads the history again only when
/// it changes, and only while the window is open.
struct ListeningHistoryWindow: View {
    let controller: ListeningController
    let showSettings: () -> Void
    @State private var entries: [ListeningHistory.Entry]?
    @State private var covers = CoverCache()

    var body: some View {
        ListeningHistoryView(entries: entries, historyOn: controller.settings.historyOn,
                             cover: { [covers, controller] id in covers.image(for: id, in: controller.history) },
                             open: { entry in
                                 if let url = ListeningJournal.appleMusicURL(for: entry) { NSWorkspace.shared.open(url) }
                             },
                             showSettings: showSettings)
            .task(id: "\(controller.historyChanges)-\(controller.settings.historyOn)-\(controller.settings.retention)") {
                entries = await controller.loadHistory()
            }
    }
}

/// Covers are small files; each is read once while the window is open.
@MainActor
final class CoverCache {
    private let cache = NSCache<NSString, NSImage>()

    func image(for artworkID: String, in history: ListeningHistory) -> NSImage? {
        if let image = cache.object(forKey: artworkID as NSString) { return image }
        guard let url = history.coverURL(for: artworkID), let image = NSImage(contentsOf: url) else { return nil }
        cache.setObject(image, forKey: artworkID as NSString)
        return image
    }
}
