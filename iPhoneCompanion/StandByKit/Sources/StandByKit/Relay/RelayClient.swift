import Foundation

/// The HTTP seam, so requests can be tested without a network.
public protocol HTTPSending: Sendable {
    /// `maxBytes` stops reading a response that grows past it.
    func send(_ request: URLRequest, maxBytes: Int?) async throws -> (Data, HTTPURLResponse)
}

/// Never follows a redirect, so a bearer token can't be carried to another host.
final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = RedirectRefusal()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

public struct URLSessionHTTP: HTTPSending {
    /// Nil for the extension, whose requests share a session only in bursts.
    private let shared: URLSession?
    private let bursts: BurstSessions?

    /// `reuseConnections: false` is for the Now Playing extension. iOS suspends
    /// it between taps and kills its sockets, so on an iPhone a kept connection
    /// was dead by the next tap whenever more than about 2 s had passed. So a
    /// session, and its connection, lasts only for a burst: requests while one
    /// is in flight, or within `BurstSessions.window` of the last, share it. A
    /// skip from StandBy sends the command, reads the state back and fetches
    /// the artwork at once; three connections at once took the extension to
    /// 5.97 MB against its 6 MB (16 November 2026).
    public init(reuseConnections: Bool = true) {
        shared = reuseConnections ? URLSession(configuration: Self.configuration()) : nil
        bursts = reuseConnections ? nil : BurstSessions(released: { _ = malloc_zone_pressure_relief(nil, 0) })
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.waitsForConnectivity = false
        return configuration
    }

    public func send(_ request: URLRequest, maxBytes: Int?) async throws -> (Data, HTTPURLResponse) {
        if let shared { return try await send(request, maxBytes: maxBytes, on: shared) }
        guard let bursts else { throw TransportError.notConnected }
        let session = bursts.begin()
        defer { bursts.end() }
        return try await send(request, maxBytes: maxBytes, on: session)
    }

    private func send(_ request: URLRequest, maxBytes: Int?, on session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let delegate = RedirectRefusal()
        guard let maxBytes else {
            let (data, response) = try await session.data(for: request, delegate: delegate)
            guard let http = response as? HTTPURLResponse else { throw TransportError.malformedResponse }
            return (data, http)
        }
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else { throw TransportError.malformedResponse }
        guard http.expectedContentLength <= Int64(maxBytes) else {
            bytes.task.cancel()
            throw TransportError.artworkUnavailable
        }
        var data = Data()
        data.reserveCapacity(max(0, Int(http.expectedContentLength)))
        for try await byte in bytes {
            guard data.count < maxBytes else {
                bytes.task.cancel()
                throw TransportError.artworkUnavailable
            }
            data.append(byte)
        }
        return (data, http)
    }
}

/// Sends a command and waits for the Mac's answer.
public protocol CommandSender: Sendable {
    /// `sessionID` is the Now Playing session the command came from. The relay
    /// refuses a command naming any other session. Nil when the relay has no
    /// session: the app's own actions, which read the Mac's state just
    /// before, and which the relay forwards anyway (16 November 2026).
    func send(_ command: RemoteCommand, sessionID: String?) async throws -> CommandAck
}

/// Authenticated HTTPS calls to the relay. Plain data and no process state, so
/// the extension can use it while the main app is suspended or gone.
public struct RelayClient: CommandSender, SessionReading, Sendable {
    /// Apple documents no time budget for a command handler. API-v1 §7 sets
    /// 1.5 s, just past the relay's own 1.2 s wait for the Mac. Unmeasured.
    public static let commandTimeout: TimeInterval = 1.5
    public static let defaultTimeout: TimeInterval = 10

    public let configuration: RelayConfiguration
    /// Needed only for the bearer form of the artwork path.
    public let pairingID: String?
    private let http: any HTTPSending
    private let token: @Sendable () -> String?
    private let artworkPolicy: ArtworkPolicy

    public init(configuration: RelayConfiguration, http: any HTTPSending, artworkPolicy: ArtworkPolicy = ArtworkPolicy(), pairingID: String? = nil, token: @escaping @Sendable () -> String?) {
        self.configuration = configuration
        self.http = http
        self.artworkPolicy = artworkPolicy
        self.pairingID = pairingID
        self.token = token
    }

    // MARK: Pairing

    /// Offers a six-digit code. Grants nothing: the person at the Mac must allow
    /// this phone, which `claimStatus(_:)` reports.
    public func claimPairing(code: PairingCode, device: DeviceIdentity) async throws -> PairingClaimResponse {
        var request = try makeRequest(RelayPath.claimPairing, method: "POST", bearer: nil)
        try attach(PairingClaimRequest(code: code.value, phone: device), to: &request)
        do {
            return try decode(PairingClaimResponse.self, from: try await perform(request).0)
        } catch TransportError.httpStatus(404), TransportError.commandRejected {
            // Whatever the relay calls it, a refused code is a refused code.
            throw TransportError.pairingRejected
        }
    }

    /// One poll of a claim, authenticated by its own secret. `approved` carries
    /// the phone token, once.
    public func claimStatus(_ claim: PairingClaimResponse) async throws -> PairingClaimStatus {
        let request = try makeRequest(RelayPath.claimStatus(id: claim.claimID), method: "GET", bearer: claim.claimSecret)
        do {
            return try decode(PairingClaimStatus.self, from: try await perform(request).0)
        } catch TransportError.pairingRevoked, TransportError.httpStatus(410) {
            // An unknown claim secret means the claim is gone.
            throw TransportError.pairingExpired
        }
    }

    // MARK: Session

    public func send(_ command: RemoteCommand, sessionID: String?) async throws -> CommandAck {
        var request = try makeRequest(RelayPath.commands, method: "POST", timeout: Self.commandTimeout)
        request.setValue(command.id.uuidString, forHTTPHeaderField: "Idempotency-Key")
        try attach(CommandRequest(command: command, sessionID: sessionID), to: &request)
        let response: CommandResponse
        do {
            response = try decode(CommandResponse.self, from: try await perform(request).0)
        } catch TransportError.timedOut {
            throw TransportError.macUnreachable
        }
        guard response.ack.commandID == command.id else { throw TransportError.malformedResponse }
        return response.ack
    }

    /// What the relay holds now: the session, if any, and the Mac's last state.
    public func fetchSession(timeout: TimeInterval = RelayClient.defaultTimeout) async throws -> SessionState {
        try decode(SessionState.self, from: try await perform(try makeRequest(RelayPath.session, method: "GET", timeout: timeout)).0)
    }

    /// Asks for the same as `fetchSession`, kept up to date over a connection.
    func watchRequest() throws -> URLRequest {
        try makeRequest(RelayPath.sessionSocket, method: "GET")
    }

    func sessionState(from data: Data) throws -> SessionState {
        try decode(SessionState.self, from: data)
    }

    /// Ends the session at the relay. It then starts no new one for the same
    /// listening session on the Mac (API-v1 §6).
    public func endSession(sessionID: String) async throws {
        var request = try makeRequest(RelayPath.endSession, method: "POST")
        try attach(SessionEndRequest(sessionID: sessionID), to: &request)
        _ = try await perform(request)
    }

    public func deletePairing() async throws {
        _ = try await perform(try makeRequest(RelayPath.pairing, method: "DELETE"))
    }

    // MARK: Push tokens

    public func registerStartToken(_ hex: String) async throws {
        var request = try makeRequest(RelayPath.startToken, method: "PUT")
        try attach(PushToStartTokenRegistration(token: hex), to: &request)
        _ = try await perform(request)
    }

    public func registerSessionToken(_ hex: String, sessionID: String) async throws {
        var request = try makeRequest(RelayPath.sessionToken, method: "PUT")
        try attach(SessionPushTokenRegistration(sessionID: sessionID, token: hex), to: &request)
        _ = try await perform(request)
    }

    public func invalidateSessionToken(sessionID: String) async throws {
        _ = try await perform(try makeRequest(RelayPath.sessionToken(id: sessionID), method: "DELETE"))
    }

    // MARK: Live Activity card (experiment, 23 November 2026)

    /// Lets the relay start the card when the Mac plays after a break.
    public func registerActivityStartToken(_ hex: String) async throws {
        var request = try makeRequest(RelayPath.activityStartToken, method: "PUT")
        try attach(ActivityTokenBody(token: hex), to: &request)
        _ = try await perform(request)
    }

    /// Turns the card off: the relay sends the reminder instead.
    public func removeActivityStartToken() async throws {
        _ = try await perform(try makeRequest(RelayPath.activityStartToken, method: "DELETE"))
    }

    /// The token iOS gave a card the relay started, for its updates.
    public func registerActivityToken(_ hex: String, activityID: String) async throws {
        var request = try makeRequest(RelayPath.activityToken, method: "PUT")
        try attach(ActivityTokenBody(activityID: activityID, token: hex), to: &request)
        _ = try await perform(request)
    }

    /// The card has gone: ended by the app, swiped away, or ended by iOS.
    public func removeActivityToken(activityID: String) async throws {
        _ = try await perform(try makeRequest(RelayPath.activityToken(id: activityID), method: "DELETE"))
    }

    /// Asks the relay to start the card now, for Player Display set to Live
    /// Activity. `fresh` also has it end the Now Playing session and push-start
    /// a hidden one, after the app has ended its own (API-v1 §15).
    ///
    /// `local`: the app is open and starts the card itself (no push budget).
    /// The answer is then the card's attributes and content as JSON, for the
    /// app to decode; empty when the relay pushed it instead (an older relay).
    @discardableResult
    public func requestActivity(fresh: Bool, local: Bool = false) async throws -> Data {
        var request = try makeRequest(RelayPath.activityStart, method: "POST")
        try attach(ActivityRequestBody(fresh: fresh, local: local), to: &request)
        return try await perform(request).0
    }

    /// Turns reminders on: the app's ordinary push token, for "Music playing" alerts.
    public func registerAlertToken(_ hex: String) async throws {
        var request = try makeRequest(RelayPath.alertToken, method: "PUT")
        try attach(AlertTokenRegistration(token: hex), to: &request)
        _ = try await perform(request)
    }

    /// Turns reminders off.
    public func removeAlertToken() async throws {
        _ = try await perform(try makeRequest(RelayPath.alertToken, method: "DELETE"))
    }

    /// The same token for Continue from iPhone, whatever the reminder setting
    /// (API-v1 §14): a background push needs no notification permission.
    public func registerDeviceToken(_ hex: String) async throws {
        var request = try makeRequest(RelayPath.deviceToken, method: "PUT")
        try attach(DeviceTokenRegistration(token: hex), to: &request)
        _ = try await perform(request)
    }

    /// Progress on a Continue from iPhone request, for the Mac.
    public func reportHandBack(_ report: HandBackStatusReport) async throws {
        var request = try makeRequest(RelayPath.handBackStatus, method: "POST")
        try attach(report, to: &request)
        _ = try await perform(request)
    }

    // MARK: Requests

    /// Authenticated with the phone token unless `bearer` says otherwise.
    func makeRequest(_ path: String, method: String, timeout: TimeInterval = RelayClient.defaultTimeout) throws -> URLRequest {
        guard let token = token() else { throw TransportError.notPaired }
        return try makeRequest(path, method: method, bearer: token, timeout: timeout)
    }

    func makeRequest(_ path: String, method: String, bearer: String?, timeout: TimeInterval = RelayClient.defaultTimeout) throws -> URLRequest {
        var base = configuration.baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: "\(base)/\(path)") else { throw TransportError.malformedResponse }
        return makeRequest(url: url, method: method, bearer: bearer, timeout: timeout)
    }

    private func makeRequest(url: URL, method: String, bearer: String?, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(String(StandByWire.version), forHTTPHeaderField: "X-Protocol-Version")
        if let bearer {
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func attach(_ body: some Encodable, to request: inout URLRequest) throws {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try StandByWire.makeEncoder().encode(body)
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try StandByWire.makeDecoder().decode(type, from: data)
        } catch {
            throw TransportError.malformedResponse
        }
    }

    private func perform(_ request: URLRequest, maxBytes: Int? = nil) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await sendRetryingDroppedConnection(request, maxBytes: maxBytes)
        } catch let error as TransportError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .timedOut {
            throw TransportError.timedOut
        } catch {
            throw TransportError.network(error.localizedDescription)
        }
        if let version = response.value(forHTTPHeaderField: "X-Protocol-Version").flatMap(Int.init), version != StandByWire.version {
            throw TransportError.commandRejected(.unsupportedProtocolVersion)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw Self.error(for: response, body: data)
        }
        return (data, response)
    }

    /// iOS suspends the extension between taps, and an idle connection dies
    /// meanwhile. Seen on an iPhone: a connection idle for 2.3 s or more failed
    /// the next request within 11 ms, as -1005 or as -999 with no cancellation
    /// of ours. One more try opens a fresh one. Only for requests the relay can
    /// safely see twice: a command carries its `Idempotency-Key`, so a repeated
    /// Next still skips one track.
    private func sendRetryingDroppedConnection(_ request: URLRequest, maxBytes: Int?) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await http.send(request, maxBytes: maxBytes)
        } catch let error as URLError where Self.isDroppedConnection(error) && Self.canRepeat(request) {
            return try await http.send(request, maxBytes: maxBytes)
        }
    }

    /// A cancellation counts only when nothing on our side cancelled.
    static func isDroppedConnection(_ error: URLError) -> Bool {
        switch error.code {
        case .networkConnectionLost: true
        case .cancelled: !Task.isCancelled
        default: false
        }
    }

    static func canRepeat(_ request: URLRequest) -> Bool {
        switch request.httpMethod ?? "GET" {
        case "GET", "HEAD", "PUT", "DELETE": true
        default: request.value(forHTTPHeaderField: "Idempotency-Key") != nil
        }
    }

    private static func error(for response: HTTPURLResponse, body: Data) -> TransportError {
        let detail = try? StandByWire.makeDecoder().decode(ErrorResponse.self, from: body).error
        switch (response.statusCode, detail?.code) {
        case (401, _), (_, .unauthorized?), (_, .pairingRevoked?):
            return .pairingRevoked
        case (429, _), (_, .rateLimited?):
            return .rateLimited(retryAfter: detail?.retryAfter ?? response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
        case (504, _), (_, .macUnreachable?):
            return .macUnreachable
        case (_, .pairingRejected?), (_, .pairingCodeInvalid?):
            return .pairingRejected
        case (_, .claimExpired?):
            return .pairingExpired
        case (_, .claimDenied?):
            return .pairingDenied
        case (_, let code?):
            return .commandRejected(code)
        default:
            return .httpStatus(response.statusCode)
        }
    }
}

// MARK: - Artwork

extension RelayClient: ArtworkFetching {
    /// A signed capability URL from the relay. Only its own host is trusted, and
    /// the phone token rides along so an expired signature still works.
    public func fetch(url: URL) async throws -> Data {
        try artworkPolicy.validate(url: url, allowedHost: configuration.host)
        return try await fetchArtwork(makeRequest(url: url, method: "GET", bearer: token(), timeout: artworkPolicy.timeout))
    }

    /// The bearer form, for when there is no signed URL to hand.
    public func fetch(id: String) async throws -> Data {
        guard ArtworkID.isValid(id), let pairingID else { throw TransportError.artworkUnavailable }
        return try await fetchArtwork(try makeRequest(RelayPath.artwork(pairingID: pairingID, artworkID: id), method: "GET", timeout: artworkPolicy.timeout))
    }

    private func fetchArtwork(_ source: URLRequest) async throws -> Data {
        var request = source
        request.setValue("\(ArtworkFormat.png.rawValue), \(ArtworkFormat.jpeg.rawValue)", forHTTPHeaderField: "Accept")
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await perform(request, maxBytes: artworkPolicy.maximumByteCount)
        } catch TransportError.pairingRevoked {
            // A bad signature also answers 401. Missing artwork never ends a pairing.
            throw TransportError.artworkUnavailable
        }
        try artworkPolicy.validate(data: data, contentType: response.value(forHTTPHeaderField: "Content-Type"))
        return data
    }
}

private struct AlertTokenRegistration: Encodable {
    let token: String
}

/// The card's token bodies (experiment): small enough not to need the shared protocol yet.
private struct ActivityRequestBody: Encodable {
    var fresh: Bool
    var local: Bool
}

private struct ActivityTokenBody: Encodable {
    var activityID: String?
    var token: String
}
