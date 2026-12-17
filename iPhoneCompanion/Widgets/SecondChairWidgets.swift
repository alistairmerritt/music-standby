import StandByKit
import SwiftUI
import UIKit
import WidgetKit

@main
struct SecondChairWidgets: WidgetBundle {
    /// "iPhone" or "iPad" in the widgets' words (14 December 2026).
    init() { ThisDevice.adopt(model: UIDevice.current.model) }

    var body: some Widget {
        ContinueListeningWidget()
        MacPlaybackWidget()
        ContinueOnIPhoneControl()
        ShowOnLockScreenControl()
        PlayPauseMacControl()
        MacPlaybackLiveActivity()
    }
}
