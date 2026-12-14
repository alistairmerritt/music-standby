import StandByKit
import SwiftUI

/// A hand-over's direction, for Home's moment (`HandoffMoment`).
extension ContinueAction {
    var direction: HandoffDirection? {
        destination.map { $0 == .iPhone ? .toPhone : .toMac }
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
/// (21 November 2026 redesign; 14 December 2026, adaptive listening; 15
/// December 2026, review). Which buttons, their order and their words are
/// `ContinueOptions`, tested in StandByKit.
///
/// Both always act on the song shown, and the hand-over checks it's still
/// the song as it starts. With nothing wrong there's no status row; a
/// problem shows as a note with its fix, in place of the buttons it stops.
struct ContinueListeningArea: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var typeSize
    /// An iPhone on its side (14 December 2026): the actions in a row and no
    /// captions, which VoiceOver still reads as each button's hint.
    @Environment(\.continueInline) private var inline
    @Environment(\.continueButtonHeight) private var buttonHeight
    @Environment(\.continueSaysWhere) private var saysWhere
    let runner: ContinueListeningRun
    /// The sessions, and which leads: the buttons are for its song.
    let listening: ListeningState
    /// The Mac's state is current, so it can be asked to play.
    let macIsLive: Bool
    /// Why the Mac can't be asked now, in a few words; nil while it can.
    var macAwayReason: String? = nil
    /// Why the Mac said it went, while it's away.
    var macAway: MacAway? = nil
    /// Whether Continue Listening can work, and what to do if not. Nil when
    /// there's nothing to say yet.
    let status: ContinueListeningStatus?
    let allowAppleMusic: (_ canAsk: Bool) async -> Void
    /// Continue Listening's setup, from the first run.
    let setUp: () -> Void

    /// A hand-over that would replace a different song, while it's asked about.
    @State private var confirming: ContinueAction?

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

    private var options: ContinueOptions {
        var canContinueOnPhone = model.canContinueOnPhone
        #if DEBUG
        // Screenshots of nothing playing hide the demo Mac's song, as a real Mac would have none.
        if HomeScreenshot.nothingPlaying { canContinueOnPhone = false }
        #endif
        return .make(.init(listening: listening, macIsLive: macIsLive, macAwayReason: macAwayReason, macAway: macAway, blocked: blocked,
                           needsAppleMusic: status == .needsAppleMusic, canContinueOnPhone: canContinueOnPhone,
                           macSongHasNoCatalogID: model.macSongHasNoCatalogID,
                           macQueueHasPhoneSong: model.macQueuePosition(of: listening.iPhone?.track.catalogID) != nil))
    }

    var body: some View {
        let options = options
        VStack(spacing: 14) {
            // A problem shows only when there is something to continue.
            if listening.primary != nil, let note { note }
            if inline {
                inlineRow(options)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            } else if options.isPair {
                pair(options)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
            } else {
                // The buttons are slots, not actions: through a hand-over the
                // first button stays the same button and morphs, its words,
                // symbol and colour changing in place, rather than one button
                // fading out for another to fade in (Alistair, 23 November 2026:
                // "much more fluid").
                ForEach(Array(options.actions.enumerated()), id: \.offset) { _, action in
                    button(action, options: options)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                }
            }
            if let result = runner.result {
                Text(result.text)
                    .font(.footnote)
                    .foregroundStyle(result.isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: inline ? nil : .infinity)
                    .transition(.opacity)
            }
        }
        // One spring for all of it, the same as the panel's, with no delays.
        .animation(.smooth(duration: 0.45), value: options.actions)
        .animation(.smooth(duration: 0.45), value: options.isPair)
        .animation(.smooth(duration: 0.45), value: macIsLive)
        .animation(.smooth(duration: 0.45), value: runner.working)
        .animation(.smooth(duration: 0.45), value: runner.result)
        .onChange(of: [macPlaying, phonePlaying]) { runner.result = nil }
        // Only before stopping a different song at the destination (review §9).
        .confirmationDialog(confirming.flatMap { options.confirmations[$0]?.title } ?? "",
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { action in
            Button(options.confirmations[action]?.button ?? action.title) { Task { await run(action) } }
            Button("Cancel", role: .cancel) {}
        }
        // A widget's Continue that would replace a song asks here (14 December 2026).
        .onAppear { askForWidget(options) }
        .onChange(of: HandoverReview.shared.pending) { askForWidget(options) }
        .onChange(of: options.actions) { askForWidget(options) }
        .onChange(of: options.confirmations.count) { askForWidget(options) }
        #if DEBUG
        .onChange(of: DemoHandover.shared.autoRuns) {
            Task { await run(DemoHandover.shared.autoDirection == .toPhone ? .macToPhone : .phoneToMac) }
        }
        #endif
    }

    /// The same question as a tap's, for a widget's Continue that would
    /// replace a different song, once Home shows that hand-over.
    private func askForWidget(_ options: ContinueOptions) {
        guard confirming == nil, runner.working == nil,
              let action = HandoverReview.shared.take(shown: shown?.track, options: options) else { return }
        confirming = action
    }

    /// Taps ask first only before replacing a different song.
    private func tap(_ action: ContinueAction, options: ContinueOptions) {
        if options.confirmations[action] != nil {
            confirming = action
        } else {
            Task { await run(action) }
        }
    }

    /// `short`: in a row, "Continue" alone, the symbol saying where.
    private func button(_ action: ContinueAction, options: ContinueOptions, short: Bool = false) -> some View {
        let enabled = options.isEnabled(action)
        let prominent = options.prominent == action
        let caption = options.captions[action]
        return VStack(spacing: 8) {
            if inline, action == .openMusic {
                // In a row, Apple Music's way out as a symbol, as the
                // session row's (14 December 2026).
                RoundGlassButton(symbol: "arrow.up.forward.app", label: action.title, diameter: buttonHeight) { tap(action, options: options) }
                    .disabled(runner.working != nil || !enabled)
                    .accessibilityHint("Opens Apple Music.")
            } else {
            Button {
                tap(action, options: options)
            } label: {
                label(action, title: short ? "Continue" : action.title, short: short)
            }
            .buttonStyle(ContinueButtonStyle(kind: prominent ? .prominent : action == .openMusic ? .link : .quiet, compact: inline, height: buttonHeight))
            .disabled(runner.working != nil || !enabled)
            .accessibilityLabel(action.title)
            .accessibilityHint(caption ?? (action == .openMusic ? "Opens Apple Music." : ""))
            }
            if runner.result == nil, !inline, let caption {
                // Home keeps this area where it is through a hand-over, so a
                // line more or less here would move the button above it. Two
                // lines held: the tapped button stays put, whichever words
                // come under it.
                ZStack(alignment: .top) {
                    Text(verbatim: "\n").font(.footnote).hidden()
                    Text(caption)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .contentTransition(.interpolate)
                }
                .accessibilityHidden(true)
            }
        }
    }

    private func label(_ action: ContinueAction, title: String, short: Bool = false) -> some View {
        HStack(spacing: 8) {
            if runner.working == action {
                ProgressView()
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            } else if action != .openMusic {
                Image(systemName: action.symbol)
                    .contentTransition(.symbolEffect(.replace))
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
            Text(runner.working == action ? (short ? "Continuing…" : action.workingTitle) : title)
                .contentTransition(.interpolate)
                // In a row, one line: the link takes its own width, the
                // button the rest.
                .lineLimit(inline ? 1 : nil)
            // Leaves the app, as Apple's own links out do: the arrow after the words.
            if action == .openMusic {
                Image(systemName: action.symbol)
                    .font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: inline ? nil : .infinity)
    }

    /// On its side, one line of buttons that never runs past the room it's
    /// given. Two Continue pills say only "Continue" beside the artwork,
    /// their symbols saying where; and any pill does, rather than push the
    /// song off the screen. Found on an iPhone with the Mac out of reach:
    /// "Continue on Mac" and "Continue on iPhone" side by side, wider than
    /// the room beside the artwork (14 December 2026). VoiceOver always
    /// hears the whole title.
    @ViewBuilder private func inlineRow(_ options: ContinueOptions) -> some View {
        let pills = options.actions.filter { $0 != .openMusic }.count
        ViewThatFits(in: .horizontal) {
            if saysWhere || pills < 2 { inlineButtons(options, short: false) }
            inlineButtons(options, short: true)
        }
    }

    private func inlineButtons(_ options: ContinueOptions, short: Bool) -> some View {
        HStack(spacing: 10) {
            ForEach(Array(options.actions.enumerated()), id: \.offset) { _, action in
                if options.isPair {
                    // Both paused, both usable: one choice, so neither is
                    // greyed while the other runs.
                    Button {
                        tap(action, options: options)
                    } label: {
                        label(action, title: short ? "Continue" : action.title, short: short)
                    }
                    .buttonStyle(ContinueButtonStyle(kind: options.prominent == action ? .prominent : .quiet, compact: true, height: buttonHeight))
                    .disabled(runner.working != nil)
                    .accessibilityLabel(action.title)
                    .accessibilityHint(options.pairCaption ?? "")
                } else {
                    button(action, options: options, short: short)
                }
            }
        }
    }

    /// Both devices paused on the song shown: one choice, "Continue on" Mac
    /// or iPhone, side by side (stacked at the largest text sizes), with
    /// one line of words (review §6). The one that moves the song leads.
    private func pair(_ options: ContinueOptions) -> some View {
        VStack(spacing: 8) {
            Text("Continue on")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                ForEach(options.actions, id: \.self) { action in
                    Button {
                        tap(action, options: options)
                    } label: {
                        label(action, title: action.shortTitle)
                    }
                    .buttonStyle(ContinueButtonStyle(kind: options.prominent == action ? .prominent : .quiet))
                    .disabled(runner.working != nil)
                    .accessibilityLabel(action.title)
                    .accessibilityHint(options.pairCaption ?? "")
                }
            }
            if runner.result == nil, let caption = options.pairCaption {
                ZStack(alignment: .top) {
                    Text(verbatim: "\n").font(.footnote).hidden()
                    Text(caption)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .contentTransition(.interpolate)
                }
                .accessibilityHidden(true)
            }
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
            runner.result = .init(text: "The song on this \(ThisDevice.name) changed. Try again.", isFailure: true)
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
        // The song shown is the song that moves: the hand-over checks it
        // (`expecting`) once no other hand-over is running, just before
        // anything starts (14 December 2026).
        let expected = shown.track
        HandoffMoment.shared.begin(direction)
        // The ripple and the firm tap land the moment the music moves, while
        // the hand-over finishes off (HandoffMoment, 23 November 2026).
        var landed = false
        let arrived: @MainActor () -> Void = {
            guard !landed else { return }
            landed = true
            // Chosen just now, so the iPhone's session leads from here.
            if direction == .toPhone { PhoneListening.shared.chose() }
            HandoffMoment.shared.land(direction, track: expected, macRevision: model.attributes?.revision)
        }
        let outcome: ContinueListeningRun.Outcome?
        #if DEBUG
        if ScreenshotMode.isOn {
            outcome = await DemoHandover.shared.run(direction, model: model, arrived: arrived).map { .init(text: $0.text, isFailure: $0.isFailure) }
        } else {
            outcome = direction == .toPhone ? await continueHere(expected, arrived) : await sendBack(expected, arrived)
        }
        #else
        outcome = direction == .toPhone ? await continueHere(expected, arrived) : await sendBack(expected, arrived)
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

    private func continueHere(_ expected: ListeningTrack, _ arrived: @escaping @MainActor () -> Void) async -> ContinueListeningRun.Outcome? {
        // The Mac's song, always: not Apple Music here resumed, as the
        // untouched-Mac shortcut would (`Handover.continueOnPhone`).
        switch await model.continueOnPhone(with: player, expecting: expected, arrived: arrived) {
        case .busy: .init(text: HandoverGate.busyMessage, isFailure: true)
        case .songChanged: .init(text: "The song on your Mac changed. Try again.", isFailure: true)
        case .unavailable: .init(text: "This song couldn’t be found in Apple Music.", isFailure: true)
        case .notAllowed: .init(text: "Allow access to Apple Music in Settings to continue listening on your \(ThisDevice.name).", isFailure: true)
        case .didNotStart: .init(text: ContinueOutcome.didNotStartMessage(here: player.nowPlaying()), isFailure: true)
        // Stays here (17 November 2026): Home shows the song on the iPhone,
        // and Continue on Mac is at hand. The Shortcuts action still opens
        // Music unless told not to.
        case .continued, .macStillPlaying, .resumedHere, .alreadyPlayingHere: nil
        case .continuedWithoutMac(let away):
            .init(text: ContinueOutcome.withoutMacMessage(away, title: model.attributes?.track?.title), isFailure: false)
        // Only the song that moved pauses (14 December 2026).
        case .continuedMacMovedOn: .init(text: ContinueOutcome.macMovedOnMessage, isFailure: false)
        // Home asks first, so this is only for widgets.
        case .wouldReplace: .init(text: "Nothing moved.", isFailure: true)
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

    private func sendBack(_ expected: ListeningTrack, _ arrived: @escaping @MainActor () -> Void) async -> ContinueListeningRun.Outcome? {
        let outcome = await model.sendBackToMac(with: player, expecting: expected, askLibrary: { await askLibrary($0) }, arrived: arrived)
        // Say only what's true now: headphones moving over can pause Apple Music here by themselves.
        let stillHere = player.nowPlaying()?.isPlaying == true ? " Music is still playing on your \(ThisDevice.name)." : ""
        if [.cancelled, .needsLibraryChoice, .libraryAddFailed].contains(outcome) { runner.stoppedQuietly = true }
        return switch outcome {
        case .sentAsStation: .init(text: "Your Mac is playing the station, which started with another song.", isFailure: false)
        // Only the song that moved pauses (14 December 2026).
        case .sentKeptHere: .init(text: SendBackOutcome.keptHereMessage, isFailure: false)
        case .macPlaysOther: .init(text: SendBackOutcome.macPlaysOtherMessage + stillHere, isFailure: true)
        case .macRefused: .init(text: "Couldn’t start playback on your Mac." + stillHere, isFailure: true)
        case .macDidNotStart: .init(text: "Your Mac didn’t respond. Try again." + stillHere, isFailure: true)
        case .sentBack: nil
        case .nothingPlayingHere, .songChanged: .init(text: "The song on this \(ThisDevice.name) changed. Try again.", isFailure: true)
        case .busy: .init(text: HandoverGate.busyMessage, isFailure: true)
        // Home asks first, so this is only for widgets.
        case .wouldReplace: .init(text: "Nothing moved.", isFailure: true)
        // Cancel: nothing moved, and the person knows why (marked above).
        case .cancelled, .needsLibraryChoice, .libraryAddFailed: nil
        }
    }

    /// A problem that stops Continue Listening, with its fix. Nothing when it's ready.
    private var note: Notice? {
        switch status {
        case .setUpOnMac?:
            Notice(symbol: "laptopcomputer", title: "Continue Listening isn’t set up.",
                   text: "Connect Music on your Mac to move your music between your Mac and \(ThisDevice.name).",
                   button: "Set Up", action: setUp)
        case .reconnectOnMac?:
            Notice(symbol: "laptopcomputer", title: "Reconnect Music on your Mac",
                   text: "Music on your Mac no longer recognises Second Chair.",
                   button: "Set Up", action: setUp)
        case .allowAppleMusic(let canAsk)?:
            Notice(symbol: "music.note", title: "Allow Apple Music",
                   text: "Continue Listening plays your music in Apple Music on this \(ThisDevice.name).",
                   button: canAsk ? "Allow" : "Open Settings") { Task { await allowAppleMusic(canAsk) } }
        case .needsAppleMusic?:
            // Only under the Mac's song, where Continue on iPhone would be:
            // a quiet line, not a box.
            listening.primary == .mac
                ? Notice(symbol: nil, title: nil, text: "Continue on \(ThisDevice.name) needs an Apple Music subscription.", button: nil, action: nil)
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
    enum Kind {
        /// Filled with the accent colour: the one to tap.
        case prominent
        /// A grey capsule with accent words, as `.bordered`.
        case quiet
        /// Words alone, as Apple's links out of an app (review §4: a native
        /// secondary style for Open Apple Music).
        case link
    }

    let kind: Kind
    /// An iPhone on its side (14 December 2026, from review): smaller, its
    /// own width, in Liquid Glass with plain words, so the song leads.
    var compact = false
    /// Compact: the capsule's height to the eye, inside 44 to the finger.
    var height: CGFloat = 44
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        if compact { compactBody(configuration) } else { fullBody(configuration) }
    }

    private func compactBody(_ configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.primary.opacity(isEnabled ? 1 : 0.4))
            .padding(.horizontal, height < 44 ? 15 : 18)
            .frame(minHeight: height)
            .background { Capsule().fill(.clear).glassEffect(.regular.interactive(), in: .capsule) }
            .padding(.vertical, max(0, (44 - height) / 2))
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.smooth(duration: 0.2), value: configuration.isPressed)
    }

    private func fullBody(_ configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(kind == .link ? .regular : .medium))
            // Greyed out, the quiet style's words go grey too: blue on the
            // faded grey was hard to read (Alistair, 23 November 2026).
            .foregroundStyle(kind == .prominent ? Color.white : isEnabled ? Color.accentColor : Color.primary.opacity(0.4))
            .padding(.horizontal, 20)
            .frame(minHeight: kind == .link ? 44 : 50)
            .background {
                switch kind {
                case .prominent: Capsule().fill(Color.accentColor)
                case .quiet: Capsule().fill(Color.primary.opacity(isEnabled ? 0.12 : 0.07))
                case .link: Color.clear
                }
            }
            .contentShape(Capsule())
            .opacity(isEnabled || kind != .prominent ? 1 : 0.45)
            .opacity(configuration.isPressed && kind == .link ? 0.5 : 1)
            .scaleEffect(configuration.isPressed && kind != .link ? 0.98 : 1)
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

extension EnvironmentValues {
    /// Continue Listening in a row, without captions (`ContinueListeningArea`).
    @Entry var continueInline = false
    /// In a row, how tall the buttons are to the eye: 36 beside the artwork,
    /// as the Settings capsule; 44 with the song alone. Always 44 to the
    /// finger (14 December 2026, from review).
    @Entry var continueButtonHeight: CGFloat = 44
    /// In a row, whether two Continue pills say where ("Continue on Mac")
    /// or only "Continue", leaving it to their symbols, beside the artwork.
    /// Either way, a row that wouldn't fit says only "Continue".
    @Entry var continueSaysWhere = true
}
