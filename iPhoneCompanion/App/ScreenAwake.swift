import Observation
import os
import StandByKit
import SwiftUI
import UIKit

private let awakeLog = Logger(subsystem: "com.alistairmerritt.MusicStandBy", category: "screen-awake")

/// Keep Screen Awake (14 December 2026): holds the screen on through the
/// system's own switch, `UIApplication.isIdleTimerDisabled`, while Home is
/// in front and `KeepScreenAwake.holdsScreen` says so. It's let go the
/// moment Home isn't active (locked, in the background, another app in
/// front, the App Switcher), disappears, or the setting changes, so the
/// screen can't be left held. Locking by hand, the system's own timers
/// when held off, and StandBy once locked all work as ever.
struct KeepsScreenAwake: ViewModifier {
    /// Home shows a song: with nothing to show, the screen sleeps as usual.
    let showsSong: Bool
    @Environment(\.scenePhase) private var phase
    @AppStorage(KeepScreenAwake.key) private var settingRaw = KeepScreenAwake.standard.rawValue
    @State private var power = PowerState()

    private var setting: KeepScreenAwake { KeepScreenAwake(rawValue: settingRaw) ?? .standard }

    private struct Inputs: Equatable {
        var setting: KeepScreenAwake
        var active: Bool
        var showsSong: Bool
        var onPower: Bool
    }

    private var inputs: Inputs {
        Inputs(setting: setting, active: phase == .active, showsSong: showsSong, onPower: power.isOnPower)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: inputs) { _, inputs in apply(inputs) }
            // Again on coming back from Settings, which Home's stack covers it with.
            .onAppear { apply(inputs) }
            .onDisappear {
                power.watch(false)
                ScreenAwake.hold(false)
            }
    }

    private func apply(_ inputs: Inputs) {
        // The battery is watched only for While Charging, while Home is in front.
        power.watch(inputs.setting.watchesPower && inputs.active)
        ScreenAwake.hold(inputs.setting.holdsScreen(isActive: inputs.active, showsSong: inputs.showsSong,
                                                    isOnPower: inputs.onPower))
    }
}

/// The one place that sets the idle timer.
@MainActor
enum ScreenAwake {
    static func hold(_ held: Bool) {
        guard UIApplication.shared.isIdleTimerDisabled != held else { return }
        UIApplication.shared.isIdleTimerDisabled = held
        awakeLog.info("Keep Screen Awake: \(held ? "holding the screen on" : "letting the screen sleep as usual")")
    }
}

/// Whether this device is on power, from the system's battery state. Asked
/// only while needed: battery monitoring is on just for that time.
@MainActor
@Observable
final class PowerState {
    private(set) var isOnPower = false
    @ObservationIgnored private var observer: NSObjectProtocol?

    func watch(_ watching: Bool) {
        guard watching != (observer != nil) else { return }
        let device = UIDevice.current
        if watching {
            device.isBatteryMonitoringEnabled = true
            observer = NotificationCenter.default.addObserver(forName: UIDevice.batteryStateDidChangeNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.read() }
            }
            read()
        } else {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            device.isBatteryMonitoringEnabled = false
            isOnPower = false
        }
    }

    private func read() {
        #if DEBUG
        // `-screenOnPower`: the simulator has no battery to plug in.
        if ProcessInfo.processInfo.arguments.contains("-screenOnPower") { isOnPower = true; return }
        #endif
        let state = UIDevice.current.batteryState
        isOnPower = state == .charging || state == .full
    }
}
