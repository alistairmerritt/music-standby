import StandByKit

/// The widget's and controls' actions, done by the app (22 November 2026).
/// The same steps as the Shortcuts actions, in the background, without
/// opening Music. Errors read as the Shortcuts actions' do.
extension WidgetActions {
    func install(model: AppModel) {
        continueOnIPhone = { expected in
            let player = PhoneListening.shared.player
            var macConnected = true
            let outcome = try await ShortcutRemote.run { remote in
                let state = try await remote.read()
                macConnected = state.macConnected
                // The widget's song, still the Mac's (14 December 2026).
                // If not, the widgets catch up with the Mac's song, and nothing moves.
                if let expected, let track = state.playback?.track,
                   !ListeningTrack(title: track.title, artist: track.artist).isSameSong(as: expected) {
                    WidgetSnapshot.publish(WidgetSnapshot.from(state, previous: WidgetSnapshot.load()), confirmed: true)
                    throw ShortcutError("Your Mac is playing another song now. Try again.")
                }
                return await remote.handover().continueOnPhone(with: player, within: ContinueOnIPhoneIntent.timeLimit, from: .widget,
                                                               takesTheMacsSong: expected != nil)
            }
            switch outcome {
            case .continued, .macStillPlaying, .resumedHere, .alreadyPlayingHere, .continuedWithoutMac:
                // Chosen here: the widgets lead with this iPhone's session now.
                PhoneListening.shared.chose()
                PhoneListening.shared.set(player.nowPlaying())
                return
            case .unavailable where !macConnected: throw WidgetActionError(message: ShortcutError.notConnected)
            case .unavailable: throw WidgetActionError(message: "Nothing on your Mac can be continued here. The song has to be in Apple Music.")
            case .notAllowed: throw WidgetActionError(message: "Allow access to Apple Music in Settings to continue listening on your iPhone.")
            case .didNotStart: throw WidgetActionError(message: ContinueOutcome.didNotStartMessage(here: player.nowPlaying()))
            }
        }
        continueOnMac = { expected in
            let player = PhoneListening.shared.player
            // The widget's song, still this iPhone's. If not, the widgets
            // catch up with what Apple Music has now, and nothing moves.
            if let expected {
                let here = player.nowPlaying()
                guard here?.isSong(expected) == true else {
                    PhoneListening.shared.set(here)
                    throw WidgetActionError(message: here?.track == nil
                        ? "Nothing is playing in Apple Music on your iPhone."
                        : "Your iPhone has moved on to another song. Try again.")
                }
            }
            let outcome = try await ShortcutRemote.run { remote in
                try await remote.read()
                return await remote.handover().sendBackToMac(with: player, from: .widget)
            }
            PhoneListening.shared.set(player.nowPlaying())
            switch outcome {
            case .sentBack, .sentAsStation: return
            case .nothingPlayingHere: throw WidgetActionError(message: "Nothing is playing in Apple Music on your iPhone.")
            case .macRefused: throw WidgetActionError(message: "Couldn’t start playback on your Mac.")
            case .macDidNotStart: throw WidgetActionError(message: "Your Mac didn’t respond. Try again.")
            // Only where someone is asked, which a widget never is.
            case .cancelled, .needsLibraryChoice, .libraryAddFailed: throw WidgetActionError(message: "Nothing was moved.")
            }
        }
        // The Live Activity card's buttons (experiment): straight to the relay,
        // as the Shortcuts actions do.
        playOrPauseOnMac = {
            do { _ = try await ShortcutRemote.run { try await $0.playOrPause() } } catch let error as ShortcutError {
                throw WidgetActionError(message: error.message)
            }
        }
        nextOnMac = {
            do { _ = try await ShortcutRemote.run { try await $0.run(.next) } } catch let error as ShortcutError {
                throw WidgetActionError(message: error.message)
            }
        }
        // The app is on screen by now: the request for the player is granted.
        showOnLockScreen = { await model.activateNowPlaying() }
    }
}
