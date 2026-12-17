import Observation
import OSLog
import ServiceManagement

/// Launch at Login through `SMAppService.mainApp`. macOS may ask the user to
/// approve it in System Settings › General › Login Items.
@MainActor
@Observable
final class LaunchAtLogin {
    private(set) var isEnabled = false
    private(set) var message: String?

    init() {
        refresh()
        // Once per launch, for support and the update test (16 December 2026):
        // whether an update kept the login item.
        let status = switch SMAppService.mainApp.status {
        case .enabled: "on"
        case .requiresApproval: "waiting for approval"
        case .notRegistered: "off"
        case .notFound: "not found"
        @unknown default: "unknown"
        }
        Self.log.notice("launch at login: \(status, privacy: .public)")
    }

    private static let log = Logger(subsystem: "com.alistairmerritt.MusicStandBy.Mac", category: "events")

    func refresh() {
        switch SMAppService.mainApp.status {
        case .enabled:
            isEnabled = true
            message = nil
        case .requiresApproval:
            isEnabled = true
            message = "Approve Second Chair in System Settings › General › Login Items."
        case .notRegistered:
            isEnabled = false
            message = nil
        case .notFound:
            // Also what macOS says for an app it has never registered, even in
            // Applications (seen 13 Nov 2026), where ticking the box works.
            isEnabled = false
            message = Bundle.main.bundlePath.hasPrefix("/Applications/")
                ? nil : "Not available for this copy of the app. Move it to Applications first."
        @unknown default:
            isEnabled = false
            message = nil
        }
    }

    func set(_ enabled: Bool) {
        var failure: String?
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            failure = error.localizedDescription
        }
        refresh()
        if let failure { message = failure }
    }
}
