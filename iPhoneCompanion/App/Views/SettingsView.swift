import StandByKit
import SwiftUI
import UIKit

/// Everything Home doesn't need every time: the Lock Screen player and its
/// notification, Continue Listening's status and preference, the Mac, the
/// Shortcuts guide and Diagnostics (21 November 2026 redesign).
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(ReminderModel.self) private var reminders
    @Environment(OnboardingCoordinator.self) private var onboarding
    @Environment(\.openURL) private var openURL
    @State private var isConfirmingUnpair = false
    @State private var phoneMusic = SystemMusicPhonePlayer()
    @State private var appleMusicAccess: AppleMusicAccess = .allowed
    @State private var canPlayCatalog: Bool?
    /// Off unless turned on (17 November 2026), as adding changes the
    /// library: the Mac can only play a playlist or album that's in it.
    @AppStorage(HandoverMemory.libraryPreferenceKey, store: UserDefaults(suiteName: AppGroup.identifier))
    private var libraryPreference: LibraryPreference = .ask
    /// Player Display (24 November 2026), kept by `LiveActivityController.setDisplay`.
    @AppStorage(PlayerDisplay.key, store: LiveActivityController.defaults) private var displayRaw = ""
    private var display: PlayerDisplay { PlayerDisplay(rawValue: displayRaw) ?? LiveActivityController.display }
    /// Keep Screen Awake (14 December 2026), kept by `KeepsScreenAwake`.
    @AppStorage(KeepScreenAwake.key) private var keepAwakeRaw = KeepScreenAwake.standard.rawValue
    @AppStorage(LandscapeArtwork.key) private var landscapeArtwork = LandscapeArtwork.standard
    @AppStorage(ArtworkLayout.key) private var artworkLayout = ArtworkLayout.standard

    var body: some View {
        ScrollViewReader { proxy in
        Form {
            Section {
                ConnectionCard(macName: model.pairedMac?.name ?? "Your Mac", connection: model.connection, isDemo: isDemoLayout) {
                    Task { await model.reconnect() }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            lockScreenSection
            if !isDemoLayout { continueListeningSection }
            if ThisDevice.name == "iPhone" { artworkSection.id("artwork") }
            screenSection
            macSection.id("mac")
            shortcutsSection
            helpSection
        }
        #if DEBUG
        // Screenshots (16 December 2026): `-screenshotSettingsScroll mac` opens Settings at the Mac section.
        .onAppear {
            let arguments = ProcessInfo.processInfo.arguments
            if let at = arguments.firstIndex(of: "-screenshotSettingsScroll"), arguments.count > at + 1 {
                let section = arguments[at + 1]
                Task { try? await Task.sleep(for: .milliseconds(400)); proxy.scrollTo(section, anchor: .top) }
            }
        }
        #endif
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Unpair this Mac?", isPresented: $isConfirmingUnpair, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) {
                Task { await model.unpair() }
            }
        } message: {
            Text("You’ll need a new pairing code to connect again.")
        }
        .task {
            appleMusicAccess = phoneMusic.access
            canPlayCatalog = await phoneMusic.canPlayCatalog()
        }
    }

    /// The player's buttons and Player Display, then the notification, so
    /// each explanation sits under what it explains (24 November 2026).
    @ViewBuilder private var lockScreenSection: some View {
        // The demo doesn't use the relay, so it has Now Playing alone.
        let display = isDemoLayout ? .nowPlaying : display
        Section {
            if display == .liveActivity {
                Button("Show Live Activity") {
                    Task {
                        await model.activateNowPlaying()   // showing on; Now Playing isn't asked for
                        await LiveActivityController.shared.showCard(fresh: true)
                    }
                }
                .disabled(model.attributes == nil)
            } else {
                // "Restore" once the app has a session: it may be showing already,
                // and asking again is how a hidden player comes back.
                Button(model.sessionController.isActive ? "Restore Now Playing" : "Show on Lock Screen") {
                    Task { await model.activateNowPlaying() }
                }
                .disabled(model.attributes == nil)
            }
            Button("Stop Showing", role: .destructive) {
                Task { await model.stopNowPlaying() }
            }
            .disabled(display == .liveActivity ? !model.isNowPlayingEnabled : !model.sessionController.isActive)
            if !isDemoLayout {
                NavigationLink {
                    PlayerDisplayPage()
                } label: {
                    LabeledContent("Player Display", value: display.title)
                }
            }
        } header: {
            Text("Lock Screen and StandBy")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if display == .liveActivity {
                    Text("If you swipe the Live Activity away, open Second Chair to show it again.")
                } else {
                    // Now Playing can go (dismissed, or iOS taking over after a break)
                    // and only opening the app brings it back. Automatic's card comes
                    // when the Mac resumes after a break; it doesn't detect the loss.
                    Text(display == .automatic
                         ? "If Now Playing disappears, open Second Chair to bring it back. When music resumes after a break, a Live Activity appears instead."
                         : "If Now Playing disappears, open Second Chair to bring it back. To be reminded when music resumes, turn on the notification below, or choose Automatic to show a Live Activity.")
                }
                if display.usesLiveActivity && !LiveActivityController.systemAllows {
                    Text("Live Activities are turned off for Second Chair in Settings.").foregroundStyle(.red)
                }
            }
        }
        // The notification comes from the relay, which the demo doesn't use.
        if !isDemoLayout {
            Section {
                Toggle("Notify When Music Resumes", isOn: Binding(
                    get: { reminders.isEnabled },
                    set: { enabled in Task { await reminders.setEnabled(enabled) } }
                ))
            } footer: {
                // The relay tries the Live Activity first and sends the notification
                // only when it can't start one. In Now Playing mode the app gives the
                // relay no card token, so the notification always comes.
                VStack(alignment: .leading, spacing: 8) {
                    Text(reminderFooter)
                    if let problem = reminders.problem {
                        Text(problem).foregroundStyle(.red)
                    }
                }
            }
        }
    }

    /// Notify When Music Resumes, as each Player Display mode behaves.
    private var reminderFooter: String {
        switch display {
        case .automatic:
            "When music resumes after a break, get a notification if a Live Activity can’t appear. Tap it to open Second Chair and restore Now Playing."
        case .nowPlaying:
            "When music resumes after a break, get a notification. Tap it to open Second Chair and restore Now Playing."
        case .liveActivity:
            "When music resumes after a break, get a notification if the Live Activity can’t appear. Tap it to open Second Chair and show it again."
        }
    }

    @ViewBuilder private var continueListeningSection: some View {
        Section {
            if let status = continueListening {
                LabeledContent("Status", value: status.title)
                if status == .setUpOnMac || status == .reconnectOnMac {
                    Button("Set Up Continue Listening") { onboarding.resume(.continueMusic) }
                }
                if case .allowAppleMusic(let canAsk) = status {
                    Button(canAsk ? "Allow Apple Music Access" : "Open Settings") {
                        Task { await allowAppleMusic(canAsk) }
                    }
                }
            }
        } header: {
            Text("Continue Listening")
        } footer: {
            if let detail = continueListening?.detail { Text(detail) }
        }
        // Its own section, so the heading says when it applies: only Continue
        // on Mac, only an Apple Music playlist or album not in the library.
        // 28 November 2026: a choice of three, asking by default, in place of
        // the switch (which was "Automatically Add to Library" before that).
        // Headed "When Continuing on Mac" the same day, so it can't be read as
        // covering Mac to iPhone, or Apple Music on its own.
        Section {
            Picker("When Continuing on Mac", selection: $libraryPreference) {
                Text("Ask Every Time").tag(LibraryPreference.ask)
                Text("Add to Library").tag(LibraryPreference.add)
                Text("Play Song Station").tag(LibraryPreference.station)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("When Continuing on Mac")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("To keep your playlist or album queue when continuing from \(ThisDevice.name) to Mac, Second Chair may need to add it to your library. Choose Ask Every Time to decide on a case-by-case basis, or play a song station.")
                Text("Shortcuts and widgets use a song station when Ask Every Time is selected.")
            }
        }
    }

    /// How Home's player shows the artwork, upright (20 December 2026,
    /// Direction E.3): large when it all fits, by default, which is on a
    /// Pro Max or Plus; compact beside the song on other iPhones.
    private var artworkSection: some View {
        Section {
            Picker("Artwork Layout", selection: $artworkLayout) {
                ForEach(ArtworkLayout.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            Text("Artwork Layout")
        } footer: {
            Text("Automatic shows large artwork when everything fits on the screen, and compact artwork beside the song when it doesn’t. With Large, Home scrolls if it needs to.")
        }
    }

    /// One setting for a device left out on a stand (14 December 2026):
    /// While Charging suits a desk; Always holds it on battery too. Off by
    /// default, so the screen locks as it always has.
    private var screenSection: some View {
        Section {
            Picker("Keep Screen Awake", selection: $keepAwakeRaw) {
                ForEach(KeepScreenAwake.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            }
            // Only an iPhone on its side has the choice: an iPad has room
            // for both.
            if ThisDevice.name == "iPhone" {
                Toggle("Show Artwork in Landscape", isOn: $landscapeArtwork)
            }
        } header: {
            Text("Display")
        } footer: {
            Text("Keeps the screen on while Second Chair is open and showing a song, so it can sit beside your Mac. While Charging is best for a stand or a desk.")
        }
    }

    private var macSection: some View {
        Section {
            if let notice = model.macCompatibility.notice {
                MacUpdateNotice(notice: notice)
            }
            if !isDemoLayout {
                Button("Reconnect to Mac") {
                    Task { await model.reconnect() }
                }
                Button("Unpair Mac", role: .destructive) {
                    isConfirmingUnpair = true
                }
            }
        } header: {
            Text("Mac")
        }
    }

    /// Shortcuts, kept to one small section (14 December 2026): the
    /// Shortcuts app, where Second Chair's ready-made shortcuts are, and the
    /// guide. The footer no longer suggests moving the music when headphones
    /// connect: on the phone that fires anywhere, and could start the Mac
    /// playing at home with nobody there.
    ///
    /// Apple's ShortcutsLink would open Second Chair's own page there, but it
    /// names the app by its bundle name, "MusicStandBy" (seen in the
    /// simulator): only if that's changed to "Second Chair".
    private var shortcutsSection: some View {
        Section {
            Link(destination: URL(string: "shortcuts://")!) {
                LabeledContent("Open Shortcuts") { Image(systemName: "arrow.up.right").foregroundStyle(.tertiary) }
            }
            Link(destination: URL(string: "https://madewithmerritt.com/second-chair/guide/#shortcuts")!) {
                LabeledContent("Shortcuts and Automation") { Image(systemName: "arrow.up.right").foregroundStyle(.tertiary) }
            }
        } header: {
            Text("Shortcuts")
        } footer: {
            Text("Control your Mac, continue listening and build your own listening routines with Shortcuts.")
        }
    }

    private var helpSection: some View {
        Section {
            Link(destination: URL(string: "https://madewithmerritt.com/second-chair/getting-started/")!) {
                LabeledContent("Setup Guide") { Image(systemName: "arrow.up.right").foregroundStyle(.tertiary) }
            }
            NavigationLink("Diagnostics") { DiagnosticsView() }
        } header: {
            Text("Help")
        } footer: {
            Text(versionText)
        }
    }

    /// As on Home: development builds' screenshots show a paired Mac's settings.
    private var isDemoLayout: Bool {
        #if DEBUG
        if ScreenshotMode.isOn { return false }
        #endif
        return model.isDemo
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Second Chair \(version) (\(build))"
    }

    private var continueListening: ContinueListeningStatus? {
        ContinueListeningStatus.assess(mac: model.macMusicConnection, appleMusicAccess: appleMusicAccess, canPlayCatalog: canPlayCatalog)
    }

    /// Asks for Apple Music access, or, once refused, opens Settings.
    private func allowAppleMusic(_ canAsk: Bool) async {
        if canAsk {
            _ = await phoneMusic.requestAccess()
            appleMusicAccess = phoneMusic.access
            canPlayCatalog = await phoneMusic.canPlayCatalog()
        } else if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }
}

/// The Continue Listening status's words (16 November 2026).
extension ContinueListeningStatus {
    var title: String {
        switch self {
        case .ready: "Ready"
        case .setUpOnMac: "Set Up on Your Mac"
        case .reconnectOnMac: "Reconnect on Your Mac"
        case .allowAppleMusic: "Allow Apple Music"
        case .needsAppleMusic: "Needs Apple Music"
        }
    }

    var detail: String? {
        switch self {
        case .ready:
            nil
        case .setUpOnMac:
            "Continue Listening needs Second Chair on your Mac connected to Music. On your Mac, click the music note and choose Connect to Music…, then select Second Chair under Devices in Music and enter the code."
        case .reconnectOnMac:
            "Music on your Mac no longer recognises Second Chair. On your Mac, click the music note and choose Connect to Music… again."
        case .allowAppleMusic:
            "Continue Listening plays songs in Apple Music on this \(ThisDevice.name), which Second Chair needs your permission for."
        case .needsAppleMusic:
            "Continue on \(ThisDevice.name) plays the song in Apple Music on this \(ThisDevice.name), which needs an Apple Music subscription."
        }
    }
}

/// "Update Second Chair on your Mac" (16 December 2026): a required update
/// leads, with its symbol in the warning colour; an available one is quieter.
/// How to update opens in place.
private struct MacUpdateNotice: View {
    let notice: MacCompatibility.Notice
    #if DEBUG
    // Screenshots: `-screenshotHowToOpen` shows How to Update opened.
    @State private var showsHowTo = ProcessInfo.processInfo.arguments.contains("-screenshotHowToOpen")
    #else
    @State private var showsHowTo = false
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(notice.title).font(.headline)
            } icon: {
                Image(systemName: notice.isRequired ? "exclamationmark.circle.fill" : "arrow.down.circle.fill")
                    .foregroundStyle(notice.isRequired ? Color.orange : Color.accentColor)
            }
            Text(notice.message).font(.subheadline)
            Text(notice.versions).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            DisclosureGroup("How to Update", isExpanded: $showsHowTo) {
                Text(notice.howTo).font(.footnote).foregroundStyle(.secondary).padding(.top, 2)
            }
            .font(.subheadline)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }
}
