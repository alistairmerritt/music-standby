import StandByKit
import SwiftUI

/// What one of Home's Continue Listening buttons does (14 December 2026,
/// adaptive listening). Each acts on the song Home shows above it, the
/// session that leads (`ListeningState`): moving it to the other device
/// comes first, carrying on where it is comes second.
enum ContinueAction: Hashable {
    /// Continue on iPhone under the Mac's song: that song moves here.
    case macToPhone
    /// Continue on Mac under this iPhone's song: that song moves to the Mac.
    case phoneToMac
    /// Continue on Mac under the Mac's own paused song: it plays on there.
    case resumeMac
    /// Continue on iPhone under this iPhone's paused song: it plays on here.
    case resumePhone
    /// Open Apple Music, where the iPhone's song has its controls.
    case openMusic

    var direction: HandoffDirection? {
        switch self {
        case .macToPhone: .toPhone
        case .phoneToMac: .toMac
        case .resumeMac, .resumePhone, .openMusic: nil
        }
    }

    var title: String {
        switch self {
        case .macToPhone, .resumePhone: "Continue on iPhone"
        case .phoneToMac, .resumeMac: "Continue on Mac"
        case .openMusic: "Open Apple Music"
        }
    }

    var workingTitle: String {
        switch self {
        case .macToPhone, .resumePhone: "Continuing on iPhone…"
        case .phoneToMac, .resumeMac: "Continuing on Mac…"
        case .openMusic: title
        }
    }

    var symbol: String {
        switch self {
        case .macToPhone, .resumePhone: "iphone"
        case .phoneToMac, .resumeMac: "laptopcomputer"
        case .openMusic: "arrow.up.forward.app"
        }
    }
}

/// A hand-over's progress and what it ended with, kept by Home rather than
/// by the buttons: as the music moves, the buttons move between the floor
/// (under the Mac's song) and the iPhone's song, and the words and the
/// library question go with them.
@MainActor
@Observable
final class ContinueListeningRun {
    struct Outcome: Equatable {
        var text: String
        var isFailure: Bool
    }

    var working: ContinueAction?
    var result: Outcome?
    /// Continue on Mac's question about the library, while it's open.
    var libraryPrompt: LibraryPrompt?
    /// The last hand-over stopped with nothing moved (Cancel): no ripple, no words.
    @ObservationIgnored var stoppedQuietly = false

    /// The sheet answers Cancel itself when it goes (`LibraryChoiceSheet`):
    /// by now SwiftUI has cleared `libraryPrompt`, so there's nothing to answer here.
    func libraryPromptClosed() {
        libraryPrompt?.answer(.cancel)
        libraryPrompt = nil
    }
}

/// Home's Continue Listening: the one prominent button, and a quieter second
/// (21 November 2026 redesign; 14 December 2026, adaptive listening).
/// - Under the Mac's song: Continue on iPhone moves it here; while the Mac
///   is paused, Continue on Mac plays it on there.
/// - Under this iPhone's song: Continue on Mac moves it to the Mac; Open
///   Apple Music while it plays, or Continue on iPhone while it's paused.
///
/// Both always act on the song shown, and check it's still the song before
/// they do. A direction that can't be used now is left out, except Continue
/// on Mac under the iPhone's song, which waits greyed while the Mac is
/// away, so the iPhone's buttons don't come and go with the Mac. With
/// nothing wrong there's no status row; a problem shows as a note with its
/// fix, in place of the buttons it stops.
struct ContinueListeningArea: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let runner: ContinueListeningRun
    /// The sessions, and which leads: the buttons are for its song.
    let listening: ListeningState
    /// The Mac's state is current, so it can be asked to play.
    let macIsLive: Bool
    /// Why the Mac can't be asked now, in a few words; nil while it can.
    var macAwayReason: String? = nil
    /// Whether Continue Listening can work, and what to do if not. Nil when
    /// there's nothing to say yet.
    let status: ContinueListeningStatus?
    let allowAppleMusic: (_ canAsk: Bool) async -> Void
    /// Continue Listening's setup, from the first run.
    let setUp: () -> Void

    private var phone: PhoneListening { .shared }
    private var player: SystemMusicPhonePlayer { phone.player }
    private var shown: DeviceSession? { listening.primarySession }
    private var macPlaying: Bool { listening.mac?.isPlaying == true }
    private var phonePlaying: Bool { listening.iPhone?.isPlaying == true }

    /// A status that stops both directions: the Mac's Music isn't connected,
    /// or Apple Music here isn't allowed.
    private var blocked: Bool {
        switch status {
        case .setUpOnMac?, .reconnectOnMac?, .allowAppleMusic?: true
        default: false
        }
    }

    /// The Mac's song can move here: not when this iPhone already plays it.
    private var offersMacToPhone: Bool {
        #if DEBUG
        // Screenshots of nothing playing hide the demo Mac's song, as a real Mac would have none.
        if HomeScreenshot.nothingPlaying { return false }
        #endif
        guard !blocked, status != .needsAppleMusic, macIsLive, model.canContinueOnPhone, let mac = listening.mac else { return false }
        return !(phonePlaying && listening.iPhone?.track.isSameSong(as: mac.track) == true)
    }

    /// Any Apple Music song can go to the Mac: one its queue doesn't have
    /// goes as its station. Not a song of this iPhone's own, outside Apple Music.
    private var offersPhoneToMac: Bool {
        !blocked && listening.iPhone?.track.catalogID != nil
    }

    /// The buttons shown, moving the song first.
    private var order: [ContinueAction] {
        guard let shown else { return [] }
        switch shown.device {
        case .mac:
            var actions: [ContinueAction] = []
            if offersMacToPhone { actions.append(.macToPhone) }
            if macIsLive, !shown.isPlaying { actions.append(.resumeMac) }
            return actions
        case .iPhone:
            var actions: [ContinueAction] = []
            if offersPhoneToMac { actions.append(.phoneToMac) }
            actions.append(shown.isPlaying ? .openMusic : .resumePhone)
            return actions
        }
    }

    private func isEnabled(_ action: ContinueAction) -> Bool {
        action == .phoneToMac ? macIsLive : true
    }

    var body: some View {
        VStack(spacing: 14) {
            // A problem shows only when there is something to continue.
            if listening.primary != nil, let note { note }
            // The buttons are slots, not actions: through a hand-over the
            // first button stays the same button and morphs, its words,
            // symbol and colour changing in place, rather than one button
            // fading out for another to fade in (Alistair, 23 November 2026:
            // "much more fluid").
            ForEach(Array(order.enumerated()), id: \.offset) { slot, action in
                button(action, prominent: slot == 0)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            }
            if let result = runner.result {
                Text(result.text)
                    .font(.footnote)
                    .foregroundStyle(result.isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            }
        }
        // One spring for all of it, the same as the panel's, with no delays.
        .animation(.smooth(duration: 0.45), value: order)
        .animation(.smooth(duration: 0.45), value: macIsLive)
        .animation(.smooth(duration: 0.45), value: runner.working)
        .animation(.smooth(duration: 0.45), value: runner.result)
        .onChange(of: [macPlaying, phonePlaying]) { runner.result = nil }
        #if DEBUG
        .onChange(of: DemoHandover.shared.autoRuns) {
            Task { await run(DemoHandover.shared.autoDirection == .toPhone ? .macToPhone : .phoneToMac) }
        }
        #endif
    }

    private func button(_ action: ContinueAction, prominent: Bool) -> some View {
        let enabled = isEnabled(action)
        let detail = detail(for: action)
        return VStack(spacing: 8) {
            Button {
                Task { await run(action) }
            } label: {
                HStack(spacing: 8) {
                    if runner.working == action {
                        ProgressView()
                            .transition(.opacity.combined(with: .scale(scale: 0.6)))
                    } else {
                        Image(systemName: action.symbol)
                            .contentTransition(.symbolEffect(.replace))
                            .transition(.opacity.combined(with: .scale(scale: 0.6)))
                    }
                    Text(runner.working == action ? action.workingTitle : action.title)
                        .contentTransition(.interpolate)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(ContinueButtonStyle(prominent: prominent))
            .disabled(runner.working != nil || !enabled)
            .accessibilityHint(detail)
            if runner.result == nil {
                // Home keeps this area where it is through a hand-over, so a
                // line more or less here would move the button above it. Two
                // lines held: the tapped button stays put, whichever words
                // come under it.
                ZStack(alignment: .top) {
                    Text(verbatim: "\n").font(.footnote).hidden()
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .contentTransition(.interpolate)
                        .opacity(enabled ? 1 : 0.5)
                }
                .accessibilityHidden(true)
            }
        }
    }

    /// What will happen, including what will pause and what will be
    /// replaced, so nothing needs confirming. "Will pause" only when the
    /// other side is playing (Alistair, 23 November 2026).
    private func detail(for action: ContinueAction) -> String {
        switch action {
        case .macToPhone:
            if phonePlaying { return "Replaces what’s playing on this iPhone." + (macPlaying ? " Your Mac will pause." : "") }
            return (model.macSongHasNoCatalogID
                ? "Finds this song in Apple Music and picks up from the same point."
                : "Picks up here from the same point.")
                + (macPlaying ? " Your Mac will pause." : "")
        case .phoneToMac:
            if let macAwayReason, !macIsLive { return macAwayReason }
            let iPhoneWillPause = phonePlaying ? " Your iPhone will pause." : ""
            if macPlaying { return "Replaces what’s playing on your Mac." + iPhoneWillPause }
            return model.macQueuePosition(of: listening.iPhone?.track.catalogID) != nil
                ? "Picks up on your Mac from the same point." + iPhoneWillPause
                : "Picks up on your Mac. If your Mac can’t play this playlist or album, it plays the song’s station."
        case .resumeMac: return "Plays on your Mac from where it paused."
        case .resumePhone: return "Plays on this iPhone from where it paused."
        case .openMusic: return "Pause, skip and more are in Apple Music."
        }
    }

    // MARK: Running

    private func run(_ action: ContinueAction) async {
        switch action {
        case .openMusic:
            openURL(SystemMusicPhonePlayer.appURL)
        case .resumeMac:
            await resumeMac()
        case .resumePhone:
            resumePhone()
        case .macToPhone, .phoneToMac:
            await handOver(action)
        }
    }

    /// The song shown, still the Mac's: then it plays on.
    private func resumeMac() async {
        guard let shown, shown.device == .mac else { return }
        runner.result = nil
        guard model.macTrack.map({ $0.title == shown.track.title && $0.artist == shown.track.artist }) == true else {
            runner.result = .init(text: "The song on your Mac changed. Try again.", isFailure: true)
            return
        }
        runner.working = .resumeMac
        await model.send(.play)
        runner.working = nil
    }

    /// The song shown, still this iPhone's: then Apple Music plays on.
    private func resumePhone() {
        guard let shown, shown.device == .iPhone else { return }
        runner.result = nil
        let here = phone.readNow(macTrack: model.macTrack)
        guard here?.isSong(shown.track) == true else {
            phone.set(here)
            runner.result = .init(text: "The song on this iPhone changed. Try again.", isFailure: true)
            return
        }
        #if DEBUG
        if ScreenshotMode.stagesPhone { return }
        #endif
        player.resume()
        phone.set(player.nowPlaying())
    }

    private func handOver(_ action: ContinueAction) async {
        guard let direction = action.direction, let shown else { return }
        runner.working = action
        runner.result = nil
        // The song shown is the song that moves. Checked before anything
        // starts: Apple Music here, or the Mac, may have moved on since
        // Home last looked.
        if direction == .toMac {
            let here = phone.readNow(macTrack: model.macTrack)
            guard here?.isSong(shown.track) == true else {
                phone.set(here)
                runner.result = .init(text: "The song on this iPhone changed. Try again.", isFailure: true)
                runner.working = nil
                return
            }
        } else if model.macTrack.map({ $0.title == shown.track.title && $0.artist == shown.track.artist }) != true {
            runner.result = .init(text: "The song on your Mac changed. Try again.", isFailure: true)
            runner.working = nil
            return
        }
        HandoffMoment.shared.begin(direction)
        // The ripple and the firm tap land the moment the music moves, while
        // the hand-over finishes off (HandoffMoment, 23 November 2026).
        var landed = false
        let arrived: @MainActor () -> Void = {
            guard !landed else { return }
            landed = true
            // Chosen just now, so the iPhone's session leads from here.
            if direction == .toPhone { PhoneListening.shared.chose() }
            HandoffMoment.shared.land(direction)
        }
        let outcome: ContinueListeningRun.Outcome?
        #if DEBUG
        if ScreenshotMode.isOn {
            outcome = await DemoHandover.shared.run(direction, model: model, arrived: arrived).map { .init(text: $0.text, isFailure: $0.isFailure) }
        } else {
            outcome = direction == .toPhone ? await continueHere(arrived) : await sendBack(arrived)
        }
        #else
        outcome = direction == .toPhone ? await continueHere(arrived) : await sendBack(arrived)
        #endif
        runner.result = outcome
        if runner.stoppedQuietly {
            runner.stoppedQuietly = false
            HandoffMoment.shared.fail()
        } else if outcome == nil || outcome?.isFailure == false {
            arrived()
        } else if !landed {
            HandoffMoment.shared.fail()
        } else {
            // It moved, then something failed (the Mac wouldn't pause): show what's real.
            HandoffMoment.shared.forgetAssumption()
        }
        phone.set(phone.readNow(macTrack: model.macTrack))
        runner.working = nil
    }

    private func continueHere(_ arrived: @escaping @MainActor () -> Void) async -> ContinueListeningRun.Outcome? {
        // The Mac's song, always: not Apple Music here resumed, as the
        // untouched-Mac shortcut would (`Handover.continueOnPhone`).
        switch await model.continueOnPhone(with: player, takesTheMacsSong: true, arrived: arrived) {
        case .unavailable: .init(text: "This song couldn’t be found in Apple Music.", isFailure: true)
        case .notAllowed: .init(text: "Allow access to Apple Music in Settings to continue listening on your iPhone.", isFailure: true)
        case .didNotStart: .init(text: ContinueOutcome.didNotStartMessage(here: player.nowPlaying()), isFailure: true)
        // Stays here (17 November 2026): Home shows the song on the iPhone,
        // and Continue on Mac is at hand. The Shortcuts action still opens
        // Music unless told not to.
        case .continued, .macStillPlaying, .resumedHere, .alreadyPlayingHere: nil
        case .continuedWithoutMac(let away):
            .init(text: ContinueOutcome.withoutMacMessage(away, title: model.attributes?.track?.title), isFailure: false)
        }
    }

    /// Asks about adding a playlist or album to the library, before anything
    /// moves. The build-up stops while the sheet is open and starts again
    /// with the answer.
    private func askLibrary(_ question: LibraryQuestion) async -> LibraryAnswer {
        HandoffMoment.shared.fail()
        // A sheet from an earlier question that's somehow still open is that question's Cancel.
        runner.libraryPrompt?.answer(.cancel)
        // A second question (adding failed) comes just after the first sheet
        // went: give its dismissal time to finish, so the new one shows.
        if question.addFailed { try? await Task.sleep(for: .milliseconds(450)) }
        let answer = await LibraryPrompt.ask(question) { runner.libraryPrompt = $0 }
        runner.libraryPrompt = nil
        if answer != .cancel { HandoffMoment.shared.begin(.toMac) }
        return answer
    }

    private func sendBack(_ arrived: @escaping @MainActor () -> Void) async -> ContinueListeningRun.Outcome? {
        let outcome = await model.sendBackToMac(with: player, askLibrary: { await askLibrary($0) }, arrived: arrived)
        // Say only what's true now: headphones moving over can pause Apple Music here by themselves.
        let stillHere = player.nowPlaying()?.isPlaying == true ? " Music is still playing on your iPhone." : ""
        if [.cancelled, .needsLibraryChoice, .libraryAddFailed].contains(outcome) { runner.stoppedQuietly = true }
        return switch outcome {
        case .sentAsStation: .init(text: "Your Mac is playing the station, which started with another song.", isFailure: false)
        case .macRefused: .init(text: "Couldn’t start playback on your Mac." + stillHere, isFailure: true)
        case .macDidNotStart: .init(text: "Your Mac didn’t respond. Try again." + stillHere, isFailure: true)
        case .sentBack, .nothingPlayingHere: nil
        // Cancel: nothing moved, and the person knows why (marked above).
        case .cancelled, .needsLibraryChoice, .libraryAddFailed: nil
        }
    }

    /// A problem that stops Continue Listening, with its fix. Nothing when it's ready.
    private var note: Notice? {
        switch status {
        case .setUpOnMac?:
            Notice(symbol: "laptopcomputer", title: "Continue Listening isn’t set up.",
                   text: "Connect Music on your Mac to move your music between your Mac and iPhone.",
                   button: "Set Up", action: setUp)
        case .reconnectOnMac?:
            Notice(symbol: "laptopcomputer", title: "Reconnect Music on your Mac",
                   text: "Music on your Mac no longer recognises Second Chair.",
                   button: "Set Up", action: setUp)
        case .allowAppleMusic(let canAsk)?:
            Notice(symbol: "music.note", title: "Allow Apple Music",
                   text: "Continue Listening plays your music in Apple Music on this iPhone.",
                   button: canAsk ? "Allow" : "Open Settings") { Task { await allowAppleMusic(canAsk) } }
        case .needsAppleMusic?:
            // Only under the Mac's song, where Continue on iPhone would be:
            // a quiet line, not a box.
            listening.primary == .mac
                ? Notice(symbol: nil, title: nil, text: "Continue on iPhone needs an Apple Music subscription.", button: nil, action: nil)
                : nil
        case .ready?, nil:
            nil
        }
    }
}

/// The one accent on Home, or its quieter second.
/// Drawn rather than the system's bordered styles, so that a button going
/// from the accent to the quiet style blends its colour instead of switching
/// (23 November 2026).
private struct ContinueButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            // Greyed out, the quiet style's words go grey too: blue on the
            // faded grey was hard to read (Alistair, 23 November 2026).
            .foregroundStyle(prominent ? Color.white : isEnabled ? Color.accentColor : Color.primary.opacity(0.4))
            .padding(.horizontal, 20)
            .frame(minHeight: 50)
            .background(Capsule().fill(prominent ? Color.accentColor : Color.primary.opacity(isEnabled ? 0.12 : 0.07)))
            .contentShape(Capsule())
            .opacity(isEnabled || !prominent ? 1 : 0.45)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.smooth(duration: 0.2), value: configuration.isPressed)
    }
}

/// A short note on Home with, usually, one button to fix it.
struct Notice: View {
    let symbol: String?
    let title: String?
    let text: String
    let button: String?
    let action: (() -> Void)?

    var body: some View {
        if title == nil, button == nil {
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if let symbol {
                    Image(systemName: symbol).foregroundStyle(.secondary)
                }
                // The button goes under the words, so they have the full
                // width (the demo's banner wrapped to seven lines beside it,
                // 21 November 2026).
                VStack(alignment: .leading, spacing: 2) {
                    if let title { Text(title).font(.subheadline.weight(.semibold)) }
                    Text(text).font(.subheadline).foregroundStyle(.secondary)
                    if let button, let action {
                        Button(button, action: action)
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .padding(.top, 8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .background(.fill.quaternary, in: .rect(cornerRadius: 14))
            .accessibilityElement(children: .contain)
        }
    }
}
