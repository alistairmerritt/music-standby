import AppIntents

/// The ready-made shortcuts: in the Shortcuts app under Second Chair, in
/// Spotlight, for the Action button, and for Siri by these phrases, with no
/// setup. iOS allows ten.
///
/// 14 December 2026, before the App Store release (changing phrases after it
/// would break what people have learned to say):
/// - What's playing joined, the one that asks rather than tells. Its first
///   phrase names the Mac, as asked on 14 December: Apple drops any
///   phrase without the app's name, so "What's playing on my Mac" alone
///   can't be one. For those exact words, a personal shortcut of that name.
/// - Show on Lock Screen and Stop Showing on Lock Screen left this list.
///   They're still actions, and Show on Lock Screen is still a control.
/// - "Toggle Second Chair", which nobody says, became "Play or pause my Mac".
/// - The tenth place is for Add Mac's Song to Library, once it has been
///   run on an iPhone from the background.
/// Jump to Time and the two Lock Screen actions are actions only.
struct SecondChairShortcuts: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .grayBlue

    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GetNowPlayingOnMacIntent(), phrases: [
            "What’s playing on my Mac in \(.applicationName)",
            "Ask \(.applicationName) what’s playing on my Mac",
            "What’s playing in \(.applicationName)",
            "What’s my Mac playing in \(.applicationName)",
        ], shortTitle: "What’s Playing on Mac", systemImageName: "music.note")
        AppShortcut(intent: PlayPauseOnMacIntent(), phrases: [
            "Play or pause \(.applicationName)",
            "Play or pause my Mac with \(.applicationName)",
        ], shortTitle: "Play or Pause", systemImageName: "playpause.fill")
        AppShortcut(intent: PauseOnMacIntent(), phrases: [
            "Pause \(.applicationName)",
            "Pause my Mac with \(.applicationName)",
        ], shortTitle: "Pause", systemImageName: "pause.fill")
        AppShortcut(intent: PlayOnMacIntent(), phrases: [
            "Resume \(.applicationName)",
            "Play my Mac with \(.applicationName)",
        ], shortTitle: "Play", systemImageName: "play.fill")
        AppShortcut(intent: NextSongOnMacIntent(), phrases: [
            "Next song in \(.applicationName)",
            "Skip in \(.applicationName)",
        ], shortTitle: "Next Song", systemImageName: "forward.fill")
        AppShortcut(intent: PreviousSongOnMacIntent(), phrases: [
            "Previous song in \(.applicationName)",
            "Go back in \(.applicationName)",
        ], shortTitle: "Previous Song", systemImageName: "backward.fill")
        AppShortcut(intent: SetVolumeOnMacIntent(), phrases: [
            "Set the volume in \(.applicationName)",
            "Change the volume in \(.applicationName)",
        ], shortTitle: "Set Volume", systemImageName: "speaker.wave.2.fill")
        AppShortcut(intent: ContinueOnIPhoneIntent(), phrases: [
            "Continue on iPhone with \(.applicationName)",
            "Move the music to my iPhone with \(.applicationName)",
        ], shortTitle: "Continue on iPhone", systemImageName: "iphone")
        AppShortcut(intent: ContinueOnMacIntent(), phrases: [
            "Continue on Mac with \(.applicationName)",
            "Move the music to my Mac with \(.applicationName)",
        ], shortTitle: "Continue on Mac", systemImageName: "laptopcomputer")
    }
}
