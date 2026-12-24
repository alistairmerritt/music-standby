import AppIntents
import AppKit
import CompanionCore
import StandByProtocol
import SwiftUI

@main
struct MusicStandByApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var companion: Companion
    @State private var relay: RelayAccount?
    @State private var musicRemote: MusicRemoteAccount
    @State private var launchAtLogin = LaunchAtLogin()
    @State private var listening: ListeningWindows
    @State private var updates: Updates

    init() {
        if let folder = MenuRender.folder { MenuRender.run(into: folder) }
        if let folder = ListeningRender.folder { ListeningRender.run(into: folder) }
        // The build's own relay (MSBRelayHost in Info.plist), unless `relayURL`
        // in defaults names another; see RelayEndpoint. Neither: the mock.
        let relay = RelayEndpoint.current().map {
            RelayAccount(baseURL: $0, store: KeychainCredentialStore(account: $0.absoluteString))
        }
        let transport: any CompanionTransport = relay.map { RelayTransport(client: $0.client, token: $0.token) } ?? MockRelayTransport()
        let companion = Companion.live(transport: transport)
        if let relay {
            let device = companion.device
            let transport = companion.transport
            Task { await relay.register(device: device) }
            // Unpaired from the phone, or the relay was reset: start over.
            companion.onCredentialsRejected = {
                Task { @MainActor in
                    await relay.reregister(device: device)
                    await transport.connect(hello: Hello(device: device))
                }
            }
        }
        let musicRemote = MusicRemoteAccount()
        // Songs not in the library have no catalogue ID over Music's remote
        // protocol; they're looked up, unless `catalogArtwork` is off.
        let lookup: (any CatalogIDLookup)? = (UserDefaults.standard.object(forKey: "catalogArtwork") as? Bool) == false ? nil : ITunesCatalogIDs()
        let reader = { (client: MusicRemoteClient?) -> (any MusicRemoteReading)? in
            guard let client else { return nil }
            guard let lookup else { return client }
            return CatalogFillingRemote(remote: client, lookup: lookup)
        }
        companion.remote = reader(musicRemote.client)
        companion.catalogAlbums = lookup == nil ? nil : ITunesCatalogAlbums()
        musicRemote.onClientChange = { [weak companion] client in companion?.remote = reader(client) }
        companion.askLibrary = { addFailed, item in await LibraryDialog.ask(addFailed: addFailed, item: item) }
        // The history and ListenBrainz: both off until turned on in the
        // Listening window, and until then the companion never calls them.
        let listening = ListeningController(folder: Self.listeningFolder, tokens: KeychainListeningTokenStore(),
                                            http: URLSessionListeningHTTP(), appVersion: Self.shortVersion)
        listening.attach(to: companion)
        companion.start()
        AppDelegate.companion = companion
        AppDelegate.listening = listening
        // The Continue from iPhone Shortcuts action works on this companion.
        AppDependencyManager.shared.add(dependency: companion)
        _companion = State(initialValue: companion)
        _relay = State(initialValue: relay)
        _musicRemote = State(initialValue: musicRemote)
        _listening = State(initialValue: ListeningWindows(controller: listening))
        // The app's own updates (16 December 2026). What the updater finds
        // goes to the phone, through the relay, as "an update is available".
        let updates = Updates()
        updates.onFound = { [weak companion] version in companion?.reportAvailableUpdate(version) }
        _updates = State(initialValue: updates)
    }

    /// ~/Library/Application Support/<bundle ID>/Listening
    private static var listeningFolder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.alistairmerritt.MusicStandBy", isDirectory: true)
            .appendingPathComponent("Listening", isDirectory: true)
    }

    private static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(companion: companion, relay: relay, musicRemote: musicRemote, launchAtLogin: launchAtLogin, listening: listening,
                        updates: updates)
        } label: {
            // While Continue from iPhone is under way, including while its
            // library dialog is open, so it doesn't look stuck once the
            // panel has closed (28 November 2026).
            Image(systemName: companion.isAutomationDenied ? "exclamationmark.triangle"
                  : companion.handBack?.isWaiting == true ? "iphone.and.arrow.forward" : "music.note")
                .accessibilityLabel("Second Chair")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Holds termination until the companion has said goodbye to the relay, so a
/// deliberate quit isn't mistaken for a dropped connection.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var companion: Companion?
    static var listening: ListeningController?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // The song playing now, so a relaunch carries on counting it.
        Self.listening?.saveNow()
        guard let companion = Self.companion else { return .terminateNow }
        let listening = Self.listening
        Task {
            // A song counted just now reaches the history too.
            await listening?.finish()
            await companion.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
