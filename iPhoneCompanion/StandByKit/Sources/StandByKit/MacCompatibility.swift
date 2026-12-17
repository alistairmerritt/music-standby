import Foundation

/// Whether the Mac's Second Chair is new enough for this iPhone build, and
/// whether a newer one is out (16 December 2026). The iPhone app updates
/// from the App Store; the Mac app updates itself from 0.6.0 (Sparkle), but
/// not before, so without this a feature that needs a newer Mac would just
/// not work, with nothing to say why.
///
/// Two different things, said differently:
/// - **required**: the Mac is older than this build needs: some features
///   don't work until it's updated;
/// - **available**: the Mac's own updater found a newer version; nothing is
///   broken.
///
/// The Mac's version and any update come from the relay
/// (`SessionState.macAppVersion`, `macUpdateAvailable`). Unknown when the
/// relay or the Mac doesn't say, or the version isn't one (a development
/// tool says "msbctl"): then nothing is shown.
public enum MacCompatibility: Equatable, Sendable {
    case current
    case required(installed: String, required: String, updatesItself: Bool)
    case available(installed: String, available: String)
    case unknown

    /// The oldest Mac release this iPhone build wants. Raise it only once
    /// that Mac release is published, or everyone would be told to update
    /// to a version they can't get.
    public static let needed = "0.5.1"
    /// The first Mac release with Check for Updates. Older Macs are told
    /// to download from the website instead.
    public static let firstSelfUpdating = "0.6.0"

    public static func assess(installed: String?, available: String? = nil, needed: String = Self.needed,
                              firstSelfUpdating: String = Self.firstSelfUpdating) -> MacCompatibility {
        guard let installed, let have = AppVersion(installed), let want = AppVersion(needed) else { return .unknown }
        if have < want {
            let updatesItself = AppVersion(firstSelfUpdating).map { have >= $0 } ?? false
            return .required(installed: installed, required: needed, updatesItself: updatesItself)
        }
        if let available, let newer = AppVersion(available), newer > have {
            return .available(installed: installed, available: available)
        }
        return .current
    }

    /// What Settings › Mac shows; nil when there's nothing to say.
    public var notice: Notice? {
        switch self {
        case .current, .unknown:
            return nil
        case .required(let installed, let required, let updatesItself):
            return Notice(isRequired: true, title: "Update Second Chair on your Mac",
                          message: "A newer version is required to use some features.",
                          versions: "Installed: \(installed) · Required: \(required)",
                          howTo: updatesItself ? Self.fromTheMenu : Self.fromTheWebsite)
        case .available(let installed, let available):
            return Notice(isRequired: false, title: "Update available for your Mac",
                          message: "A newer version of Second Chair is ready for your Mac.",
                          versions: "Installed: \(installed) · Available: \(available)",
                          howTo: Self.fromTheMenu)
        }
    }

    static let fromTheMenu = "On your Mac, click Second Chair in the menu bar, then the gear, and choose Check for Updates."
    static let fromTheWebsite = "On your Mac, download the latest version from madewithmerritt.com/second-chair and open it. Your pairing and settings stay as they are."

    public struct Notice: Equatable, Sendable {
        /// A required update leads; an available one is quieter.
        public let isRequired: Bool
        public let title: String
        public let message: String
        public let versions: String
        public let howTo: String
    }
}

/// A dotted version such as 0.5.1, compared number by number, so 0.5.10
/// comes after 0.5.9. Missing places count as 0.
struct AppVersion: Comparable, Sendable {
    let parts: [Int]

    init?(_ text: String) {
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard !pieces.isEmpty, pieces.count <= 4 else { return nil }
        var parts: [Int] = []
        for piece in pieces {
            guard let number = Int(piece), number >= 0 else { return nil }
            parts.append(number)
        }
        self.parts = parts
    }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.parts.count, rhs.parts.count)
        for index in 0..<count {
            let left = index < lhs.parts.count ? lhs.parts[index] : 0
            let right = index < rhs.parts.count ? rhs.parts[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
}
