import StandByKit
import SwiftUI
import WidgetKit

/// The Continue Listening widget (22 November 2026; refined 13 December
/// 2026): the Mac's song as last heard, with Continue on iPhone, or Continue
/// on Mac once the iPhone has it. Laid out and coloured as the Music widget.
/// Its picture comes from `WidgetSnapshot`; the buttons read the Mac afresh,
/// so they're right even when the picture lags.
struct ContinueListeningWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.kind, provider: MusicWidgetProvider(kind: WidgetSnapshot.kind)) { entry in
            ContinueListeningView(entry: entry)
                .containerBackground(for: .widget) { WidgetTintBackground(tint: entry.tint) }
        }
        .configurationDisplayName("Continue Listening")
        .description("What’s playing on your Mac, ready to continue on this iPhone.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
