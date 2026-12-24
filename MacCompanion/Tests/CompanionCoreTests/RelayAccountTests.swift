import Foundation
import os
import StandByProtocol
import Testing
@testable import CompanionCore

/// Answers one test's requests from a list, then goes on giving the last.
private final class Answers: @unchecked Sendable {
    static let all = OSAllocatedUnfairLock<[String: Answers]>(initialState: [:])
    private let lock = NSLock()
    private var left: [(Int, String)?]
    private var asked = 0
    /// nil: no network.
    init(_ answers: [(Int, String)?]) { left = answers }
    func next() -> (Int, String)? { lock.withLock { asked += 1; return left.count > 1 ? left.removeFirst() : left[0] } }
    var count: Int { lock.withLock { asked } }
}

private final class StubProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let host = request.url?.host() ?? ""
        guard let answers = Answers.all.withLock({ $0[host] }), let (status, body) = answers.next() else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class MemoryStore: RelayCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: RelayCredentials?
    private var refusals: Int
    init(refusals: Int = 0) { self.refusals = refusals }
    func load() -> RelayCredentials? { lock.withLock { kept } }
    func save(_ credentials: RelayCredentials) throws {
        try lock.withLock {
            if refusals > 0 { refusals -= 1; throw ProtocolError(.internal, message: "Keychain") }
            kept = credentials
        }
    }
    func delete() throws { lock.withLock { kept = nil } }
}

private final class Waits: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [TimeInterval] = []
    func add(_ t: TimeInterval) { lock.withLock { list.append(t) } }
    var all: [TimeInterval] { lock.withLock { list } }
}

@MainActor
@Suite("Registering this Mac")
struct RelayAccountTests {
    private let device = DeviceIdentity(id: "MAC", name: "Studio Mac", kind: .mac)
    private let made = (201, #"{"pairingID":"p1","macToken":"t1"}"#)

    private func account(_ answers: [(Int, String)?], store: MemoryStore = MemoryStore()) -> (RelayAccount, Answers, Waits) {
        let host = "\(UUID().uuidString.lowercased()).test", list = Answers(answers), waits = Waits()
        Answers.all.withLock { $0[host] = list }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let account = RelayAccount(baseURL: URL(string: "https://\(host)")!, store: store, session: URLSession(configuration: configuration)) { wait in
            waits.add(wait)
            try await Task.sleep(for: .milliseconds(1))
        }
        return (account, list, waits)
    }

    private func registered(_ account: RelayAccount) async -> Bool {
        for _ in 0..<2000 where !account.isRegistered { try? await Task.sleep(for: .milliseconds(2)) }
        return account.isRegistered
    }

    @Test("Offline at first, it goes on trying, and is ready once it's online")
    func keepsTrying() async {
        let (account, answers, waits) = account([nil, nil, nil, made])
        await account.register(device: device)
        #expect(!account.isRegistered)
        #expect(account.lastError != nil)
        #expect(await registered(account))
        #expect(account.lastError == nil)
        #expect(account.token() == "t1")
        #expect(answers.count == 4)
        #expect(waits.all == [2, 4, 8])
    }

    @Test("Told it has asked too often, it waits five minutes")
    func refused() async {
        let (account, _, waits) = account([(429, #"{"error":{"code":"rate_limited"}}"#), made])
        await account.register(device: device)
        #expect(await registered(account))
        #expect(waits.all == [300])
    }

    @Test("A Keychain that refuses at first doesn't leave a second pairing behind")
    func keychain() async {
        let (account, answers, _) = account([made], store: MemoryStore(refusals: 2))
        await account.register(device: device)
        #expect(await registered(account))
        #expect(answers.count == 1)
    }

    @Test("Once is enough when it works, and with a pairing already there nothing is asked")
    func once() async {
        let (account, answers, waits) = account([made])
        await account.register(device: device)
        await account.register(device: device)
        #expect(account.isRegistered)
        #expect(answers.count == 1)
        #expect(waits.all.isEmpty)
    }

    @Test("Unpairing with no way to the relay keeps the pairing, says so, and works the second time")
    func unpairOffline() async {
        let store = MemoryStore()
        let (account, answers, _) = account([made, nil, (204, ""), made], store: store)
        await account.register(device: device)
        await account.unpair()
        #expect(account.isRegistered && account.token() == "t1" && store.load() != nil)
        #expect(account.lastError?.contains("Couldn’t unpair") == true)
        await account.unpair()
        #expect(account.lastError == nil)
        // No connection was open to say it's over: it registers again by itself.
        #expect(await registered(account))
        #expect(answers.count == 4)
    }

    @Test("A pairing ended from the other side is forgotten here")
    func unpairedAlready() async {
        let (account, answers, _) = account([made, (401, #"{"error":{"code":"unauthorized"}}"#), made])
        await account.register(device: device)
        await account.unpair()
        #expect(await registered(account))
        #expect(answers.count == 3 && account.lastError == nil)
    }

    @Test("Disconnected and connected again at once, there is one connection loop, not two")
    func oneLoop() async throws {
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let transport = RelayTransport(client: RelayClient(baseURL: URL(string: "https://nowhere.test")!)) { asked.withLock { $0 += 1 }; return nil }
        let hello = Hello(device: device)
        for _ in 0..<3 {
            await transport.connect(hello: Hello(device: device))
            try await Task.sleep(for: .milliseconds(50))
            await transport.disconnect()
        }
        await transport.connect(hello: Hello(device: device))
        try await Task.sleep(for: .milliseconds(200))
        await transport.connect(hello: Hello(device: device))
        asked.withLock { $0 = 0 }
        try await Task.sleep(for: .milliseconds(2200))
        #expect(asked.withLock { $0 } <= 3)
        await transport.disconnect()
    }
}
