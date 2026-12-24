import Foundation
import Network

/// HTTP for the Now Playing extension, over a TLS connection of its own.
///
/// iOS ends the extension at about 6 MB, and `URLSession` was the largest
/// thing in it: a first request cost about 1 MB more than this, and each
/// later burst about twice as much (measured 23 December 2026). The extension
/// sends a few small requests to one host, so it needs very little of HTTP:
/// one request at a time on a connection, no redirects, no cookies, no cache.
/// The app and the widgets keep `URLSession`.
///
/// Requests in a burst use the same connection when it's free. It's closed a
/// second after the last one, since iOS kills a suspended extension's sockets.
public final class DirectHTTP: HTTPSending, @unchecked Sendable {
    /// One for the process: the player's services are made anew for each Mac.
    public static let forExtension: any HTTPSending = DirectHTTP()

    private let lock = NSLock()
    private let window: TimeInterval
    private var idle: (wire: Wire, host: String, since: Date)?

    init(window: TimeInterval = BurstSessions.defaultWindow) { self.window = window }

    deinit { idle?.wire.close() }

    public func send(_ request: URLRequest, maxBytes: Int?) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, let target = Target(url) else { throw URLError(.badURL) }
        let bytes = try Self.message(for: request, target: target)
        let wire = takeIdle(for: target.key) ?? Wire(target)
        do {
            let reader = try await wire.exchange(bytes, maxBytes: maxBytes, timeout: request.timeoutInterval)
            guard let response = HTTPURLResponse(url: url, statusCode: reader.status, httpVersion: "HTTP/1.1", headerFields: reader.headers) else {
                throw URLError(.badServerResponse)
            }
            if reader.leavesConnectionOpen { keep(wire, for: target.key) } else { wire.close() }
            return (reader.body, response)
        } catch {
            wire.close()
            throw error
        }
    }

    // MARK: The one connection kept between requests

    private func takeIdle(for host: String) -> Wire? {
        let held = lock.withLock { defer { idle = nil }; return idle }
        guard let held else { return nil }
        let age = Date().timeIntervalSince(held.since)
        guard held.host == host, (0..<window).contains(age), held.wire.isReady else {
            held.wire.close()
            return nil
        }
        return held.wire
    }

    private func keep(_ wire: Wire, for host: String) {
        let before = lock.withLock { defer { idle = (wire, host, Date()) }; return idle }
        before?.wire.close()
        Task { [weak self, window] in
            try? await Task.sleep(for: .seconds(window + 0.05))
            guard let self, self.lock.withLock({ guard self.idle?.wire === wire else { return false }; self.idle = nil; return true }) else { return }
            wire.close()
            try? await Task.sleep(for: .milliseconds(200))
            _ = malloc_zone_pressure_relief(nil, 0)
        }
    }

    // MARK: The request

    struct Target: Sendable {
        let host: String
        let port: UInt16
        let secure: Bool
        var key: String { "\(secure)|\(host)|\(port)" }

        /// HTTPS, or a development relay on this device, as `RelayConfiguration` allows.
        init?(_ url: URL) {
            guard let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
            switch url.scheme?.lowercased() {
            case "https": secure = true
            case "http" where ["localhost", "127.0.0.1", "::1"].contains(host): secure = false
            default: return nil
            }
            guard let port = UInt16(exactly: url.port ?? (secure ? 443 : 80)), port > 0 else { return nil }
            self.host = host
            self.port = port
        }
    }

    static func message(for request: URLRequest, target: Target) throws -> Data {
        guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { throw URLError(.badURL) }
        var path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        if let query = parts.percentEncodedQuery { path += "?\(query)" }
        let method = request.httpMethod ?? "GET"
        let name = target.host.contains(":") ? "[\(target.host)]" : target.host
        var lines = ["\(method) \(path) HTTP/1.1",
                     "Host: \(name)\(target.port == (target.secure ? 443 : 80) ? "" : ":\(target.port)")",
                     "Accept: */*", "Accept-Encoding: identity"]
        lines += (request.allHTTPHeaderFields ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
        if request.httpBody != nil || ["POST", "PUT", "PATCH"].contains(method) { lines.append("Content-Length: \(request.httpBody?.count ?? 0)") }
        // A line break in a value would add a header, or a whole request.
        guard lines.allSatisfy({ !$0.contains { $0.isNewline } && !$0.contains("\0") }) else { throw URLError(.badURL) }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + (request.httpBody ?? Data())
    }
}

/// One connection, one request at a time. Everything below runs on its queue.
private final class Wire: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "DirectHTTP")
    private var started = false
    private var reader = HTTPResponseReader()
    private var outgoing: Data?
    private var answer: CheckedContinuation<HTTPResponseReader, Error>?
    private var lastProgress = DispatchTime.now()
    private var turn = 0

    init(_ target: DirectHTTP.Target) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        var tls: NWProtocolTLS.Options?
        if target.secure {
            // The system checks the certificate and its name, as it does for URLSession.
            let options = NWProtocolTLS.Options()
            sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv12)
            sec_protocol_options_add_tls_application_protocol(options.securityProtocolOptions, "http/1.1")
            tls = options
        }
        connection = NWConnection(host: NWEndpoint.Host(target.host), port: NWEndpoint.Port(rawValue: target.port) ?? .https,
                                  using: NWParameters(tls: tls, tcp: tcp))
    }

    var isReady: Bool { if case .ready = connection.state { true } else { false } }

    func close() { connection.cancel() }

    /// `timeout` is how long nothing may arrive, as with `URLSession`.
    func exchange(_ bytes: Data, maxBytes: Int?, timeout: TimeInterval) async throws -> HTTPResponseReader {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    self.answer = continuation
                    self.reader = HTTPResponseReader(maxBytes: maxBytes)
                    self.lastProgress = .now()
                    self.turn += 1
                    self.watch(timeout, turn: self.turn)
                    if self.started {
                        self.write(bytes)
                    } else {
                        self.started = true
                        self.outgoing = bytes
                        self.connection.stateUpdateHandler = { [weak self] in self?.changed($0) }
                        self.connection.start(queue: self.queue)
                    }
                }
            }
        } onCancel: {
            queue.async { self.finish(.failure(CancellationError())) }
        }
    }

    private func changed(_ state: NWConnection.State) {
        switch state {
        case .ready:
            if let bytes = outgoing { outgoing = nil; write(bytes) }
        // No route, or refused: `URLSession` fails here too, rather than wait for a better network.
        case .waiting(let error), .failed(let error):
            finish(.failure(Self.failure(error)))
        case .cancelled:
            finish(.failure(URLError(.networkConnectionLost)))
        default:
            break
        }
    }

    private func write(_ bytes: Data) {
        connection.send(content: bytes, completion: .contentProcessed { [weak self] error in
            // An answer may already be on its way (a refusal before the whole request was read).
            if let self, let error, !self.reader.hasStarted { self.finish(.failure(Self.failure(error))) }
        })
        read(turn)
    }

    private func read(_ turn: Int) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, ended, error in
            guard let self, self.answer != nil, self.turn == turn else { return }
            do {
                if let data, !data.isEmpty {
                    self.lastProgress = .now()
                    try self.reader.take(data)
                }
                if !self.reader.isComplete, ended || error != nil {
                    guard self.reader.hasStarted || error != nil else { throw URLError(.networkConnectionLost) }
                    if let error { throw Self.failure(error) }
                    do { try self.reader.end() } catch { throw URLError(.networkConnectionLost) }
                }
            } catch HTTPResponseReader.Failure.tooLong {
                return self.finish(.failure(TransportError.artworkUnavailable))
            } catch HTTPResponseReader.Failure.malformed {
                return self.finish(.failure(TransportError.malformedResponse))
            } catch {
                return self.finish(.failure(error))
            }
            self.reader.isComplete ? self.finish(.success(self.reader)) : self.read(turn)
        }
    }

    private func watch(_ timeout: TimeInterval, turn: Int) {
        queue.asyncAfter(deadline: lastProgress + timeout) { [weak self] in
            guard let self, self.answer != nil, self.turn == turn else { return }
            if DispatchTime.now() >= self.lastProgress + timeout { self.finish(.failure(URLError(.timedOut))) } else { self.watch(timeout, turn: turn) }
        }
    }

    private func finish(_ result: Result<HTTPResponseReader, Error>) {
        guard let answer else { return }
        self.answer = nil
        reader = HTTPResponseReader()
        answer.resume(with: result)
    }

    /// In `URLSession`'s words, which `RelayClient` knows: a lost connection is tried once more.
    private static func failure(_ error: NWError) -> URLError {
        switch error {
        case .posix(.ECONNRESET), .posix(.EPIPE), .posix(.ENOTCONN), .posix(.ECONNABORTED), .posix(.ECANCELED): URLError(.networkConnectionLost)
        case .posix(.ETIMEDOUT): URLError(.timedOut)
        case .posix(.ENETDOWN), .posix(.ENETUNREACH), .posix(.EHOSTUNREACH): URLError(.notConnectedToInternet)
        case .tls: URLError(.secureConnectionFailed)
        case .dns: URLError(.cannotFindHost)
        default: URLError(.cannotConnectToHost)
        }
    }
}
