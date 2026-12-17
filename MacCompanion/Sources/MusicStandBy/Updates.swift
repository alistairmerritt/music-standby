import AppKit
import CompanionCore
import Observation
import OSLog
#if canImport(Sparkle)
import Sparkle
#endif

/// The Mac app's own updates, through Sparkle (16 December 2026).
///
/// - Automatic checks once a day (Info.plist), installs only when the person
///   says so; Check for Updates… in the gear menu.
/// - Gentle reminders: Sparkle shows its own alert only near launch. Any
///   other time a scheduled update becomes a quiet row in the menu
///   (`UpdateReminder`), so no window steals focus from what's in front.
/// - Beta builds (GitHub pre-releases) only for someone who asks
///   (`MSBBetaUpdates`).
/// - Off entirely in a build without a public signing key: development
///   builds, and anything built before the key exists.
///
/// `swift build` has no Sparkle, so it compiles to a stub there;
/// scripts/build.sh links the real framework.
@MainActor @Observable
final class Updates: NSObject {
    /// This build has a signing key, so it updates itself.
    let isEnabled: Bool
    /// Sparkle isn't busy: Check for Updates… can run.
    private(set) var canCheck = false
    /// The gentle reminder's state, for the menu.
    private(set) var reminder = UpdateReminder()
    /// What Sparkle found on its last check, for the phone (via the relay).
    @ObservationIgnored var onFound: ((String?) -> Void)?

    #if canImport(Sparkle)
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    #endif

    override init() {
        isEnabled = UpdatePolicy.canUpdate(info: Bundle.main.infoDictionary ?? [:])
        super.init()
        #if canImport(Sparkle)
        guard isEnabled else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            // Sparkle calls this on the main thread.
            MainActor.assumeIsolated { self?.canCheck = updater.canCheckForUpdates }
        }
        #endif
    }

    /// The person asked: Sparkle's own window, in front.
    func checkForUpdates() {
        reminder.clear()
        #if canImport(Sparkle)
        controller?.checkForUpdates(nil)
        #endif
    }

    /// "Later" on the menu's row: the reminder goes until the next check.
    func dismissReminder() { reminder.clear() }

    /// What the updater found and did, without the feed's address: for
    /// support, and the test between two builds (16 December 2026).
    nonisolated static let log = Logger(subsystem: "com.alistairmerritt.MusicStandBy.Mac", category: "updates")
}

#if canImport(Sparkle)
extension Updates: SPUUpdaterDelegate {
    nonisolated func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        UpdatePolicy.allowedChannels(defaults: .standard)
    }

    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        UpdatePolicy.feedOverride(info: Bundle.main.infoDictionary ?? [:], defaults: .standard)
    }

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        Self.log.notice("found \(version, privacy: .public) (\(item.versionString, privacy: .public))")
        MainActor.assumeIsolated { onFound?(version) }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        Self.log.notice("up to date")
        MainActor.assumeIsolated { onFound?(nil) }
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let e = error as NSError
        // "You're up to date" arrives as an error too; `updaterDidNotFindUpdate` says it.
        if e.domain == SUSparkleErrorDomain, e.code == Int(SUError.noUpdateError.rawValue) { return }
        Self.log.error("stopped: \(e.domain, privacy: .public) \(e.code): \(e.localizedDescription, privacy: .public)")
    }

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        Self.log.notice("installing \(item.displayVersionString, privacy: .public)")
    }
}

extension Updates: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// A scheduled check never opens Sparkle's window: the menu reminds
    /// instead, and Sparkle's window opens only when the person asks (Check
    /// for Updates…, or Update… on the menu's row). "Near launch" is usually
    /// login for a menu bar app, and the update test (16 December 2026)
    /// showed Sparkle's window popping up then, which isn't the gentle
    /// reminder asked for.
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                                         andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                               state: SPUUserUpdateState) {
        let version = update.displayVersionString
        Self.log.notice("\(version, privacy: .public): \(handleShowingUpdate ? "Sparkle shows it" : "the menu reminds", privacy: .public)")
        MainActor.assumeIsolated { reminder.willShow(version: version, sparkleShows: handleShowingUpdate) }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { reminder.clear() }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { reminder.clear() }
    }
}
#endif
