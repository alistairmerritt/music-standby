import Foundation
import Security

/// Where a listening service's token is kept (6 December 2026).
public protocol ListeningTokenStore: Sendable {
    func load() -> String?
    func save(_ token: String) throws
    func delete()
}

/// The Keychain, as the relay's login is kept. Readable after the Mac's
/// first unlock, so the companion can send at login without asking.
public struct KeychainListeningTokenStore: ListeningTokenStore {
    public let service: String
    public let account: String

    public init(service: String = "com.alistairmerritt.MusicStandBy.listenbrainz", account: String = "user-token") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func load() -> String? {
        var result: AnyObject?
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Replaces the token in place, so a save that fails leaves the old one.
    public func save(_ token: String) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ListeningTokenError(status: status) }
    }

    public func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

public struct ListeningTokenError: Error, Equatable, Sendable {
    public var status: OSStatus
}

/// For tests and the render harness: nothing leaves memory.
public final class MemoryListeningTokenStore: ListeningTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    public init(_ token: String? = nil) {
        self.token = token
    }

    public func load() -> String? {
        lock.withLock { token }
    }

    public func save(_ token: String) throws {
        lock.withLock { self.token = token }
    }

    public func delete() {
        lock.withLock { token = nil }
    }
}
