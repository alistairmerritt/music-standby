import Foundation
import Testing
@testable import StandByKit

/// A connection to the relay, held by the test.
private final class FakeWatcher: SessionWatching, @unchecked Sendable {
    private let lock = NSLock()
    private var open: [AsyncThrowingStream<Data, any Error>.Continuation] = []
    private var _requests: [URLRequest] = []
    private var _closed = 0
    let refuses: Bool
    init(refuses: Bool = false) { self.refuses = refuses }
    var requests: [URLRequest] { lock.withLock { _requests } }
    var closed: Int { lock.withLock { _closed } }

    func watch(_ request: URLRequest) -> AsyncThrowingStream<Data, any Error> {
        AsyncThrowingStream { continuation in
            lock.withLock { _requests.append(request); open.append(continuation) }
            continuation.onTermination = { [weak self] _ in self?.lock.withLock { self?._closed += 1 } }
            if refuses { continuation.finish(throwing: URLError(.badServerResponse)) }
        }
    }

    func says(_ state: SessionState) { _ = lock.withLock { open.last }?.yield(try! StandByWire.makeEncoder().encode(state)) }
    func says(raw: String) { _ = lock.withLock { open.last }?.yield(Data(raw.utf8)) }
    func breaks() { lock.withLock { open.last }?.finish(throwing: URLError(.networkConnectionLost)) }
}

/// Sleeps until the test lets go of that length, or the task is cancelled.
private final class Sleeps: @unchecked Sendable {
    private let lock = NSLock()
    private var allowed: [TimeInterval: Int] = [:]
    private var _asked: [TimeInterval] = []
    var asked: [TimeInterval] { lock.withLock { _asked } }
    func finish(_ seconds: TimeInterval) { lock.withLock { allowed[seconds, default: 0] += 1 } }
    func sleep(_ seconds: TimeInterval) async throws {
        lock.withLock { _asked.append(seconds) }
        while true {
            let go = lock.withLock { () -> Bool in
                guard let n = allowed[seconds], n > 0 else { return false }
                allowed[seconds] = n - 1
                return true
            }
            if go { return }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_000)
    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}

@Suite struct SessionWatchTests {
    private let sleeps = Sleeps()
    private let clock = Clock()

    private func make(_ http: FakeHTTP, _ watcher: FakeWatcher, store: any CredentialStore = InMemoryCredentialStore(testCredential)) -> RelayTransport {
        RelayTransport(configuration: relayConfiguration, credentials: store, http: http, watcher: watcher, device: { testDevice },
                       now: { [clock] in clock.now }, sleep: { [sleeps] in try await sleeps.sleep($0) }, jitter: { 0 })
    }

    private func eventually(_ what: Comment, _ good: () async -> Bool) async {
        for _ in 0..<1000 { if await good() { return }; try? await Task.sleep(for: .milliseconds(2)) }
        Issue.record(what)
    }

    /// Everything the transport has said, kept by a task.
    private func listen(_ transport: RelayTransport) async -> Log {
        let log = Log()
        let stream = await transport.subscribe()
        Task { for await event in stream { log.add(event) } }
        return log
    }
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [TransportEvent] = []
        func add(_ e: TransportEvent) { lock.withLock { events.append(e) } }
        var revisions: [UInt64] { lock.withLock { events.compactMap { if case .playback(let m) = $0 { UInt64(m.revision) } else { nil } } } }
        var connections: [ConnectionState] { lock.withLock { events.compactMap { if case .connection(let c) = $0 { c } else { nil } } } }
    }

    @Test func aWatchedSessionIsReadOnceAndNeverPolled() async {
        let (http, watcher) = (FakeHTTP([.json(sessionState("s1"))]), FakeWatcher())
        let transport = make(http, watcher)
        let log = await listen(transport)
        await transport.connect()
        await eventually("connects") { watcher.requests.count == 1 }
        for revision in 43...47 { watcher.says(sessionState("s1", revision: UInt64(revision))) }
        await eventually("shows each") { log.revisions == [42, 43, 44, 45, 46, 47] }
        #expect(await http.requests.count == 1)
        #expect(!sleeps.asked.contains(5), "no polling")
        #expect(watcher.requests[0].url?.path() == "/v1/session/socket")
        #expect(watcher.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer secret-token")
        await transport.disconnect()
    }

    @Test func aRelayWithoutItIsPolledAsBefore() async {
        let (http, watcher) = (FakeHTTP([.json(sessionState("s1"))]), FakeWatcher(refuses: true))
        let transport = make(http, watcher)
        let log = await listen(transport)
        await transport.connect()
        for polls in 1...4 {
            await eventually("poll \(polls)") { sleeps.asked.filter { $0 == 5 }.count == polls }
            sleeps.finish(5)
        }
        await eventually("reads") { await http.requests.count >= 5 }
        #expect(watcher.requests.count == 1, "not tried again until 30 s have passed")
        #expect(!log.connections.contains(.reconnecting), "nobody is told of a problem that isn't one")
        clock.advance(31)
        sleeps.finish(5)
        await eventually("tries again") { watcher.requests.count == 2 }
        clock.advance(31)
        for _ in 0..<3 { sleeps.finish(5) }
        await eventually("more polls") { await http.requests.count >= 9 }
        #expect(watcher.requests.count == 2, "then after 60")
        await transport.disconnect()
    }

    @Test func aBrokenConnectionIsReadAfreshAtOnce() async {
        let (http, watcher) = (FakeHTTP([.json(sessionState("s1")), .json(sessionState("s1", revision: 50))]), FakeWatcher())
        let transport = make(http, watcher)
        let log = await listen(transport)
        await transport.connect()
        await eventually("connects") { watcher.requests.count == 1 }
        watcher.says(sessionState("s1", revision: 43))
        await eventually("hears") { log.revisions.last == 43 }
        clock.advance(20)
        watcher.breaks()
        await eventually("reads and watches again") { log.revisions.last == 50 && watcher.requests.count == 2 }
        #expect(!sleeps.asked.contains(5))
        await transport.disconnect()
    }

    @Test func aConnectionThatKeepsBreakingIsNotHammered() async {
        let (http, watcher) = (FakeHTTP([.json(sessionState("s1"))]), FakeWatcher())
        let transport = make(http, watcher)
        let log = await listen(transport)
        await transport.connect()
        await eventually("connects") { watcher.requests.count == 1 }
        watcher.says(sessionState("s1", revision: 43))
        await eventually("hears") { log.revisions.last == 43 }
        watcher.breaks() // at once
        await eventually("polls instead") { sleeps.asked.contains(5) }
        #expect(watcher.requests.count == 1)
        await transport.disconnect()
    }

    @Test func itIsRenewedEveryFiveMinutes() async {
        let (http, watcher) = (FakeHTTP([.json(sessionState("s1"))]), FakeWatcher())
        let transport = make(http, watcher)
        let log = await listen(transport)
        await transport.connect()
        await eventually("connects") { watcher.requests.count == 1 }
        watcher.says(sessionState("s1", revision: 43))
        await eventually("hears") { log.revisions.last == 43 }
        sleeps.finish(300)
        await eventually("renews") { watcher.requests.count == 2 && watcher.closed == 1 }
        #expect(await http.requests.count == 2)
        await transport.disconnect()
    }

    /// A read that began before a change was heard can't put the old song back.
    @Test func aSlowReadNeverReplacesSomethingNewer() async {
        let (http, watcher) = (GatedHTTP(first: sessionState("s1"), later: sessionState("s1", revision: 42)), FakeWatcher())
        let transport = RelayTransport(configuration: relayConfiguration, credentials: InMemoryCredentialStore(testCredential), http: http, watcher: watcher, device: { testDevice },
                                       now: { [clock] in clock.now }, sleep: { [sleeps] in try await sleeps.sleep($0) }, jitter: { 0 })
        let log = await listen(transport)
        await transport.connect()
        await eventually("connects") { watcher.requests.count == 1 }
        let reading = Task { await transport.refreshState() }
        await eventually("is reading") { await http.waiting }
        watcher.says(sessionState("s1", revision: 60))
        await eventually("hears") { log.revisions.last == 60 }
        await http.answer()
        await reading.value
        #expect(log.revisions == [42, 60])
        await transport.disconnect()
    }

    @Test func leavingTheAppClosesIt() async {
        let (http, watcher) = (FakeHTTP([.json(sessionState("s1"))]), FakeWatcher())
        let transport = make(http, watcher)
        let log = await listen(transport)
        await transport.connect()
        await eventually("connects") { watcher.requests.count == 1 }
        await transport.suspend()
        await eventually("closes") { watcher.closed == 1 }
        watcher.says(sessionState("s1", revision: 99))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(log.revisions == [42])
        await transport.connect()
        await eventually("opens again") { watcher.requests.count == 2 }
        await transport.disconnect()
    }

    @Test func unpairedElsewhereWhileWatchingEndsThePairing() async {
        let (http, watcher) = (FakeHTTP([.json(sessionState("s1")), .failure(.unauthorized, status: 401)]), FakeWatcher())
        let store = InMemoryCredentialStore(testCredential)
        let transport = make(http, watcher, store: store)
        await transport.connect()
        await eventually("connects") { watcher.requests.count == 1 }
        watcher.says(sessionState("s1", revision: 43))
        clock.advance(20)
        try? await Task.sleep(for: .milliseconds(20))
        watcher.breaks()
        await eventually("forgets the credential") { store.load() == nil }
    }

    @Test func nonsenseIsNotShown() async {
        let (http, watcher) = (FakeHTTP([.json(sessionState("s1"))]), FakeWatcher())
        let transport = make(http, watcher)
        await transport.connect()
        await eventually("connects") { watcher.requests.count == 1 }
        watcher.says(raw: "<html>")
        await eventually("polls instead") { sleeps.asked.contains(5) }
        await transport.disconnect()
    }

    @Test func theAddressIsTheSameOverASocket() {
        #expect(URLSessionWatcher.socketURL(URL(string: "https://relay.example.com/v1/session/socket")!)?.absoluteString == "wss://relay.example.com/v1/session/socket")
        #expect(URLSessionWatcher.socketURL(URL(string: "http://127.0.0.1:8787/v1/session/socket")!)?.absoluteString == "ws://127.0.0.1:8787/v1/session/socket")
        #expect(URLSessionWatcher.socketURL(URL(string: "file:///etc/hosts")!) == nil)
    }
}

/// Answers the first read at once and holds the next until told.
private actor GatedHTTP: HTTPSending {
    let first: SessionState, later: SessionState
    private var count = 0
    private var gate: CheckedContinuation<Void, Never>?
    var waiting: Bool { gate != nil }
    init(first: SessionState, later: SessionState) { self.first = first; self.later = later }
    func answer() { gate?.resume(); gate = nil }
    func send(_ request: URLRequest, maxBytes: Int?) async throws -> (Data, HTTPURLResponse) {
        count += 1
        if count > 1 { await withCheckedContinuation { gate = $0 } }
        return (try StandByWire.makeEncoder().encode(count > 1 ? later : first), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!)
    }
}
