import StandByKit
import SwiftUI
import WidgetKit

/// The Mac Playback widget (13 December 2026): play, pause and skip the
/// Mac's music where it plays, without bringing it to this iPhone. Its
/// buttons run in this extension and talk to the relay directly
/// (`MacPlaybackIntents`), so they work while the app is closed. The large
/// size (14 December 2026) adds the first songs of the Mac's Up Next.
struct MacPlaybackWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetSnapshot.playbackKind, provider: MusicWidgetProvider(kind: WidgetSnapshot.playbackKind)) { entry in
            MacPlaybackView(entry: entry)
                .containerBackground(for: .widget) { MacPlaybackBackground(tint: entry.tint) }
                // Always the Mac's, even while this iPhone's session leads (14 December 2026).
                .widgetURL(SessionLink.mac)
        }
        .configurationDisplayName("Mac Playback")
        .description("Play, pause and skip the music on your Mac, and see what’s up next, without moving it to this iPhone.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
