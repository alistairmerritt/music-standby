import AppIntents
import StandByKit

// App Store Connect refuses an intent description that names an Apple
// product (ITMS-90626: "mac", "iphone", "apple", even inside a word), so the
// descriptions say "computer" and "phone". Titles, phrases and summaries can.
// scripts/archive.sh checks before an upload.
//
// The Mac's controls as Shortcuts actions, one each. They go to the relay
// themselves and never open the app, so they work from Siri, the Action
// button, a widget or an automation while the phone is locked.
//
// Each says what it did (14 December 2026), and only once the Mac has said
// yes: an accepted command is Music's own answer. Play and Pause are the
// ones for automations: sent twice, they still leave the Mac as asked,
// where Play or Pause would undo itself.

struct PlayPauseOnMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Play or Pause on Mac"
    static let description: IntentDescription? = IntentDescription("Pauses Music on your computer if it’s playing, and plays it if it isn’t. Gives back which it did. In automations, the separate Play and Pause actions are safer: run twice, they still leave Music as asked.", resultValueName: "Playback State")
    static let supportedModes: IntentModes = .background

    /// The state it left the Mac in, so a shortcut can tell which it did.
    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<MacPlaybackStateValue> & ProvidesDialog {
        let sent = try await ShortcutRemote.run { try await $0.playOrPause() }
        return sent == .pause
            ? .result(value: .paused, dialog: "Paused your Mac.")
            : .result(value: .playing, dialog: "Playing on your Mac.")
    }
}

struct PlayOnMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Play on Mac"
    static let description: IntentDescription? = IntentDescription("Plays Music on your computer. Does nothing if it’s already playing.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await ShortcutRemote.run { try await $0.run(.play) }
        return .result(dialog: "Playing on your Mac.")
    }
}

struct PauseOnMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause on Mac"
    static let description: IntentDescription? = IntentDescription("Pauses Music on your computer. Does nothing if it’s already paused.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await ShortcutRemote.run { try await $0.run(.pause) }
        return .result(dialog: "Paused your Mac.")
    }
}

struct NextSongOnMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Song on Mac"
    static let description: IntentDescription? = IntentDescription("Skips to the next song in Music on your computer.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await ShortcutRemote.run { try await $0.run(.next) }
        return .result(dialog: "Skipped to the next song on your Mac.")
    }
}

struct PreviousSongOnMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Previous Song on Mac"
    static let description: IntentDescription? = IntentDescription("Goes back to the previous song in Music on your computer.")
    static let supportedModes: IntentModes = .background

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await ShortcutRemote.run { try await $0.run(.previous) }
        return .result(dialog: "Went back on your Mac.")
    }
}

struct JumpToTimeOnMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Jump to Time on Mac"
    static let description: IntentDescription? = IntentDescription("Jumps to a point in the song playing on your computer, in seconds: 90 is 1:30 in.")
    static let supportedModes: IntentModes = .background

    /// Seconds only. With a unit to choose, the Shortcuts prompt ignored the
    /// default of seconds and took 30 as 30 minutes (iPhone, 12 November 2026).
    @Parameter(title: "Time", unit: .seconds, supportsNegativeNumbers: false)
    var time: Measurement<UnitDuration>

    static var parameterSummary: some ParameterSummary {
        Summary("Jump to \(\.$time) into the Mac’s song")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let seconds = time.converted(to: .seconds).value
        shortcutLog.log("Jump to Time: \(time.value, privacy: .public) \(time.unit.symbol, privacy: .public) = \(seconds, privacy: .public) s")
        try await ShortcutRemote.run { try await $0.seek(to: seconds) }
        let at = Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: .minuteSecond))
        return .result(dialog: IntentDialog(stringLiteral: "Jumped to \(at) in the song on your Mac."))
    }
}

struct SetVolumeOnMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Volume on Mac"
    static let description: IntentDescription? = IntentDescription("Sets Music’s own volume on your computer, from 0 to 100. The system volume stays as it is.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Volume", description: "From 0 to 100.", controlStyle: .field, inclusiveRange: (0, 100))
    var percent: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Set Music’s volume on the Mac to \(\.$percent)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let level = Double(percent) / 100
        try await ShortcutRemote.run { try await $0.setVolume(level) }
        return .result(dialog: IntentDialog(stringLiteral: "Music’s volume on your Mac is now \(percent)."))
    }
}
