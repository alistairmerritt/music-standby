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

private extension ContinueAction {
    /// Its place in a row: one for Continue, either way, and one for Open in
    /// Apple Music. Never two of a kind at once (`ContinueOptions`).
    var slot: String { self == .openMusic ? "openMusic" : "continue" }
}

/// Home's Continue Listening: the one prominent button, and a quieter second
/// (21 November 2026 redesign; 14 December 2026, adaptive listening). Which
/// is which, and their words, are `ContinueOptions`, tested in StandByKit.
///
/// Two places that never move (19 December 2026, Direction D.1, from
/// review): a button, for what can be done now, and a link under it.
/// Continue has the button and Open in Apple Music the link. When the Mac
/// can't be asked to play, Continue stays in its place, greyed, with why
/// under it, and nothing takes its blue (21 December 2026, from use
/// on the iPhone: Open in Apple Music had been promoted to the button).
/// What Continue does isn't spelled out (20 December 2026, from review):
/// VoiceOver says it as the button's hint, and a hand-over that would stop
/// another song asks first.
///
/// Both always act on the song shown, and the hand-over checks it's still
/// the song as it starts. With nothing wrong there's no status row; a
/// problem shows as a note with its fix, in place of the buttons it stops.
struct ContinueListeningArea: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.compactHome) private var shortScreen
    /// An iPhone on its side (14 December 2026): the actions in a row and no
    /// captions, which VoiceOver still reads as each button's hint.
    @Environment(\.continueInline) private var inline
    @Environment(\.continueButtonHeight) private var buttonHeight
    /// Home's contained player (20 December 2026, Direction E.3): Open in
    /// Apple Music is an icon on the player's first line, so it has no row
    /// here unless it's the button.
    @Environment(\.continueMusicAsIcon) private var musicAsIcon
    let runner: ContinueListeningRun
    /// The sessions, and which leads: the buttons are for its song.
    let listening: ListeningState
    /// The session the buttons are for: nil for the one that leads, or the
    /// other device's, in its own sheet (14 December 2026, from review).
    var device: ListeningDevice? = nil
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
    /// Open in Apple Music: the song of the session shown, as a tap on its
    /// title opens it (19 December 2026, `SongLinks.openInAppleMusic`).
    /// Without it, Apple Music itself opens.
    var openInMusic: ((ListeningDevice) async -> Void)? = nil
    /// Reconnect, offered beside why Continue waits only where it can help:
    /// not for a Mac that's asleep, nor while connecting (21 December 2026).
    var reconnect: (() -> Void)? = nil

    /// A hand-over that would replace a different song, while it's asked about.
    @State private var confirming: ContinueAction?
    /// In a sheet, the buttons as they were when its hand-over began: once
    /// the song has moved there's nothing left to continue, and the sheet
    /// closes on its own a moment later, so they stay put until then.
    @State private var held: ContinueOptions?

    private var phone: PhoneListening { .shared }
    private var player: SystemMusicPhonePlayer { phone.player }
    private var shownSong: [String] { (shown?.track).map { [$0.title, $0.artist] } ?? [] }
    private var shown: DeviceSession? { device.flatMap(listening.session) ?? listening.primarySession }
    private var macPlaying: Bool { listening.mac?.isPlaying == true }
    /// The song shown could be continued, problems aside: not the last song
    /// of a Mac that's closed or out of reach, which shows Open in Apple
    /// Music alone (19 December 2026), so a problem with Continue isn't said
    /// under it.
    private var continuable: Bool { shown?.device != .mac || macIsLive || macAway == .asleep }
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
        if device != nil, runner.working != nil, let held { return held }
        return liveOptions
    }

    private var liveOptions: ContinueOptions {
        Self.options(model: model, listening: listening, device: device, macIsLive: macIsLive,
                     macAwayReason: macAwayReason, macAway: macAway, status: status)
    }

    /// The buttons for `device`'s song, or the one that leads: also for
    /// Home, which shows Open in Apple Music as an icon when it isn't the
    /// button (Direction E.3).
    static func options(model: AppModel, listening: ListeningState, device: ListeningDevice?, macIsLive: Bool,
                        macAwayReason: String?, macAway: MacAway?, status: ContinueListeningStatus?) -> ContinueOptions {
        var canContinueOnPhone = model.canContinueOnPhone
        #if DEBUG
        // Screenshots of nothing playing hide the demo Mac's song, as a real Mac would have none.
        if HomeScreenshot.nothingPlaying { canContinueOnPhone = false }
        #endif
        let blocked = switch status {
        case .setUpOnMac?, .reconnectOnMac?, .allowAppleMusic?: true
        default: false
        }
        return .make(.init(listening: listening, macIsLive: macIsLive, macAwayReason: macAwayReason, macAway: macAway, blocked: blocked,
                           needsAppleMusic: status == .needsAppleMusic, canContinueOnPhone: canContinueOnPhone,
                           macSongHasNoCatalogID: model.macSongHasNoCatalogID,
                           macQueueHasPhoneSong: model.macQueuePosition(of: listening.iPhone?.track.catalogID) != nil),
                     for: device)
    }

    var body: some View {
        let options = options
        // A problem shows only when there is something to continue.
        let problem = shown != nil && continuable ? note : nil
        VStack(spacing: inline ? 14 : 0) {
            if inline {
                if let problem { problem }
                inlineRow(options)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                if let result = runner.result { resultWords(result) }
            } else {
                column(options, problem: problem)
            }
        }
        // One change for all of it, the same as the rest of Home.
        .animation(.home(reduceMotion: reduceMotion), value: options)
        .animation(.home(reduceMotion: reduceMotion), value: problem == nil)
        .animation(.home(reduceMotion: reduceMotion), value: runner.working)
        .animation(.home(reduceMotion: reduceMotion), value: runner.result)
        .onChange(of: [macPlaying, phonePlaying]) { runner.result = nil }
        // What went wrong was about the song before. Good news stays: a
        // station's first song is a change too, and its note is about that.
        .onChange(of: shownSong) {
            if runner.result?.isFailure == true { runner.result = nil }
        }
        .onChange(of: runner.working) { _, working in if working == nil { held = nil } }
        // Only before stopping a different song at the destination (review §9).
        .confirmationDialog(confirming.flatMap { options.confirmations[$0]?.title } ?? "",
                            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
                            titleVisibility: .visible, presenting: confirming) { action in
            Button(options.confirmations[action]?.button ?? action.title) { Task { await run(action) } }
            Button("Cancel", role: .cancel) {}
        }
        // A widget's Continue that would replace a song asks here, under
        // the song that leads (14 December 2026).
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
        guard device == nil, confirming == nil, runner.working == nil,
              let action = HandoverReview.shared.take(shown: shown?.track, options: options) else { return }
        confirming = action
    }

    /// Taps ask first only before replacing a different song.
    private func tap(_ action: ContinueAction, options: ContinueOptions) {
        if device != nil { held = options }
        if options.confirmations[action] != nil {
            confirming = action
        } else {
            Task { await run(action) }
        }
    }

    // MARK: In Home's column

    /// The button, then the link, each in its place. Above them, only a
    /// problem, or what a hand-over ended with.
    @ViewBuilder private func column(_ options: ContinueOptions, problem: Notice?) -> some View {
        let waiting = options.prominent == nil ? waitingContinue(options) : nil
        // Why it waits, for a Continue that's offered; the Mac's own player says it otherwise.
        let reason = waiting.flatMap { options.actions.contains($0) ? options.captions[$0] : nil }
        let link = options.actions.first { $0 != options.prominent && $0 != waiting && !(musicAsIcon && $0 == .openMusic) }
        if let problem {
            problem
                .padding(.bottom, options.prominent == nil ? 4 : 14)
                .transition(.opacity)
        }
        if let result = runner.result {
            resultWords(result).padding(.bottom, 10)
        }
        if let action = options.prominent {
            prominentButton(action, options: options)
                // Up Next beside it, where there's no room for its line, is
                // level with Continue.
                .alignmentGuide(.continueMiddle) { $0[VerticalAlignment.center] }
                // With no link's place under it, clear of the other device's card.
                .padding(.bottom, link == nil && !keepsPlaces && !musicAsIcon ? 12 : 0)
                .transition(.opacity)
        } else if let waiting {
            waitingButton(waiting, options: options)
                .transition(.opacity)
            if let reason {
                waitingReason(reason)
                    .padding(.top, 10)
                    .padding(.bottom, musicAsIcon && link == nil ? 16 : 4)
                    .transition(.opacity)
            }
        }
        if musicAsIcon {
            // The player's card ends under Continue, with its inset of
            // room; a greyed Continue keeps its row.
            if let link {
                linkPlace(link, options: options).padding(.vertical, 6)
            } else if reason == nil {
                Color.clear.frame(height: 24)
            }
        } else if link != nil || keepsPlaces {
            linkPlace(link, options: options)
                // Room of its own above and below (20 December 2026, from
                // review), where there's the height for it: an iPhone SE with a
                // problem's note has none to spare.
                .padding(.vertical, !keepsPlaces || (shortScreen && problem != nil) ? 0 : 12)
        }
    }

    /// Continue, when it's there but can't be used now: Continue on Mac
    /// while the Mac can't be asked. Upright on Home, the Mac's own song too,
    /// while its Mac is closed or out of reach: Continue on iPhone isn't
    /// offered then (it couldn't pause the Mac), so it's drawn greyed in its
    /// place, and the Mac's player above says why. Nothing here can run it.
    private func waitingContinue(_ options: ContinueOptions) -> ContinueAction? {
        if let greyed = options.actions.first(where: { $0 != .openMusic && !options.isEnabled($0) }) { return greyed }
        guard musicAsIcon, shown?.device == .mac, !macIsLive, macAway != .asleep, !blocked, status != .needsAppleMusic,
              model.canContinueOnPhone else { return nil }
        return .macToPhone
    }

    /// The prominent button's place, greyed: it says what would happen here.
    private func waitingButton(_ action: ContinueAction, options: ContinueOptions) -> some View {
        Button {} label: {
            label(action, title: action.title).frame(maxWidth: .infinity)
        }
        .buttonStyle(ProminentButtonStyle(isWorking: false))
        .disabled(true)
        .accessibilityLabel(action.title)
        .accessibilityHint(options.captions[action] ?? "")
    }

    /// Why Continue waits, in a line, with Reconnect beside it where that can help.
    private func waitingReason(_ reason: String) -> some View {
        let words = Text(reason)
            .font(.footnote)
            .foregroundStyle(Color.primary.opacity(0.68))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                words
                if let reconnect { reconnectButton(reconnect) }
            }
            VStack(spacing: 8) {
                words
                if let reconnect { reconnectButton(reconnect) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func reconnectButton(_ action: @escaping () -> Void) -> some View {
        Button("Reconnect", action: action)
            .font(.footnote.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(.primary)
            .accessibilityHint("Tries to reach your Mac again.")
    }

    /// An iPhone on its side hasn't the height to keep room for nothing.
    private var keepsPlaces: Bool { verticalSizeClass != .compact }

    /// What a hand-over ended with, when there's something to say.
    private func resultWords(_ result: ContinueListeningRun.Outcome) -> some View {
        Text(result.text)
            .font(.footnote)
            .foregroundStyle(result.isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(Color.primary.opacity(0.68)))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: inline ? nil : .infinity)
            .onAppear { if result.isFailure { AccessibilityNotification.Announcement(result.text).post() } }
            .id(result.text)
            .transition(.giveWay)
    }

    /// One button, whatever it does: only its words and symbol change, the
    /// old before the new, as a hand-over lands or the Mac comes and goes.
    private func prominentButton(_ action: ContinueAction, options: ContinueOptions) -> some View {
        Button {
            tap(action, options: options)
        } label: {
            ZStack {
                label(action, title: action.title)
                    .id(runner.working == action ? action.workingTitle : action.title)
                    .transition(.giveWay)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(ProminentButtonStyle(isWorking: runner.working != nil))
        .disabled(runner.working != nil || !options.isEnabled(action))
        .accessibilityLabel(runner.working == action ? action.workingTitle : action.title)
        .accessibilityHint(hint(for: action, options: options))
    }

    /// The link's place, kept when there's nothing for it: Open in Apple
    /// Music, or a Continue that can't be used now.
    private func linkPlace(_ action: ContinueAction?, options: ContinueOptions) -> some View {
        ZStack {
            Color.clear.frame(height: 44)
            if let action {
                let enabled = options.isEnabled(action)
                Button {
                    tap(action, options: options)
                } label: {
                    HStack(spacing: action == .openMusic ? 4 : 6) {
                        if action != .openMusic { Image(systemName: action.symbol).imageScale(.small) }
                        Text(action.title)
                        // Leaves the app, as Apple's own links out do: the arrow after the words.
                        if action == .openMusic { Image(systemName: action.symbol).imageScale(.small).fontWeight(.medium) }
                    }
                    .font(.callout)
                    .opacity(enabled ? 0.68 : 0.5)
                    .frame(minHeight: 44)
                    .padding(.horizontal, 16)
                    .contentShape(.rect)
                }
                .buttonStyle(SongLinkButtonStyle())
                .foregroundStyle(.primary)
                .disabled(runner.working != nil || !enabled)
                .accessibilityLabel(action.title)
                .accessibilityHint(hint(for: action, options: options))
                .id(action)
                .transition(.giveWay)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func hint(for action: ContinueAction, options: ContinueOptions) -> String {
        action == .openMusic ? Self.openInMusicHint : (options.captions[action] ?? "")
    }

    // MARK: In a row

    /// `short`: "Continue" alone, the symbol saying where.
    @ViewBuilder private func rowButton(_ action: ContinueAction, options: ContinueOptions, short: Bool) -> some View {
        if action == .openMusic {
            // Apple Music's way out as a symbol, as the session row's (14
            // December 2026).
            RoundGlassButton(symbol: "arrow.up.forward.app", label: action.title, diameter: buttonHeight) { tap(action, options: options) }
                .disabled(runner.working != nil || !options.isEnabled(action))
                .accessibilityHint(Self.openInMusicHint)
        } else {
            Button {
                tap(action, options: options)
            } label: {
                // One line: the link takes its own width, the button the rest.
                label(action, title: short ? "Continue" : action.title, short: short).lineLimit(1)
            }
            .buttonStyle(RowButtonStyle(height: buttonHeight))
            .disabled(runner.working != nil || !options.isEnabled(action))
            .accessibilityLabel(action.title)
            .accessibilityHint(hint(for: action, options: options))
        }
    }

    private static let openInMusicHint = "Opens this song in Apple Music."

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
                .contentTransition(inline ? .interpolate : .identity)
            // Leaves the app, as Apple's own links out do: the arrow after the words.
            if action == .openMusic {
                Image(systemName: action.symbol)
                    .font(.footnote.weight(.bold))
                    .accessibilityHidden(true)
            }
        }
    }

    /// On its side, one line of buttons that never runs past the room it's
    /// given: "Continue on Mac" in full, or only "Continue", its symbol
    /// saying where, rather than push the song off the screen (found on an
    /// iPhone, 14 December 2026). VoiceOver always hears the whole title.
    private func inlineRow(_ options: ContinueOptions) -> some View {
        ViewThatFits(in: .horizontal) {
            inlineButtons(options, short: false)
            inlineButtons(options, short: true)
        }
    }

    /// Continue first and Apple Music's symbol after it. Not under the Mac's
    /// song, whose row ends with Up Next: a fourth button took Continue off
    /// the middle, and a tap on the title opens the song too (19 December
    /// 2026, from review).
    private func inlineButtons(_ options: ContinueOptions, short: Bool) -> some View {
        let link = shown?.device == .iPhone ? options.actions.filter { $0 == .openMusic } : []
        return HStack(spacing: 10) {
            ForEach(options.actions.filter { $0 != .openMusic } + link, id: \.slot) { action in
                rowButton(action, options: options, short: short)
            }
        }
    }

    // MARK: Running

    private func run(_ action: ContinueAction) async {
        switch action {
        case .openMusic:
            if let shown, let openInMusic {
                await openInMusic(shown.device)
            } else {
                openURL(SystemMusicPhonePlayer.appURL)
            }
        case .macToPhone, .phoneToMac:
            await handOver(action)
        }
    }

    /// Whether the music has moved, for the hand-over and what it calls.
    @MainActor private final class Landing { var done = false }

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
        let landing = Landing()
        let arrived: @MainActor @Sendable () -> Void = {
            guard !landing.done else { return }
            landing.done = true
            // Chosen just now, so the iPhone's session leads from here.
            if direction == .toPhone { PhoneListening.shared.chose() }
            HandoffMoment.shared.land(direction, track: expected, macRevision: model.attributes?.revision)
        }
        // It finishes even when the app is left meanwhile.
        let move = { @MainActor in
            await HandoverTime.during("Continue Listening", canCancel: direction == .toMac) {
                direction == .toPhone ? await continueHere(expected, arrived) : await sendBack(expected, arrived)
            }
        }
        let outcome: ContinueListeningRun.Outcome?
        #if DEBUG
        if ScreenshotMode.isOn {
            outcome = await DemoHandover.shared.run(direction, model: model, arrived: arrived).map { .init(text: $0.text, isFailure: $0.isFailure) }
        } else {
            outcome = await move()
        }
        #else
        outcome = await move()
        #endif
        runner.result = outcome
        if runner.stoppedQuietly {
            runner.stoppedQuietly = false
            HandoffMoment.shared.fail()
        } else if outcome == nil || outcome?.isFailure == false {
            arrived()
        } else if !landing.done {
            HandoffMoment.shared.fail()
        } else {
            // It moved, then something failed (the Mac wouldn't pause): show what's real.
            HandoffMoment.shared.forgetAssumption()
        }
        phone.set(phone.readNow(macTrack: model.macTrack))
        runner.working = nil
    }

    private func continueHere(_ expected: ListeningTrack, _ arrived: @escaping @MainActor @Sendable () -> Void) async -> ContinueListeningRun.Outcome? {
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

    private func sendBack(_ expected: ListeningTrack, _ arrived: @escaping @MainActor @Sendable () -> Void) async -> ContinueListeningRun.Outcome? {
        let outcome = await model.sendBackToMac(with: player, expecting: expected, askLibrary: { await askLibrary($0) }, arrived: arrived)
        // Say only what's true now: headphones moving over can pause Apple Music here by themselves.
        let stillHere = player.nowPlaying()?.isPlaying == true ? " Music is still playing on your \(ThisDevice.name)." : ""
        if [.cancelled, .needsLibraryChoice, .libraryAddFailed].contains(outcome) { runner.stoppedQuietly = true }
        return switch outcome {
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
            shown?.device == .mac
                ? Notice(symbol: nil, title: nil, text: "Continue on \(ThisDevice.name) needs an Apple Music subscription.", button: nil, action: nil)
                : nil
        case .ready?, nil:
            nil
        }
    }
}

/// The one accent on Home: the button for what can be done now. Greyed,
/// it's plainly unavailable, in no colour (21 December 2026): a faded blue
/// still read as something to tap.
private struct ProminentButtonStyle: ButtonStyle {
    /// A hand-over is on its way: the button waits, and keeps its colour.
    let isWorking: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let lit = isEnabled || isWorking
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(lit ? Color.white : Color.primary.opacity(0.42))
            .padding(.horizontal, 20)
            .frame(minHeight: 50)
            .background { Capsule().fill(lit ? Color.accentColor : Color.primary.opacity(0.08)) }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.smooth(duration: 0.2), value: configuration.isPressed)
    }
}

/// Continue on an iPhone on its side (14 December 2026, from review):
/// smaller, its own width, in Liquid Glass with plain words, so the song leads.
private struct RowButtonStyle: ButtonStyle {
    /// The capsule's height to the eye, inside 44 to the finger.
    let height: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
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

extension VerticalAlignment {
    private enum ContinueMiddle: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[VerticalAlignment.center] }
    }

    /// The middle of the Continue button, for what sits beside it (19
    /// December 2026); without one, the middle of what's there.
    static let continueMiddle = VerticalAlignment(ContinueMiddle.self)
}

extension EnvironmentValues {
    /// Continue Listening in a row, without captions (`ContinueListeningArea`).
    @Entry var continueInline = false
    /// In a row, how tall the buttons are to the eye: 36 beside the artwork,
    /// as the Settings capsule; 44 with the song alone. Always 44 to the
    /// finger (14 December 2026, from review).
    @Entry var continueButtonHeight: CGFloat = 44
    /// Open in Apple Music as an icon elsewhere, not a row (`ContinueListeningArea`).
    @Entry var continueMusicAsIcon = false
}
