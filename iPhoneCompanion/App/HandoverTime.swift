import UIKit

/// Time to finish a hand-over when the app is left, or the iPhone locked,
/// before it's done. Without it iOS stops the app within seconds, and it never
/// hears that the Mac has started: on an iPhone 13 both played on (25 December
/// 2026). iOS gives about 30 s.
@MainActor
enum HandoverTime {
    /// `canCancel`: whether running out of time cancels the work, for one that
    /// tells the Mac so. What moves to this iPhone is done in a few seconds.
    static func during<T: Sendable>(_ name: String, canCancel: Bool, _ work: @escaping @MainActor () async -> T) async -> T {
        let running = Task { await work() }
        let time = Background()
        time.id = UIApplication.shared.beginBackgroundTask(withName: name) {
            // On the main thread, and iOS ends the app if this isn't given back.
            MainActor.assumeIsolated {
                guard canCancel else { return time.end() }
                running.cancel()
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    time.end()
                }
            }
        }
        defer { time.end() }
        return await running.value
    }

    private final class Background {
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }
}
