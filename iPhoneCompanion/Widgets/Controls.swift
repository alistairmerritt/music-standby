import AppIntents
import SwiftUI
import WidgetKit

/// Continue on iPhone as a control: Lock Screen corners, Control Centre, the
/// Action button (22 November 2026). Runs in the background in the app.
struct ContinueOnIPhoneControl: ControlWidget {
    static let kind = "com.alistairmerritt.MusicStandBy.ContinueOnIPhone"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: WidgetContinueOnIPhoneIntent()) {
                Label("Continue on iPhone", systemImage: "iphone")
            }
        }
        .displayName("Continue on iPhone")
        .description("Plays your Mac’s music on this iPhone from the same point, and pauses your Mac.")
    }
}

/// Show on Lock Screen as a control. Opens Second Chair, the only way iOS
/// gives the player back once it has dropped it.
struct ShowOnLockScreenControl: ControlWidget {
    static let kind = "com.alistairmerritt.MusicStandBy.ShowOnLockScreen"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: WidgetShowOnLockScreenIntent()) {
                Label("Show on Lock Screen", systemImage: "lock.iphone")
            }
        }
        .displayName("Show on Lock Screen")
        .description("Opens Second Chair to put your Mac’s music back on the Lock Screen and in StandBy.")
    }
}

/// Play or pause the Mac's music, as a control: Control Centre, the Lock
/// Screen's corners, the Action button (14 December 2026). It always acts
/// on the Mac, whatever the phone's own media controls are showing (the
/// iPhone's music, say, or nothing once the player has been hidden).
///
/// A button, not a toggle: a toggle would show playing or paused, and what
/// the control could know of the Mac between presses may be out of date.
/// The press reads the Mac first and does the opposite of what it finds.
/// It runs in this extension (`MacPlayPauseIntent`, the Mac Playback
/// widget's button), so it never opens the app.
struct PlayPauseMacControl: ControlWidget {
    static let kind = "com.alistairmerritt.MusicStandBy.PlayPauseMac"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: MacPlayPauseIntent()) {
                Label("Play or Pause Mac", systemImage: "playpause.fill")
            }
        }
        .displayName("Play or Pause Mac")
        .description("Plays or pauses the music on your Mac, without opening Second Chair or moving the music.")
    }
}
