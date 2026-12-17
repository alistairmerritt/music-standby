import Foundation

/// The Mac app's own updates (Sparkle, 16 December 2026): the decisions that
/// don't need Sparkle itself, so they can be tested. The app's `Updates`
/// object asks these.
public enum UpdatePolicy {
    /// The Info.plist key that marks a build whose public signing key is
    /// built in; without one the updater isn't started at all.
    public static let publicKeyKey = "SUPublicEDKey"
    /// Test builds only: lets `feedOverrideKey` in defaults point the updater
    /// at another appcast, as Sparkle's documentation suggests for testing
    /// between builds. Released builds never have it.
    public static let allowOverrideKey = "MSBAllowFeedOverride"
    public static let feedOverrideKey = "MSBUpdateFeedOverride"
    /// Defaults: true to be offered beta builds (GitHub pre-releases).
    public static let betaKey = "MSBBetaUpdates"
    public static let betaChannel = "beta"

    /// Whether this build can check for updates: it has a public key.
    public static func canUpdate(info: [String: Any]) -> Bool {
        (info[publicKeyKey] as? String).map { !$0.isEmpty } ?? false
    }

    /// The channels besides the default one: beta only when asked for.
    public static func allowedChannels(defaults: UserDefaults) -> Set<String> {
        defaults.bool(forKey: betaKey) ? [betaChannel] : []
    }

    /// Another appcast, for test builds only: HTTPS, or HTTP to this Mac.
    /// Nil for any build without `MSBAllowFeedOverride`. The archive still
    /// has to carry a signature from the built-in key.
    public static func feedOverride(info: [String: Any], defaults: UserDefaults) -> String? {
        guard info[allowOverrideKey] as? Bool == true, let text = defaults.string(forKey: feedOverrideKey),
              let url = URL(string: text), let host = url.host else { return nil }
        switch url.scheme {
        case "https": return text
        case "http" where host == "127.0.0.1" || host == "localhost": return text
        default: return nil
        }
    }
}

/// The gentle reminder (Sparkle's `SPUStandardUserDriverDelegate`): what the
/// menu shows when Sparkle leaves a scheduled update to the app. Sparkle
/// shows its own alert only near launch; any other time the menu gets a
/// quiet "update available" row instead of a window taking focus.
public struct UpdateReminder: Equatable, Sendable {
    /// The version to offer in the menu, or nil.
    public private(set) var available: String?

    public init() {}

    /// Sparkle is about to show an update: `sparkleShows` false means the
    /// app must remind the person itself.
    public mutating func willShow(version: String, sparkleShows: Bool) {
        if !sparkleShows { available = version }
    }

    /// The person looked at the update, or the update session ended.
    public mutating func clear() { available = nil }
}
