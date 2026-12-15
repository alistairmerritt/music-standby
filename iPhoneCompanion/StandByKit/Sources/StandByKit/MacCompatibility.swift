import Foundation

/// Whether the Mac's Second Chair is new enough for this iPhone build
/// (16 December 2026). The iPhone app updates from the App Store; the Mac
/// app doesn't update itself yet, so without this a feature that needs a
/// newer Mac would just not work, with nothing to say why.
///
/// The Mac's version comes from the relay (`SessionState.macAppVersion`,
/// from the Mac's `hello`). Unknown when the relay or the Mac doesn't say,
/// or the version isn't one (a development tool says "msbctl"): then
/// nothing is shown.
public enum MacCompatibility: Equatable, Sendable {
    case current
    case update(installed: String, needed: String)
    case unknown

    /// The oldest Mac release this iPhone build wants. Raise it only once
    /// that Mac release is published, or everyone would be told to update
    /// to a version they can't get.
    public static let needed = "0.5.1"

    public static func assess(installed: String?, needed: String = Self.needed) -> MacCompatibility {
        guard let installed, let have = AppVersion(installed), let want = AppVersion(needed) else { return .unknown }
        return have < want ? .update(installed: installed, needed: needed) : .current
    }

    /// Settings › Mac's footer; nil when there's nothing to say. Wording
    /// proposed, for Alistair's approval.
    public var footer: String? {
        guard case .update(let installed, let needed) = self else { return nil }
        return "Your Mac has Second Chair \(installed). Update it to \(needed) or later from madewithmerritt.com/second-chair."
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
