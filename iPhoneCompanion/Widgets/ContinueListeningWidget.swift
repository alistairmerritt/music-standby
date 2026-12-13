import StandByKit
import SwiftUI
import WidgetKit

/// The Continue Listening widget (22 November 2026; refined 13 December
/// 2026): the Mac's song as last heard, with Continue on iPhone, or Continue
/// on Mac once the iPhone has it. Laid out and coloured as the Music widget.
/// Its picture comes from `WidgetSnapshot`; the buttons read the Mac afresh,
/// so they're right even when the picture lags.
///
/// 14 December 2026 (adaptive listening): it shows whichever session leads,
/// the Mac's or this iPhone's as Second Chair last saw it (`PhoneSnapshot`),
/// with Continue toward the other device. The button carries the song shown,
/// and moves that song or nothing. Tapping elsewhere opens that session in
/// Second Chair.
struct ContinueListeningWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.kind, provider: MusicWidgetProvider(kind: WidgetSnapshot.kind)) { entry in
            ContinueListeningView(entry: entry)
                .containerBackground(for: .widget) { WidgetTintBackground(tint: entry.shownTint) }
                .widgetURL(entry.phoneLeads ? SessionLink.iPhone : SessionLink.mac)
        }
        .configurationDisplayName("Continue Listening")
        .description("What’s playing on your Mac or this iPhone, ready to continue on the other.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
