import AppIntents
import os
import StandByKit

/// One line per action run, for the device log (`idevicesyslog`).
let shortcutLog = Logger(subsystem: "com.alistairmerritt.MusicStandBy", category: "Shortcuts")

/// The Mac for a Shortcuts action: the pairing's credential, straight to the
/// relay. The app needn't be running and isn't opened.
@MainActor
enum ShortcutRemote {
    /// Runs `body` against the Mac. Errors are worded for Shortcuts and Siri,
    /// naming why the Mac is away when the relay said so.
    static func run<T>(_ body: (MacRemote) async throws -> T) async throws -> T {
        let remote: MacRemote
        do {
            remote = try MacRemote.paired(credentials: KeychainCredentialStore())
        } catch {
            throw ShortcutError(error)
        }
        do {
            return try await body(remote)
        } catch let error as ShortcutError {
            throw error
        } catch {
            let away = remote.state.flatMap { $0.macConnected ? nil : ($0.macAway ?? .lost) }
            throw ShortcutError(error, away: away)
        }
    }
}

/// What Shortcuts or Siri shows when an action fails.
struct ShortcutError: Error, CustomLocalizedStringResourceConvertible {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    /// `away`: why the Mac isn't connected, when the relay said, for a
    /// message that names the device and the reason.
    init(_ error: any Error, away: MacAway? = nil) {
        switch error {
        case TransportError.notPaired:
            message = "Second Chair isn’t paired with a Mac. Open Second Chair to pair."
        case TransportError.notConnected:
            message = Self.notConnected(away)
        case TransportError.commandRejected(.noSession):
            message = "There’s nothing to control on your Mac yet. Play something in Music there first."
        case TransportError.commandRejected(.musicNotRunning):
            message = "Music isn’t open on your Mac."
        case TransportError.commandRejected(.automationDenied):
            message = "Second Chair on your Mac needs permission to control Music. Allow it in System Settings on your Mac."
        case TransportError.commandRejected(.noCurrentTrack):
            message = "Nothing is loaded in Music on your Mac."
        case TransportError.commandRejected(.commandExpired):
            message = "Your Mac got the request too late, so it ignored it. Try again."
        case TransportError.commandRejected(.commandFailed):
            message = "Music on your Mac couldn’t do that. Try again."
        // Not confirmed is not failed: the Mac acts on a command for up to
        // 10 s after it's sent (`RemoteCommand.maximumAge`), so a quick retry
        // of Play or Pause could undo it (14 December 2026).
        case TransportError.macUnreachable:
            message = "Your Mac didn’t confirm in time. It may still do it in the next few seconds, so check before trying again."
        case TransportError.rateLimited:
            message = "Second Chair is getting a lot of requests. Try again in a moment."
        // Second Chair's server didn't answer: the phone's own connection, as in
        // a car between masts. Not the Mac (25 November 2026).
        case TransportError.timedOut, TransportError.network:
            message = "Second Chair couldn’t reach its server, so it couldn’t ask your Mac. Check this \(ThisDevice.name) is online and try again."
        case let error as LocalizedError:
            message = error.errorDescription ?? error.localizedDescription
        default:
            message = error.localizedDescription
        }
    }

    static let notConnected = "Your Mac isn’t connected. Check that it’s awake and Second Chair is open on it."

    /// Which device, and why, when the relay knows: nothing is ever sent to
    /// a Mac that isn't connected, and nothing waits to be sent later.
    static func notConnected(_ away: MacAway?) -> String {
        switch away {
        case .asleep?: "Your Mac is asleep, so nothing was sent to it. Wake it and try again."
        case .quit?: "Second Chair isn’t open on your Mac, so nothing was sent to it. Open it there and try again."
        default: "Your Mac isn’t connected, so nothing was sent to it. Check that it’s awake, online and has Second Chair open."
        }
    }

    var localizedStringResource: LocalizedStringResource { "\(message)" }
}
