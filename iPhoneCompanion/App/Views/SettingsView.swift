import StandByKit
import SwiftUI
import UIKit

// Settings (21 December 2026, from the brief): an overview one level
// deep, in place of one long page. The Mac, then three pages (Lock Screen &
// StandBy, Continue Listening, Display), then Shortcuts and Help as rows,
// then the version. Each preference is where it was in meaning and in
// storage: only its place and its words changed.

/// Settings' overview.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var phoneMusic = SystemMusicPhonePlayer()
    @State private var appleMusicAccess: AppleMusicAccess = .allowed
    @State private var canPlayCatalog: Bool?
    #if DEBUG
    /// `-screenshotSettingsPage mac|lock|showAs|continue|display`: opens that page.
    @State private var screenshotPage: SettingsPage?
    #endif

    var body: some View {
        Form {
            Section {
                NavigationLink { MacSettingsPage() } label: {
                    MacSummaryRow(connection: model.connection, macName: model.pairedMac?.name, isDemo: isDemoLayout,
                                  update: model.macCompatibility.notice)
                }
            }
            Section {
                NavigationLink("Lock Screen & StandBy") { LockScreenSettingsPage() }
                if !isDemoLayout {
                    NavigationLink { ContinueListeningSettingsPage() } label: {
                        SettingsRow(title: "Continue Listening", value: continueListening?.title ?? "")
                    }
                }
                NavigationLink("Display") { DisplaySettingsPage() }
            }
            Section("Shortcuts") {
                ExternalRow(title: "Open Shortcuts", url: URL(string: "shortcuts://")!, hint: "Opens the Shortcuts app.")
                ExternalRow(title: "Shortcuts & Automation Guide",
                            url: URL(string: "https://madewithmerritt.com/second-chair/guide/#shortcuts")!,
                            hint: "Opens the guide in Safari.")
            }
            Section {
                ExternalRow(title: "Setup Guide", url: URL(string: "https://madewithmerritt.com/second-chair/getting-started/")!,
                            hint: "Opens the guide in Safari.")
                NavigationLink("Diagnostics") { DiagnosticsView() }
                // App Review Guideline 5.1.1(i): the policy is within the app too.
                ExternalRow(title: "Privacy Policy", url: URL(string: "https://madewithmerritt.com/privacy/#second-chair")!,
                            hint: "Opens the policy in Safari.")
            } header: {
                Text("Help")
            } footer: {
                Text(versionText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            appleMusicAccess = phoneMusic.access
            canPlayCatalog = await phoneMusic.canPlayCatalog()
        }
        #if DEBUG
        .navigationDestination(item: $screenshotPage) { $0.page }
        .onAppear {
            let arguments = ProcessInfo.processInfo.arguments
            guard let at = arguments.firstIndex(of: "-screenshotSettingsPage"), arguments.count > at + 1 else { return }
            let page = SettingsPage(rawValue: arguments[at + 1])
            Task { try? await Task.sleep(for: .milliseconds(500)); screenshotPage = page }
        }
        #endif
    }

    /// As on Home: development builds' screenshots show a paired Mac's settings.
    private var isDemoLayout: Bool { SettingsDemo.isOn(model) }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Second Chair \(version) (\(build))"
    }

    private var continueListening: ContinueListeningStatus? {
        ContinueListeningStatus.assess(mac: model.macMusicConnection, appleMusicAccess: appleMusicAccess, canPlayCatalog: canPlayCatalog)
    }
}

#if DEBUG
private enum SettingsPage: String, Hashable, Identifiable {
    case mac, lock, showAs, `continue`, display
    var id: String { rawValue }

    @ViewBuilder @MainActor var page: some View {
        switch self {
        case .mac: MacSettingsPage()
        case .lock: LockScreenSettingsPage()
        case .showAs: PlayerDisplayPage()
        case .continue: ContinueListeningSettingsPage()
        case .display: DisplaySettingsPage()
        }
    }
}
#endif

/// The demo has no relay, no Continue Listening and no pairing to undo.
@MainActor enum SettingsDemo {
    static func isOn(_ model: AppModel) -> Bool {
        #if DEBUG
        if ScreenshotMode.isOn { return false }
        #endif
        return model.isDemo
    }
}

// MARK: - Parts

/// The paired Mac on the overview: its name, then its state in words with a
/// small dot of colour, in place of the old icon and capsule, which said the
/// same thing twice. The row opens Settings › Mac.
private struct MacSummaryRow: View {
    let connection: ConnectionState
    let macName: String?
    let isDemo: Bool
    let update: MacCompatibility.Notice?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(isDemo ? "Demo Mac" : macName ?? "No Mac Paired")
                .font(.headline)
                .lineLimit(2)
            if isDemo {
                Text("A simulated Mac").font(.subheadline).foregroundStyle(.secondary)
            } else if macName != nil {
                MacConnectionStatus(connection: connection)
            }
            if let update, !isDemo {
                Label(update.isRequired ? "Update Required" : "Update Available",
                      systemImage: update.isRequired ? "exclamationmark.circle.fill" : "arrow.down.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(update.isRequired ? Color.orange : Color.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// "● Connected": the connection's state after a dot in its colour. Green
/// connected, orange on its way, grey asleep or not connected (neither is a
/// fault), red only when something needs fixing.
struct MacConnectionStatus: View {
    let connection: ConnectionState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 8, height: 8)
                .phaseAnimator(working && !reduceMotion ? [1.0, 0.35] : [1.0]) { dot, opacity in dot.opacity(opacity) }
                    animation: { _ in .easeInOut(duration: 0.8) }
                .accessibilityHidden(true)
            Text(connection.summary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var working: Bool {
        switch connection {
        case .connecting, .reconnecting: true
        default: false
        }
    }

    private var tint: Color {
        switch connection {
        case .connected: .green
        case .connecting, .reconnecting: .orange
        case .macOffline(_, away: .asleep), .disconnected: Color(.systemGray)
        case .macOffline, .failed: .red
        }
    }
}

/// A row that leaves the app: its words in the ordinary ink, the arrow
/// saying it leaves. Blue is kept for actions done in place.
private struct ExternalRow: View {
    let title: String
    let url: URL
    let hint: String

    var body: some View {
        Link(destination: url) {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .accessibilityHint(hint)
    }
}

/// One choice of several, with a line saying what it does, and a checkmark
/// on the one chosen, as iOS's own Settings draws a choice.
struct ChoiceRow: View {
    let title: String
    var detail: String? = nil
    let isSelected: Bool
    var disabled = false
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color.primary)
                    if let detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, detail == nil ? 0 : 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Mac

/// A row with a value beside it, when there is one. With an empty value,
/// `LabeledContent` gave VoiceOver an empty name (24 December 2026).
private struct SettingsRow: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        if value.isEmpty { Text(title) } else { LabeledContent(title, value: value) }
    }
}

/// Settings › Mac: the paired Mac, its connection, Reconnect, and Unpair.
struct MacSettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var isConfirmingUnpair = false

    var body: some View {
        let demo = SettingsDemo.isOn(model)
        Form {
            Section {
                VStack(alignment: .leading, spacing: 3) {
                    Text(demo ? "Demo Mac" : model.pairedMac?.name ?? "No Mac Paired")
                        .font(.headline)
                    if demo {
                        Text("A simulated Mac, with invented music.").font(.subheadline).foregroundStyle(.secondary)
                    } else if model.pairedMac != nil {
                        MacConnectionStatus(connection: model.connection)
                        if let detail {
                            Text(detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 4)
                        }
                    }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
            if let notice = model.macCompatibility.notice {
                Section { MacUpdateNotice(notice: notice) }
            }
            if !demo, model.pairedMac != nil {
                Section {
                    Button("Reconnect") { Task { await model.reconnect() } }
                        .disabled(working)
                } footer: {
                    Text("Second Chair reconnects on its own when your Mac wakes or comes back online.")
                }
                Section {
                    Button("Unpair Mac", role: .destructive) { isConfirmingUnpair = true }
                } footer: {
                    Text("To connect again, you’ll need a new pairing code from Second Chair on your Mac.")
                }
            }
        }
        .navigationTitle("Mac")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Unpair this Mac?", isPresented: $isConfirmingUnpair, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) { Task { await model.unpair() } }
        } message: {
            Text("You’ll need a new pairing code to connect again.")
        }
    }

    private var working: Bool {
        switch model.connection {
        case .connecting, .reconnecting: true
        default: false
        }
    }

    /// What to do, while there's something to do.
    private var detail: String? {
        switch model.connection {
        case .macOffline(_, away: .asleep): "Second Chair will reconnect when your Mac wakes."
        case .macOffline(_, away: .quit): "Open Second Chair on your Mac."
        case .macOffline: "Wake your Mac and check Second Chair is open on it."
        case .disconnected: "Check this \(ThisDevice.name) is online."
        case .failed(let reason): reason
        case .connected, .connecting, .reconnecting: nil
        }
    }
}

// MARK: - Lock Screen & StandBy

/// Settings › Lock Screen & StandBy: showing and hiding the Mac's music,
/// how it shows, and the notification when music resumes.
struct LockScreenSettingsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(ReminderModel.self) private var reminders
    /// Player Display (24 November 2026), kept by `LiveActivityController.setDisplay`.
    @AppStorage(PlayerDisplay.key, store: LiveActivityController.defaults) private var displayRaw = ""

    var body: some View {
        let demo = SettingsDemo.isOn(model)
        // The demo doesn't use the relay, so it has Now Playing alone.
        let display = demo ? .nowPlaying : (PlayerDisplay(rawValue: displayRaw) ?? LiveActivityController.display)
        let showing = display == .liveActivity ? model.isNowPlayingEnabled : model.sessionController.isActive
        Form {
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
                    // "Restore" once the app has a session: it may be showing
                    // already, and asking again is how a hidden player comes back.
                    Button(showing ? "Restore Now Playing" : "Show Now Playing") {
                        Task { await model.activateNowPlaying() }
                    }
                    .disabled(model.attributes == nil)
                }
                // Undone by Show or Restore, so not drawn as destructive.
                if showing {
                    Button(display == .liveActivity ? "Hide Live Activity" : "Hide Now Playing") {
                        Task { await model.stopNowPlaying() }
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    // Now Playing can go (dismissed, or iOS taking over after a
                    // break) and only opening the app brings it back. Automatic's
                    // card comes when the Mac resumes after a break; it doesn't
                    // detect the loss.
                    switch display {
                    case .liveActivity: Text("If you swipe the Live Activity away, open Second Chair to show it again.")
                    case .automatic: Text("If Now Playing disappears, open Second Chair to restore it. When music resumes after a break, a Live Activity may appear instead.")
                    case .nowPlaying: Text("If Now Playing disappears, open Second Chair to restore it.")
                    }
                    if display.usesLiveActivity && !LiveActivityController.systemAllows {
                        Text("Live Activities are turned off for Second Chair in the Settings app.").foregroundStyle(.red)
                    }
                }
            }
            if !demo {
                Section {
                    NavigationLink { PlayerDisplayPage() } label: {
                        LabeledContent("Show Music As", value: display.title)
                    }
                }
                // The notification comes from the relay, which the demo doesn't use.
                Section {
                    Toggle("Notify When Music Resumes", isOn: Binding(
                        get: { reminders.isEnabled },
                        set: { enabled in Task { await reminders.setEnabled(enabled) } }
                    ))
                } footer: {
                    // The relay tries the Live Activity first and sends the
                    // notification only when it can't start one. In Now Playing
                    // mode the app gives the relay no card token, so the
                    // notification always comes.
                    VStack(alignment: .leading, spacing: 8) {
                        Text(reminderFooter(display))
                        if let problem = reminders.problem { Text(problem).foregroundStyle(.red) }
                    }
                }
            }
        }
        .navigationTitle("Lock Screen & StandBy")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Notify When Music Resumes, as each display behaves.
    private func reminderFooter(_ display: PlayerDisplay) -> String {
        switch display {
        case .automatic:
            "Get a notification when music resumes after a break if a Live Activity can’t appear. Tap the notification to restore Now Playing."
        case .nowPlaying:
            "Get a notification when music resumes after a break. Tap the notification to restore Now Playing."
        case .liveActivity:
            "Get a notification when music resumes after a break if the Live Activity can’t appear. Tap the notification to show it again."
        }
    }
}

// MARK: - Continue Listening

/// Settings › Continue Listening: whether it's ready, and what to do with a
/// playlist or album that isn't in the library when continuing on the Mac.
struct ContinueListeningSettingsPage: View {
    @Environment(OnboardingCoordinator.self) private var onboarding
    @Environment(\.openURL) private var openURL
    @State private var phoneMusic = SystemMusicPhonePlayer()
    @State private var appleMusicAccess: AppleMusicAccess = .allowed
    @State private var canPlayCatalog: Bool?
    @Environment(AppModel.self) private var model
    /// Off unless turned on (17 November 2026), as adding changes the
    /// library: the Mac can only play a playlist or album that's in it.
    @AppStorage(HandoverMemory.libraryPreferenceKey, store: UserDefaults(suiteName: AppGroup.identifier))
    private var libraryPreference: LibraryPreference = .ask

    var body: some View {
        Form {
            if let status = continueListening {
                Section {
                    LabeledContent("Status", value: status.title)
                    if status == .setUpOnMac || status == .reconnectOnMac {
                        Button("Set Up Continue Listening") { onboarding.resume(.continueMusic, model) }
                    }
                    if case .allowAppleMusic(let canAsk) = status {
                        Button(canAsk ? "Allow Apple Music Access" : "Open Settings") {
                            Task { await allowAppleMusic(canAsk) }
                        }
                    }
                } footer: {
                    if let detail = status.detail { Text(detail) }
                }
            }
            // Headed "When Continuing on Mac" (28 November 2026), so it can't
            // be read as covering Mac to iPhone, or Apple Music on its own.
            Section {
                ChoiceRow(title: "Ask Every Time", detail: "Choose each time a playlist or album isn’t in your library.",
                          isSelected: libraryPreference == .ask) { libraryPreference = .ask }
                ChoiceRow(title: "Add to Library", detail: "Add the playlist or album, so your Mac can play it in order.",
                          isSelected: libraryPreference == .add) { libraryPreference = .add }
                ChoiceRow(title: "Don’t Add", detail: "Continue with the song. Its own album plays next.",
                          isSelected: libraryPreference == .station) { libraryPreference = .station }
            } header: {
                Text("When Continuing on Mac")
            } footer: {
                Text("Your Mac can play a playlist or album in order only if it’s in your library. Shortcuts and widgets don’t add anything when Ask Every Time is selected.")
            }
        }
        .navigationTitle("Continue Listening")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            appleMusicAccess = phoneMusic.access
            canPlayCatalog = await phoneMusic.canPlayCatalog()
        }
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

// MARK: - Display

/// Settings › Display: how Home shows the artwork upright, and Keep Screen
/// Awake and the artwork on its side, for a device left out beside the Mac.
struct DisplaySettingsPage: View {
    /// Keep Screen Awake (14 December 2026), kept by `KeepsScreenAwake`.
    @AppStorage(KeepScreenAwake.key) private var keepAwakeRaw = KeepScreenAwake.standard.rawValue
    @AppStorage(LandscapeArtwork.key) private var landscapeArtwork = LandscapeArtwork.standard
    @AppStorage(ArtworkLayout.key) private var artworkLayout = ArtworkLayout.standard

    var body: some View {
        Form {
            // Only an iPhone held upright has the choice: an iPad's Home is
            // the wider layout.
            if ThisDevice.name == "iPhone" {
                Section("Artwork Layout") {
                    ForEach(ArtworkLayout.allCases) { layout in
                        ChoiceRow(title: layout.title, detail: layout.detail, isSelected: artworkLayout == layout) { artworkLayout = layout }
                    }
                }
            }
            Section {
                Picker("Keep Screen Awake", selection: $keepAwakeRaw) {
                    ForEach(KeepScreenAwake.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                }
                if ThisDevice.name == "iPhone" {
                    Toggle("Show Artwork in Landscape", isOn: $landscapeArtwork)
                }
            } footer: {
                Text("Keep Screen Awake keeps the screen on while Second Chair is open and showing music. Choose While Charging for use beside your Mac.")
            }
        }
        .navigationTitle("Display")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension ArtworkLayout {
    var detail: String {
        switch self {
        case .automatic: "Adapts to the space on your screen."
        case .compact: "Shows the artwork beside the song."
        case .large: "Shows full-width artwork, and scrolls when needed."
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
