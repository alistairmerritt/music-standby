import Foundation

/// The relay's live view of a session: each value is a whole `SessionState`,
/// the first as soon as it connects and then one for each change (API-v1 §5).
/// Ends by throwing when the connection does. Stopping the reading closes it.
public protocol SessionWatching: Sendable {
    func watch(_ request: URLRequest) -> AsyncThrowingStream<Data, any Error>
}

/// Over a WebSocket, for the app while it's open. Never for the extension,
/// whose sockets iOS kills between taps.
public struct URLSessionWatcher: SessionWatching {
    /// A connection can die without a word, as when an iPhone leaves Wi-Fi.
    /// The relay answers a ping without waking, so asking costs it nothing.
    static let pingInterval: Duration = .seconds(15)
    static let pongDeadline: Duration = .seconds(5)
    /// Far more than a state needs: names, one song and an address.
    static let maximumFrame = 64 * 1024

    private let session: URLSession

    public init() {
        let configuration = URLSessionHTTP.configuration()
        // Quiet is normal here: `pingInterval` decides whether it's dead.
        configuration.timeoutIntervalForRequest = 24 * 60 * 60
        session = URLSession(configuration: configuration)
    }

    public func watch(_ request: URLRequest) -> AsyncThrowingStream<Data, any Error> {
        var request = request
        guard let url = request.url, let socketURL = Self.socketURL(url) else {
            return AsyncThrowingStream { $0.finish(throwing: TransportError.malformedResponse) }
        }
        request.url = socketURL
        request.timeoutInterval = 24 * 60 * 60
        let task = session.webSocketTask(with: request)
        task.delegate = RedirectRefusal.shared
        task.maximumMessageSize = Self.maximumFrame
        return AsyncThrowingStream { continuation in
            let reading = Task {
                do {
                    while !Task.isCancelled {
                        switch try await task.receive() {
                        case .data(let data): continuation.yield(data)
                        case .string(let text): continuation.yield(Data(text.utf8))
                        @unknown default: break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            let pinging = Task {
                while !Task.isCancelled {
                    try await Task.sleep(for: Self.pingInterval)
                    let heard = Heard()
                    task.sendPing { error in if error == nil { heard.mark() } }
                    try await Task.sleep(for: Self.pongDeadline)
                    if !heard.marked { task.cancel(with: .abnormalClosure, reason: nil); return }
                }
            }
            continuation.onTermination = { _ in
                pinging.cancel()
                reading.cancel()
                task.cancel(with: .normalClosure, reason: nil)
            }
            task.resume()
        }
    }

    /// The same address over a WebSocket. Plain `ws` only where `http` was,
    /// which `RelayConfiguration` allows only for a relay on this computer.
    static func socketURL(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        switch parts.scheme {
        case "https": parts.scheme = "wss"
        case "http": parts.scheme = "ws"
        default: return nil
        }
        return parts.url
    }
}

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var marked: Bool { lock.withLock { value } }
    func mark() { lock.withLock { value = true } }
}
