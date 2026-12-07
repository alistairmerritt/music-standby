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
    /// Grouped for the list, worked out away from the main thread (a year
    /// of listens takes about 0.1 s to search).
    @State private var days: [Day]
    /// Days shown, from the newest: more on asking, so a year's history
    /// isn't one list of tens of thousands of rows.
    @State private var shownDays = Self.daysAtATime

    static let daysAtATime = 60

    /// `groupNow`: grouped as it's made, for the render harness. The live
    /// window leaves it to the task, off the main thread: this runs on
    /// every redraw of the window that holds it.
    init(entries: [ListeningHistory.Entry]?, historyOn: Bool, now: Date = Date(), query: String = "", groupNow: Bool = false,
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
        _days = State(initialValue: groupNow ? entries.map { Self.days($0, matching: query, now: now) } ?? [] : [])
    }

    /// What the list is worked out from: these entries, and this search.
    private var grouping: String {
        "\(entries?.count ?? -1)|\(entries?.first?.id ?? "")|\(entries?.last?.id ?? "")|\(query)"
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
        .task(id: grouping) {
            guard let entries else { return days = [] }
            let (query, now) = (query, now)
            // While typing, only once the typing pauses.
            if !query.isEmpty {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
            }
            let grouped = await Task.detached(priority: .userInitiated) { Self.days(entries, matching: query, now: now) }.value
            guard !Task.isCancelled else { return }
            days = grouped
        }
        .onChange(of: query) { shownDays = Self.daysAtATime }
    }

    @ViewBuilder
    private var content: some View {
        if !historyOn {
            ContentUnavailableView {
                Label("Listening History Is Off", systemImage: "clock")
            } description: {
                Text("Turn it on to keep a private record of the music played on this Mac.")
            } actions: {
                Button("Listening Settings…", action: showSettings)
            }
        } else if let entries {
            if entries.isEmpty {
                ContentUnavailableView {
                    Label("No Songs Yet", systemImage: "music.note")
                } description: {
                    // As Listening Settings says it; the last three words
                    // kept together.
                    Text("Songs played on this Mac appear here after half their duration or four minutes of listening, whichever\u{00A0}comes\u{00A0}first.")
                }
            } else if days.isEmpty {
                if query.isEmpty {
                    ProgressView().controlSize(.small)
                } else {
                    ContentUnavailableView.search(text: query)
                }
            } else {
                list(Array(days.prefix(shownDays)), more: days.count > shownDays)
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

    private func list(_ days: [Day], more: Bool) -> some View {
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
                            .accessibilityAction(named: "Open in Apple Music") { open(row.entry) }
                    }
                }
            }
            if more {
                Button("Show Earlier Days") { shownDays += Self.daysAtATime }
                    .buttonStyle(.link)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
        }
        .listStyle(.inset)
        .alternatingRowBackgrounds(.disabled)
    }

    // MARK: Days

    typealias Row = ListeningJournal.Row

    struct Day: Identifiable, Sendable {
        var id: Date
        var title: String
        var rows: [Row]
    }

    nonisolated static func days(_ entries: [ListeningHistory.Entry], matching query: String, now: Date,
                                 calendar: Calendar = .current) -> [Day] {
        ListeningJournal.days(entries, matching: query, calendar: calendar).map {
            Day(id: $0.id, title: title(for: $0.id, now: now, calendar: calendar), rows: $0.rows)
        }
    }

    nonisolated static func title(for day: Date, now: Date, calendar: Calendar = .current) -> String {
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
                        .help("Played \(row.plays) times in a row")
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
