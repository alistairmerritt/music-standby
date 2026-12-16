import Foundation
import StandByProtocol

/// What to do with a link opened from the Mac's pairing QR code (16 December
/// 2026). The link only fills in the code: the claim, the Mac's Allow and
/// every limit on codes are the same as typing it. It never unpairs a Mac,
/// never replaces a pairing in progress, and never pairs on its own.
public enum PairingLinkRequest: Equatable, Sendable {
    /// Not a pairing link, or the code already being paired (a second scan).
    case ignore
    /// A pairing link without a usable code.
    case invalid
    /// This iPhone is paired with a Mac: unpairing comes first, in Settings.
    case alreadyPaired(macName: String)
    /// A different code while one is waiting on a Mac.
    case alreadyPairing(macName: String?)
    /// Claim this code, as if typed. `leaveDemo`: the demo's simulated Mac
    /// goes first, as nothing real is set aside for it.
    case pair(code: String, leaveDemo: Bool)

    /// - Parameters:
    ///   - pairedMacName: the real Mac this iPhone is paired with, if any.
    ///   - pairingCode: the code being claimed or waiting on the Mac, if any.
    public static func decide(_ url: URL, pairedMacName: String?, inDemo: Bool,
                              pairingCode: String?, awaitingMacName: String?) -> PairingLinkRequest {
        switch PairingLink.parse(url) {
        case .notPairing: return .ignore
        case .invalid: return .invalid
        case .code(let code):
            if !inDemo, let pairedMacName { return .alreadyPaired(macName: pairedMacName) }
            if let pairingCode { return pairingCode == code ? .ignore : .alreadyPairing(macName: awaitingMacName) }
            return .pair(code: code, leaveDemo: inDemo)
        }
    }
}
