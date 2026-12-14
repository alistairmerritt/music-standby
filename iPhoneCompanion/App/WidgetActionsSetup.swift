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
                // Without the Mac, only an asleep Mac's song continues here:
                // closed or lost, it may still be playing, and couldn't be
                // paused (15 December 2026, review §11). Shortcuts still
                // continue either way, as their description says.
                let away = state.macConnected ? nil : (state.macAway ?? .lost)
                if let away, away != .asleep {
                    WidgetSnapshot.publish(WidgetSnapshot.from(state, previous: WidgetSnapshot.load()), confirmed: true)
                    throw ShortcutError(away == .quit ? "Second Chair isn’t open on your Mac." : ShortcutError.notConnected)
                }
                // The widget's song, still the Mac's (14–15 December 2026):
                // the hand-over checks it against the state just read, once
                // no other hand-over is running. If not, the widgets catch
                // up with the Mac's song, and nothing moves.
                let outcome = await remote.handover().continueOnPhone(with: player, within: ContinueOnIPhoneIntent.timeLimit, from: .widget,
                                                                      expecting: expected)
                if outcome == .songChanged {
                    WidgetSnapshot.publish(WidgetSnapshot.from(state, previous: WidgetSnapshot.load()), confirmed: true)
                }
                return outcome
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
            case .busy: throw WidgetActionError(message: HandoverGate.busyMessage)
            case .songChanged: throw WidgetActionError(message: "Your Mac is playing another song now. Try again.")
            }
        }
        continueOnMac = { expected in
            let player = PhoneListening.shared.player
            // The widget's song, still this iPhone's (14–15 December 2026):
            // the hand-over checks it against Apple Music here once no other
            // hand-over is running. If not, the widgets catch up with what
            // Apple Music has now, and nothing moves.
            let outcome = try await ShortcutRemote.run { remote in
                try await remote.read()
                return await remote.handover().sendBackToMac(with: player, from: .widget, expecting: expected)
            }
            PhoneListening.shared.set(player.nowPlaying())
            switch outcome {
            case .sentBack, .sentAsStation: return
            case .nothingPlayingHere: throw WidgetActionError(message: "Nothing is playing in Apple Music on your iPhone.")
            case .macRefused: throw WidgetActionError(message: "Couldn’t start playback on your Mac.")
            case .macDidNotStart: throw WidgetActionError(message: "Your Mac didn’t respond. Try again.")
            // Only where someone is asked, which a widget never is.
            case .cancelled, .needsLibraryChoice, .libraryAddFailed: throw WidgetActionError(message: "Nothing was moved.")
            case .busy: throw WidgetActionError(message: HandoverGate.busyMessage)
            case .songChanged: throw WidgetActionError(message: player.nowPlaying()?.track == nil
                ? "Nothing is playing in Apple Music on your iPhone."
                : "Your iPhone has moved on to another song. Try again.")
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
        // On screen too: Home reads Apple Music here itself; this is for
        // the widgets, at once.
        refreshListening = {
            PhoneListening.shared.set(PhoneListening.shared.player.nowPlaying())
            PhoneListening.shared.publishLatest()
            _ = try? await ShortcutRemote.run { remote in
                let state = try await remote.read()
                WidgetSnapshot.publish(WidgetSnapshot.from(state, previous: WidgetSnapshot.load()), confirmed: true)
            }
        }
    }
}
