import AppIntents
import CompanionCore

/// Continue from iPhone as a Shortcuts action on the Mac: the menu's button
/// (docs/relay/API-v1.md §14). The app is a menu bar app that runs from
/// login; one launched for the action first waits for the relay. Its
/// metadata comes from appintentsmetadataprocessor in scripts/build.sh,
/// since the app isn't built by Xcode.
///
/// It answers as soon as there's something true to say, not when the
/// hand-over has finished (14 December 2026; `HandBackShortcutAnswer`):
/// "Check your iPhone" once the phone has been sent a notification, rather
/// than waiting up to 45 s for someone to answer it. The request carries on
/// after the action has answered, so the music still moves when the phone
/// does. It says the music moved only when the phone has said so.
///
/// App Store Connect refuses Apple product names in intent descriptions
/// (ITMS-90626, seen on the iPhone app), so this one avoids them too.
struct ContinueFromPhoneIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue from iPhone"
    static let description: IntentDescription? = IntentDescription("Brings the music playing on your phone to this computer, from the same point, and pauses it on the phone. The phone has to be playing a song from this computer’s queue, as it is after continuing on the phone. When a playlist or album isn’t in your library, automated handoffs use the song’s station unless you’ve chosen Add to Library in Settings. Gives back whether it has continued here, or is waiting for you to answer on your phone.", resultValueName: "Continue Result")

    @Dependency private var companion: Companion

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ContinueFromPhoneResult> & ProvidesDialog {
        // Launched for this action: the relay connection takes a moment.
        for _ in 0..<50 where companion.connection.phase != .connected {
            try await Task.sleep(for: .milliseconds(100))
        }
        // An action can run unattended, so it shows no dialog: a playlist or
        // album that isn't in the library goes as the phone's setting says,
        // and Ask Every Time plays the song's station (28 November 2026).
        companion.continueFromPhone(canAsk: false)
        // Every request sets `handBack`, so this shouldn't happen; if it
        // does, nothing is known, and it isn't reported as continued.
        guard let id = companion.handBack?.id else { throw ContinueFromPhoneError(message: "Second Chair couldn’t ask your iPhone. Try again.") }
        let started = ContinuousClock.now
        while true {
            switch HandBackShortcutAnswer.answer(for: companion.handBack, requestID: id, waited: started.duration(to: .now)) {
            case .wait:
                try await Task.sleep(for: .milliseconds(200))
            case .continued:
                return .result(value: .continued, dialog: "Continuing on your Mac.")
            case .checkIPhone:
                return .result(value: .waitingForIPhone, dialog: "Check your iPhone to continue listening on your Mac.")
            case .handingOver:
                return .result(value: .handingOver, dialog: "Your iPhone is handing over the music now.")
            case .noAnswerYet:
                return .result(value: .noAnswerYet, dialog: "Your iPhone hasn’t answered yet. If it does, the music will continue on your Mac.")
            case .failed(let message):
                throw ContinueFromPhoneError(message: message)
            }
        }
    }
}

/// What the action gives back. Raw values are kept in saved shortcuts:
/// append only. Failures are errors, with their reason.
enum ContinueFromPhoneResult: String, AppEnum {
    /// The phone said it has handed over: Music plays here.
    case continued = "continued"
    /// The phone has a notification to answer before anything moves.
    case waitingForIPhone = "waitingForIPhone"
    /// The phone is handing over and hadn't finished when the action answered.
    case handingOver = "handingOver"
    /// No word from the phone yet; the request is still open.
    case noAnswerYet = "noAnswerYet"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Continue Result"
    static let caseDisplayRepresentations: [ContinueFromPhoneResult: DisplayRepresentation] = [
        .continued: "Continued",
        .waitingForIPhone: "Waiting for iPhone",
        .handingOver: "Handing Over",
        .noAnswerYet: "No Answer Yet",
    ]
}

struct ContinueFromPhoneError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

/// Ready-made in the Shortcuts app on the Mac, in Spotlight and for Siri.
struct SecondChairMacShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ContinueFromPhoneIntent(), phrases: [
            "Continue from iPhone with \(.applicationName)",
            "Bring my music back with \(.applicationName)",
        ], shortTitle: "Continue from iPhone", systemImageName: "iphone.and.arrow.forward")
    }
}
