import Foundation
import Observation
import Security
import StandByProtocol

/// What the Mac keeps to talk to its relay.
public struct RelayCredentials: Codable, Equatable, Sendable {
    public var baseURL: URL
    public var pairingID: String
    public var macToken: String

    public init(baseURL: URL, pairingID: String, macToken: String) {
        self.baseURL = baseURL
        self.pairingID = pairingID
        self.macToken = macToken
    }
}

public protocol RelayCredentialStore: Sendable {
    func load() -> RelayCredentials?
    func save(_ credentials: RelayCredentials) throws
    func delete() throws
}

/// The app's store: one generic-password item in the login Keychain.
public struct KeychainCredentialStore: RelayCredentialStore {
    public let service: String
    public let account: String

    public init(service: String = "com.alistairmerritt.MusicStandBy.relay", account: String) {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func load() -> RelayCredentials? {
        var result: AnyObject?
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(RelayCredentials.self, from: data)
    }

    public func save(_ credentials: RelayCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw ProtocolError(.internal, message: "Keychain error \(status)") }
    }

    public func delete() throws {
        SecItemDelete(query as CFDictionary)
    }
}

/// A 0600 JSON file. For `msbctl` and tests, which shouldn't touch the Keychain.
public struct FileCredentialStore: RelayCredentialStore {
    public let url: URL
    public init(url: URL) { self.url = url }

    public func load() -> RelayCredentials? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(RelayCredentials.self, from: data)
    }

    public func save(_ credentials: RelayCredentials) throws {
        try JSONEncoder().encode(credentials).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public func delete() throws {
        try? FileManager.default.removeItem(at: url)
    }
}

/// The Mac's registration with one relay: creates the pairing on first use,
/// hands out pairing codes, and unpairs. The token goes to `RelayTransport`
/// through `token`, which is safe to call from any thread.
@MainActor
@Observable
public final class RelayAccount {
    public let client: RelayClient
    public private(set) var credentials: RelayCredentials?
    /// The code on screen, while it is valid.
    public private(set) var pairingCode: PairingCodeResponse?
    /// A new code has been asked for and hasn't come yet.
    public private(set) var isRequestingCode = false
    public private(set) var lastError: String?

    @ObservationIgnored private let store: RelayCredentialStore
    @ObservationIgnored private let tokenBox: TokenBox
    @ObservationIgnored private let pause: @Sendable (TimeInterval) async throws -> Void
    @ObservationIgnored private var retrying: Task<Void, Never>?
    @ObservationIgnored private var isRegistering = false
    @ObservationIgnored private var device: DeviceIdentity?
    @ObservationIgnored private var wasRefused = false
    /// Made at the relay, not kept here yet.
    @ObservationIgnored private var unsaved: RelayCredentials?

    public init(baseURL: URL, store: RelayCredentialStore, session: URLSession = .shared,
                pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        client = RelayClient(baseURL: baseURL, session: session)
        self.pause = pause
        self.store = store
        let saved = store.load().flatMap { $0.baseURL == baseURL ? $0 : nil }
        credentials = saved
        tokenBox = TokenBox(saved?.macToken)
    }

    /// For the transport. Reads a lock-protected copy, not the Keychain.
    public nonisolated var token: @Sendable () -> String? {
        let box = tokenBox
        return { box.value }
    }

    public var isRegistered: Bool { credentials != nil }

    /// Creates the pairing once. Safe to call on every launch. When it can't
    /// (no Wi-Fi yet at login, or the relay is busy), it goes on trying: until
    /// 24 December 2026 it asked once, and a Mac that was offline then never
    /// got a pairing code until the app was opened again.
    public func register(device: DeviceIdentity) async {
        self.device = device
        retrying?.cancel()
        retrying = nil
        guard await !tryRegistering(device) else { return }
        retrying = Task { [weak self, pause] in
            var wait: TimeInterval = 2
            while !Task.isCancelled {
                guard let refused = self?.wasRefused else { return }
                // Refused for asking too much: the relay counts by the hour.
                try? await pause(refused ? 300 : wait)
                wait = min(60, wait * 2)
                guard !Task.isCancelled, let self else { return }
                if await tryRegistering(device) { return }
            }
        }
    }

    /// True when there's nothing left to do.
    private func tryRegistering(_ device: DeviceIdentity) async -> Bool {
        guard credentials == nil else { return true }
        // An attempt already on its way sets them.
        guard !isRegistering else { return false }
        isRegistering = true
        defer { isRegistering = false }
        do {
            let made: RelayCredentials
            if let unsaved {
                made = unsaved
            } else {
                let created = try await client.createPairing(device: device)
                made = RelayCredentials(baseURL: client.baseURL, pairingID: created.pairingID, macToken: created.macToken)
            }
            // A Keychain that refuses is asked again, not given a second pairing.
            unsaved = made
            try store.save(made)
            unsaved = nil
            credentials = made
            tokenBox.value = made.macToken
            wasRefused = false
            lastError = nil
            return true
        } catch {
            wasRefused = (error as? ProtocolError)?.code == .rateLimited
            lastError = "This Mac couldn’t connect. Second Chair will keep trying."
            return false
        }
    }

    public func requestPairingCode() async {
        guard let credentials, !isRequestingCode else { return }
        isRequestingCode = true
        defer { isRequestingCode = false }
        do {
            pairingCode = try await client.newPairingCode(macToken: credentials.macToken)
            lastError = nil
        } catch {
            lastError = "Couldn’t get a pairing code. Check that this Mac is online, then try again."
        }
    }

    public func clearPairingCode() {
        pairingCode = nil
    }

    /// The relay rejected or revoked this Mac's credential (unpaired from the
    /// phone, or the relay's data was reset): forget it and register afresh.
    public func reregister(device: DeviceIdentity) async {
        try? store.delete()
        credentials = nil
        tokenBox.value = nil
        pairingCode = nil
        await register(device: device)
    }

    /// Revokes both sides' credentials, and registers afresh.
    ///
    /// When the relay can't be reached nothing changes and it says so: until
    /// 24 December 2026 the Mac forgot its credential anyway, so it could
    /// neither ask again nor connect, and whoever was paired stayed paired.
    public func unpair() async {
        guard let credentials else { return }
        do {
            try await client.unpair(macToken: credentials.macToken)
        } catch let error as ProtocolError where [.unauthorized, .pairingRevoked, .notFound].contains(error.code) {
            // Ended already, from the other side.
        } catch {
            lastError = "Couldn’t unpair. Check that this Mac is online, then try again."
            return
        }
        lastError = nil
        // The relay closes the socket before it answers, and that registers
        // this Mac afresh: the new registration isn't the one to forget.
        guard self.credentials == credentials else { return }
        try? store.delete()
        self.credentials = nil
        tokenBox.value = nil
        pairingCode = nil
        // With no connection to close, nothing else would register it again.
        guard let device else { return }
        Task { [weak self, pause] in
            try? await pause(3)
            guard let self, self.credentials == nil else { return }
            await register(device: device)
        }
    }
}

/// A lock-protected token so the transport can read it off the main actor.
final class TokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: String?
    init(_ value: String?) { _value = value }
    var value: String? {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

extension ProtocolError: @retroactive LocalizedError {
    public var errorDescription: String? {
        message.map { "\(code): \($0)" } ?? code.rawValue
    }
}
