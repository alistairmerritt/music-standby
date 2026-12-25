import Foundation
import Network
import os
import StandByProtocol

/// The Mac's WebSocket to the relay (docs/relay/API-v1.md §5).
///
/// Connects with the Mac's bearer token, says `hello` on every connection, and
/// reconnects after any drop with exponential backoff from 1 s to 30 s, ±20 %
/// jitter, reset only after a connection that lasted a minute
/// (`ReconnectBackoff`), or at once when the network comes back. It gives up only when the relay refuses the
/// credential, revokes the pairing, or another connection for the same pairing
/// replaces this one. Pings every 30 s; a pong missing for 10 s counts as a
/// drop. Resending state after a reconnect is `Companion`'s job: it does so on
/// every `welcome`.
public actor RelayTransport: CompanionTransport {
    public nonisolated let inbound: AsyncStream<RelayFrame>
    public nonisolated let statusUpdates: AsyncStream<ConnectionStatus>
    private let inboundContinuation: AsyncStream<RelayFrame>.Continuation
    private let statusContinuation: AsyncStream<ConnectionStatus>.Continuation

    public let client: RelayClient
    private let token: @Sendable () -> String?
    private let session: URLSession

    private var hello: Hello?
    private var wanted = false
    private var socket: URLSessionWebSocketTask?
    private var isOpen = false
    private var runner: Task<Void, Never>?
    /// Counts connects and disconnects: a loop told to stop may still be
    /// finishing when the next begins, and mustn't touch what's now that one's.
    private var turn = 0
    private var backoff = ReconnectBackoff()
    /// The wait before the next try, which the network coming back cuts short.
    private var nap: Task<Void, Never>?
    private var paths: NWPathMonitor?
    private var hadNetwork = true

    public var pingInterval: Duration = .seconds(30)
    public var pongDeadline: Duration = .seconds(10)

    public init(client: RelayClient, token: @escaping @Sendable () -> String?) {
        (inbound, inboundContinuation) = AsyncStream.makeStream(of: RelayFrame.self, bufferingPolicy: .unbounded)
        (statusUpdates, statusContinuation) = AsyncStream.makeStream(of: ConnectionStatus.self, bufferingPolicy: .bufferingNewest(16))
        self.client = client
        self.token = token
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        session = URLSession(configuration: configuration)
    }

    deinit { paths?.cancel() }

    // MARK: CompanionTransport

    public func connect(hello: Hello) async {
        self.hello = hello
        wanted = true
        guard runner == nil else { return }
        watchTheNetwork()
        turn += 1
        let mine = turn
        runner = Task { await self.run(mine) }
    }

    public func disconnect() async {
        wanted = false
        turn += 1
        runner?.cancel()
        runner = nil
        nap?.cancel()
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        isOpen = false
        statusContinuation.yield(.disconnected)
    }

    public func send(_ frame: MacFrame) async throws {
        guard isOpen, let socket else { throw ProtocolError(.notConnected) }
        try await socket.send(.string(String(decoding: try frame.encoded(), as: UTF8.self)))
    }

    public func uploadArtwork(_ image: Data, descriptor: ArtworkDescriptor) async throws {
        guard let token = token() else { throw ProtocolError(.notConnected, message: "not registered with the relay") }
        _ = try await client.uploadArtwork(image, descriptor: descriptor, macToken: token)
    }

    // MARK: Connection loop

    private func run(_ mine: Int) async {
        defer { if turn == mine { runner = nil } }   // so a later connect() can start again
        while wanted, turn == mine, !Task.isCancelled {
            guard let token = token() else {
                // Not registered yet; RelayAccount is creating the pairing.
                statusContinuation.yield(ConnectionStatus(phase: .connecting, peerName: client.host))
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            let started = Date()
            let outcome = await runOnce(token: token, turn: mine)
            guard turn == mine else { return }   // disconnect() was called, and saw to these
            isOpen = false
            socket = nil
            guard wanted, !Task.isCancelled else { return }
            switch outcome {
            case .stop(let error):
                wanted = false
                statusContinuation.yield(.failed(error))
                return
            case .retry(let error):
                let base = backoff.next(afterConnectionLasting: Date().timeIntervalSince(started))
                let delay = base * Double.random(in: 0.8...1.2)
                statusContinuation.yield(.reconnecting(at: Date().addingTimeInterval(delay), after: error))
                // Come back already, it's tried at once.
                let wait = Task<Void, Never> { try? await Task.sleep(for: .seconds(delay)) }
                nap = wait
                await wait.value
                nap = nil
            }
        }
    }

    private func watchTheNetwork() {
        guard paths == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let there = path.status == .satisfied
            Task { await self?.network(isThere: there) }
        }
        monitor.start(queue: .global(qos: .utility))
        paths = monitor
    }

    /// After an outage the wait has grown to 30 s, all of it spent with the
    /// network already back (seen in a Mac without Wi-Fi for 40 s, 25 December
    /// 2026). One try for each return: a relay that's down, with the network
    /// there, still sees only the backoff.
    func network(isThere: Bool) async {
        defer { hadNetwork = isThere }
        guard isThere, !hadNetwork else { return }
        nap?.cancel()
        // One left open may be dead without having heard so: asked now, not in 30 s.
        guard isOpen, let socket else { return }
        if !(await Self.ping(deadline: .seconds(5), send: { socket.sendPing(pongReceiveHandler: $0) })) {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    private enum Outcome {
        case retry(ProtocolError)
        case stop(ProtocolError)
    }

    private func runOnce(token: String, turn mine: Int) async -> Outcome {
        statusContinuation.yield(ConnectionStatus(phase: .connecting, peerName: client.host))
        var request = URLRequest(url: client.socketURL)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let socket = session.webSocketTask(with: request)
        self.socket = socket
        socket.resume()

        var pinger: Task<Void, Never>?
        defer { pinger?.cancel() }
        do {
            guard let hello else { return .stop(ProtocolError(.internal, message: "no hello")) }
            try await socket.send(.string(String(decoding: try MacFrame.hello(hello).encoded(), as: UTF8.self)))
            var welcomed = false
            while true {
                let frame = try await receive(socket)
                guard turn == mine else { throw CancellationError() }
                if !welcomed, case .welcome = frame {
                    welcomed = true
                    isOpen = true
                    statusContinuation.yield(.connected(to: client.host, since: Date()))
                    pinger = Task { await self.keepAlive(socket) }
                }
                inboundContinuation.yield(frame)
                if case .revoked(let reason) = frame {
                    socket.cancel(with: .normalClosure, reason: nil)
                    return .stop(ProtocolError(.pairingRevoked, message: reason))
                }
                if case .error(let error) = frame, error.code == .unsupportedProtocolVersion {
                    return .stop(error)
                }
            }
        } catch {
            let status = (socket.response as? HTTPURLResponse)?.statusCode
            let close = socket.closeCode.rawValue
            if status == 401 { return .stop(ProtocolError(.unauthorized, message: "the relay refused this Mac's credential")) }
            if close == 4410 { return .stop(ProtocolError(.pairingRevoked)) }
            if close == 4409 { return .stop(ProtocolError(.notConnected, message: "another connection for this Mac replaced this one")) }
            socket.cancel(with: .goingAway, reason: nil)
            return .retry(ProtocolError(.notConnected, message: describe(error, status: status, close: close)))
        }
    }

    private func receive(_ socket: URLSessionWebSocketTask) async throws -> RelayFrame {
        switch try await socket.receive() {
        case .string(let text): return try RelayFrame.decode(Data(text.utf8))
        case .data(let data): return try RelayFrame.decode(data)
        @unknown default: throw ProtocolError(.invalidFrame)
        }
    }

    /// A ping every `pingInterval`; no pong within `pongDeadline` drops the socket.
    private func keepAlive(_ socket: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: pingInterval)
            guard !Task.isCancelled else { return }
            let answered = await Self.ping(deadline: pongDeadline) { socket.sendPing(pongReceiveHandler: $0) }
            guard !Task.isCancelled else { return }
            if !answered {
                socket.cancel(with: .goingAway, reason: nil)
                return
            }
        }
    }

    /// Sends one ping through `send` and answers true only for a pong within `deadline`.
    ///
    /// The first of the pong, the deadline and cancellation settles the answer;
    /// anything after it is ignored. URLSession can call a pong handler more than
    /// once (again as the socket is torn down), which crashed the app when this
    /// resumed a continuation directly, and may never call it on a dead connection,
    /// which left the old deadline waiting on the ping anyway.
    static func ping(
        deadline: Duration,
        send: (@escaping @Sendable (Error?) -> Void) -> Void
    ) async -> Bool {
        let pending = OSAllocatedUnfairLock<CheckedContinuation<Bool, Never>?>(initialState: nil)
        let settle: @Sendable (Bool) -> Void = { answer in
            let waiting = pending.withLock { continuation -> CheckedContinuation<Bool, Never>? in
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: answer)
        }
        var timer: Task<Void, Never>?
        let answered = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending.withLock { $0 = continuation }
                timer = Task {
                    try? await Task.sleep(for: deadline)
                    settle(false)
                }
                send { error in settle(error == nil) }
            }
        } onCancel: {
            settle(false)
        }
        timer?.cancel()
        return answered
    }

    private func describe(_ error: Error, status: Int?, close: Int) -> String {
        var parts = [(error as NSError).localizedDescription]
        if let status { parts.append("HTTP \(status)") }
        if close != 0 { parts.append("close \(close)") }
        return parts.joined(separator: ", ")
    }
}

/// The wait before each reconnect, before jitter: 1 s, doubling to 30 s.
///
/// Only a connection that lasted more than a minute starts it again from 1 s.
/// The relay's `welcome` doesn't: a relay that welcomes and then drops straight
/// away (after a bad deploy, say) would otherwise get a reconnect about every
/// second from every Mac, indefinitely. Counted this way, the sixth drop in a
/// row already waits 30 s.
struct ReconnectBackoff {
    static let cap: TimeInterval = 30
    /// A connection must last longer than this to reset the count.
    static let resetAfter: TimeInterval = 60

    private(set) var failures = 0

    /// The base delay after a connection, welcomed or not, that lasted `lasted` seconds.
    mutating func next(afterConnectionLasting lasted: TimeInterval) -> TimeInterval {
        if lasted > Self.resetAfter { failures = 0 }
        failures += 1
        return min(Self.cap, pow(2.0, Double(failures - 1)))
    }
}
