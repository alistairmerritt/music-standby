import SwiftUI
import WidgetKit

@main
struct SecondChairWidgets: WidgetBundle {
    var body: some Widget {
        ContinueListeningWidget()
        MacPlaybackWidget()
        ContinueOnIPhoneControl()
        ShowOnLockScreenControl()
        PlayPauseMacControl()
        MacPlaybackLiveActivity()
    }
}
