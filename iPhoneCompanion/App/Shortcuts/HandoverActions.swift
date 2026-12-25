import AppIntents
import MediaPlayer
import StandByKit

/// Continue on iPhone as an action, the same steps as the app's button,
/// then the Music app, as the button does. It runs without opening Second
/// Chair: on an iPhone on 12 November 2026 Apple Music started from the
/// background. Should that ever fail, it opens Second Chair and tries again.
struct ContinueOnIPhoneIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue on iPhone"
    static let description: IntentDescription? = IntentDescription("Plays the song from your computer on this phone, from the same point and with your Up Next queue, then pauses your computer. Your computer keeps playing if the song can’t start here. Gives back what happened: continued live, or the last-known song played here because your computer was asleep or closed.", resultValueName: "Continue Result")
    static let supportedModes: IntentModes = [.background, .foreground(.dynamic)]

    /// On by default, as the app's button opens Music. Off for an automation
    /// that shouldn't bring an app to the screen, such as one in the car.
    @Parameter(title: "Open Music", description: "Show the Music app once the song is playing here.", default: true)
    var opensMusic: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Continue on iPhone") {
            \.$opensMusic
        }
    }

    /// The hand-over's own limit, in seconds, after reading the relay (at most
    /// 10 s). Shortcuts gives an action about half a minute; Apple doesn't say.
    static let timeLimit: TimeInterval = 15

    /// Each step to the device log, as in the car there's nothing else to read.
    @MainActor static func log(_ text: String) { shortcutLog.log("\(text, privacy: .public)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ContinueResultValue> & ProvidesDialog {
        let canOpen = systemContext.currentMode.canContinueInForeground
        // The Apple Music permission prompt can't appear in the background.
        if MPMediaLibrary.authorizationStatus() == .notDetermined, canOpen {
            try await continueInForeground("Second Chair needs to ask for access to Apple Music first.", alwaysConfirm: false)
        }
        let player = SystemMusicPhonePlayer()
        // Whether the Mac was connected when the action read its state. An
        // offline Mac can leave no song to continue, which is not the song's
        // fault (20 November 2026, a CarPlay automation with the Mac asleep).
        var macConnected = true
        var title: String?
        // Within Shortcuts' time: before 25 November 2026 a run in the car took
        // 18 minutes and Shortcuts said "an unknown error occurred".
        var outcome = try await ShortcutRemote.run { remote in
            let state = try await remote.read()
            macConnected = state.macConnected
            title = state.playback?.track?.title
            return await remote.handover(record: { Self.log($0) })
                .continueOnPhone(with: player, timeout: canOpen ? 6 : 10, within: Self.timeLimit, from: .shortcuts)
        }
        if outcome == .didNotStart, canOpen {
            try await continueInForeground("Open Second Chair to start the song on your \(ThisDevice.name)?", alwaysConfirm: false)
            outcome = try await ShortcutRemote.run { remote in
                try await remote.read()
                return await remote.handover(record: { Self.log($0) }).continueOnPhone(with: player, within: Self.timeLimit, from: .shortcuts)
            }
        }
        let dialog: IntentDialog
        let value: ContinueResultValue
        switch outcome {
        case .continued: (value, dialog) = (.continued, "Continuing on your \(ThisDevice.name).")
        case .macStillPlaying: (value, dialog) = (.continuedMacStillPlaying, "Playing on your \(ThisDevice.name), but your Mac didn’t pause.")
        // Only the song that moved pauses (14 December 2026).
        case .continuedMacMovedOn: (value, dialog) = (.continuedMacStillPlaying, IntentDialog(stringLiteral: ContinueOutcome.macMovedOnMessage))
        // Nothing new on the Mac since the last time, as on the next drive
        // with a CarPlay automation: carry on with what the phone has.
        case .resumedHere: (value, dialog) = (.resumedOnIPhone, "Continuing where your \(ThisDevice.name) left off.")
        case .alreadyPlayingHere: (value, dialog) = (.alreadyPlaying, "Already playing on your \(ThisDevice.name).")
        // Not live: the Mac's last-known song from where it last was.
        case .continuedWithoutMac(let away): (value, dialog) = (.resumedLastKnown, IntentDialog(stringLiteral: ContinueOutcome.withoutMacMessage(away, title: title)))
        case .unavailable where !macConnected: throw ShortcutError(ShortcutError.notConnected)
        case .unavailable: throw ShortcutError("Nothing on your Mac can be continued here. The song has to be in Apple Music.")
        case .notAllowed: throw ShortcutError("Allow access to Apple Music in Settings to continue listening on your \(ThisDevice.name).")
        case .didNotStart: throw ShortcutError(ContinueOutcome.didNotStartMessage(here: player.nowPlaying()))
        case .busy: throw ShortcutError(HandoverGate.busyMessage)
        // Only with a song to expect, which an action doesn't give.
        case .songChanged: throw ShortcutError("Your Mac is playing another song now. Try again.")
        // Only for widgets: an action replaces, as its description says.
        case .wouldReplace: throw ShortcutError("Nothing was moved.")
        }
        guard opensMusic else { return .result(value: value, dialog: dialog) }
        return .result(value: value, opensIntent: OpenURLIntent(SystemMusicPhonePlayer.appURL), dialog: dialog)
    }
}

/// Continue on Mac as an action: the song playing in Apple Music here, on
/// the Mac from the same point, when it's in the Mac's queue.
struct ContinueOnMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue on Mac"
    static let description: IntentDescription? = IntentDescription("Plays the song from this phone on your computer from the same point, then pauses Music here. A song from outside your library plays from its own album there. If the song can’t be played there, nothing changes and Music here carries on. A playlist or album that isn’t in your library is only added if you’ve chosen Add to Library in Settings.", resultValueName: "Continue Result")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<ContinueResultValue> & ProvidesDialog {
        let player = SystemMusicPhonePlayer()
        let began = Date()
        let outcome = try await ShortcutRemote.run { remote in
            try await remote.read()
            let handover = remote.handover()
            let outcome = await handover.sendBackToMac(with: player, from: .shortcuts,
                                                       patience: Handover.shortcutPatience(after: Date().timeIntervalSince(began)))
            return (outcome: outcome, keptOut: handover.playedStationInsteadOfAdding, station: handover.stationFollows)
        }
        // From a station: the song first, then the station. The result that
        // saved shortcuts look for, not given between 24 and 25 December 2026.
        let done: ContinueResultValue = outcome.station ? .continuedAsStation : .continuedOnMac
        let stillHere = player.nowPlaying()?.isPlaying == true ? " Music is still playing on your \(ThisDevice.name)." : ""
        // Set to Ask Every Time, an action can't ask, so a playlist or album
        // outside the library went as its song's station: say why, once, in
        // the action's own answer rather than a notification (28 November 2026).
        if outcome.outcome == .sentBack, outcome.keptOut {
            return .result(value: done, dialog: "Continuing this song on your Mac. A playlist or album that isn’t in your library is only added if you’ve chosen Add to Library in Settings.")
        }
        switch outcome.outcome {
        case .sentBack: return .result(value: done, dialog: "Continuing on your Mac.")
        // Only the song that moved pauses (14 December 2026).
        case .sentKeptHere:
            return .result(value: done, dialog: IntentDialog(stringLiteral: SendBackOutcome.keptHereMessage))
        case .macPlaysOther: throw ShortcutError(SendBackOutcome.macPlaysOtherMessage + stillHere)
        case .wouldReplace: throw ShortcutError("Nothing was moved.")
        case .nothingPlayingHere: throw ShortcutError("Nothing is playing in Apple Music on your \(ThisDevice.name).")
        case .macRefused: throw ShortcutError("Couldn’t start playback on your Mac." + stillHere)
        case .macDidNotStart: throw ShortcutError("Your Mac didn’t respond. Try again." + stillHere)
        // Only where someone is asked, which an action never is.
        case .cancelled, .needsLibraryChoice, .libraryAddFailed: throw ShortcutError("Nothing was moved.")
        case .busy: throw ShortcutError(HandoverGate.busyMessage)
        case .songChanged: throw ShortcutError("Your \(ThisDevice.name) has moved on to another song. Try again.")
        }
    }
}
