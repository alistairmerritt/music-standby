import AppIntents
import StandByKit

/// "Show on Lock Screen", as the app and its control call it (named "Show in
/// Now Playing" until 14 December 2026; the type keeps its name, which saved
/// shortcuts use). It runs in the background, with the phone
/// locked or not, and opens the app (asking to unlock) only when the Mac's
/// state doesn't arrive in time. Until 19 November 2026 it always opened the
/// app, because iOS lets only an app on screen put its player on the Lock
/// Screen; a test on a locked phone showed the player without it.
///
/// It gives back Showing: false when it couldn't show the player and couldn't
/// open the app either, as from an automation (`canContinueInForeground` is
/// false there). A shortcut can then open Second Chair only when that's
/// needed, instead of every time, as with Open When Run (23 November 2026).
struct ShowInNowPlayingIntent: AppIntent {
    static let title: LocalizedStringResource = "Show on Lock Screen"
    static let description: IntentDescription? = IntentDescription("Puts your computer’s music on the Lock Screen and in StandBy, as the app’s Show on Lock Screen does. If your computer’s music can’t be reached in the background, it opens Second Chair. Gives back whether it’s showing, so a shortcut can open Second Chair only when it isn’t.", resultValueName: "Showing")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]

    /// How long to wait for the Mac's state before opening the app.
    static let stateWait: Duration = .seconds(10)

    @Dependency private var model: AppModel

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        guard model.pairedMac != nil else { throw ShortcutError(TransportError.notPaired) }
        let canOpen = systemContext.currentMode.canContinueInForeground
        LockScreenRecord.add("Show in Now Playing ran (\(canOpen ? "can open the app itself" : "can’t open the app itself"))")
        let reached = await model.activateNowPlaying(waitingForTheMacFor: Self.stateWait)
        // Shown from the background, unless another player holds the Lock
        // Screen: then iOS refuses the background request (error 5) and only
        // the app on screen can take it back (21 November 2026).
        let shown = reached && model.sessionController.lastError == nil && !model.primaryWasRefused
        shortcutLog.notice("Show in Now Playing: reached \(reached, privacy: .public), primary refused \(model.primaryWasRefused, privacy: .public), shown \(shown, privacy: .public), can open \(systemContext.currentMode.canContinueInForeground, privacy: .public)")
        LockScreenRecord.add("…Mac’s song \(reached ? "arrived" : "didn’t arrive in 10 s")"
                             + (model.sessionController.lastError.map { "; session error \($0)" } ?? "")
                             + "; iOS \(model.primaryWasRefused ? "refused the player (\(model.sessionController.lastPrimaryError ?? "?"))" : "took the request")")
        if shown {
            LockScreenRecord.add("…gave back Showing: true (the shortcut skips opening the app)")
            return .result(value: true)
        }
        guard canOpen else {
            if reached {
                LockScreenRecord.add("…gave back Showing: false (the shortcut should open the app)")
                return .result(value: false)
            }
            LockScreenRecord.add("…failed: the Mac couldn’t be reached")
            throw ShortcutError("Your Mac’s music couldn’t be reached. Check that your Mac is awake and Second Chair is open on it.")
        }
        shortcutLog.notice("Show in Now Playing: reached \(reached, privacy: .public), primary refused \(model.primaryWasRefused, privacy: .public); opening the app")
        do {
            try await continueInForeground("Open Second Chair to show your Mac’s music?", alwaysConfirm: false)
        } catch {
            shortcutLog.error("Show in Now Playing: couldn’t open the app: \(String(describing: error), privacy: .public)")
            LockScreenRecord.add("…couldn’t open the app: \(error.localizedDescription)")
            throw error
        }
        LockScreenRecord.add("…opened the app")
        shortcutLog.notice("Show in Now Playing: in the foreground")
        await model.activateNowPlaying()
        return .result(value: model.sessionController.lastError == nil)
    }
}

/// The app's "Stop Showing", without opening it. Titled for the Shortcuts
/// list, where "Stop Showing" alone didn't say what (14 December 2026).
struct StopShowingIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Showing on Lock Screen"
    static let description: IntentDescription? = IntentDescription("Takes your computer’s music off the Lock Screen and StandBy until you show it again. The music on your computer carries on.")
    static let supportedModes: IntentModes = .background

    @Dependency private var model: AppModel

    @MainActor
    func perform() async throws -> some IntentResult {
        await model.stopNowPlaying()
        return .result()
    }
}
