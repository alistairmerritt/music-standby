import Foundation
import os

/// Sends a request and hands back the response. A fake stands in for tests.
public protocol ListeningHTTP: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// URLSession without cookies or a cache: nothing of the account is kept
/// on disk beyond the token in the Keychain.
public struct URLSessionListeningHTTP: ListeningHTTP {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

/// ListenBrainz (listenbrainz.org), the open listening service (6 December
/// 2026). The person pastes their user token from ListenBrainz's settings;
/// there's no app key, account of ours or agreement to hold. Checked
/// against the API's documentation and server source on 5 December 2026
/// (Records/feature-expansion-5-dec/research/listenbrainz-verification.md):
///
/// - `Authorization: Token <token>`; a User-Agent naming the app and a way
///   to reach its maker on every request.
/// - Listens are `single` (one) or `import` (several, at most 1,000; kept
///   to 100 here, since one bad listen refuses the whole request).
/// - 200 means queued: the service drops a copy of a listen it has on its
///   own, so sending the same listen again after a failure is safe.
/// - 401 is the token (reset, or the account paused); 429 says when to
///   come back in `X-RateLimit-Reset-In`; 5xx is worth retrying.
public struct ListenBrainz: ScrobbleProvider {
    public static let apiURL = URL(string: "https://api.listenbrainz.org")!
    /// Where the person finds their user token.
    public static let tokenPage = URL(string: "https://listenbrainz.org/settings/")!
    /// The earliest time ListenBrainz takes (1 October 2002).
    static let earliest = Date(timeIntervalSince1970: 1_033_430_400)
    /// The longest length it takes, in milliseconds (24 days).
    static let longestMilliseconds = 2_073_600_000

    public let name = "ListenBrainz"
    public let batchLimit = 100
    private let token: String
    private let http: any ListeningHTTP
    private let appVersion: String
    private let now: @Sendable () -> Date

    public init(token: String, http: any ListeningHTTP, appVersion: String, now: @escaping @Sendable () -> Date = Date.init) {
        self.token = token
        self.http = http
        self.appVersion = appVersion
        self.now = now
    }

    // MARK: Checking a token

    public enum TokenCheck: Equatable, Sendable {
        case valid(userName: String)
        /// ListenBrainz doesn't know it (mistyped, or reset since).
        case invalid
        /// No answer: offline, or the service is down.
        case unreachable
    }

    /// Asks ListenBrainz whose token it is. The token goes in the header,
    /// never the address, so it can't end up in a log of URLs.
    public static func check(token: String, http: any ListeningHTTP, appVersion: String) async -> TokenCheck {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, !token.contains(where: \.isNewline) else { return .invalid }
        var request = URLRequest(url: apiURL.appendingPathComponent("1/validate-token"))
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(userAgent(appVersion), forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await http.send(request) else { return .unreachable }
        guard response.statusCode == 200 else {
            listeningLog.log("ListenBrainz answered \(response.statusCode, privacy: .public) to the token check")
            return response.statusCode == 400 || response.statusCode == 401 ? .invalid : .unreachable
        }
        struct Answer: Decodable {
            var valid: Bool
            var user_name: String?
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return .unreachable }
        guard answer.valid, let name = answer.user_name, !name.isEmpty else { return .invalid }
        return .valid(userName: name)
    }

    // MARK: ScrobbleProvider

    public func nowPlaying(_ track: ListenTrack) async throws {
        guard Self.isSendable(track) else { return }
        let body = try Self.body(type: "playing_now", listens: [(track, nil)], appVersion: appVersion)
        try await post(body)
    }

    /// Sends what ListenBrainz will take; returns the IDs of listens it never
    /// would (no title or artist, or a time it refuses), so they're dropped
    /// rather than sent again.
    public func submit(_ listens: [Listen]) async throws -> Set<String> {
        let latest = now().addingTimeInterval(3_000)
        var skipped: Set<String> = []
        var sendable: [(ListenTrack, Date?)] = []
        for listen in listens {
            if Self.isSendable(listen.track), listen.startedAt >= Self.earliest, listen.startedAt < latest {
                sendable.append((listen.track, listen.startedAt))
            } else {
                skipped.insert(listen.id)
            }
        }
        guard !sendable.isEmpty else { return skipped }
        let body = try Self.body(type: sendable.count == 1 ? "single" : "import", listens: sendable, appVersion: appVersion)
        try await post(body)
        return skipped
    }

    // MARK: Requests

    private func post(_ body: Data) async throws {
        var request = URLRequest(url: Self.apiURL.appendingPathComponent("1/submit-listens"))
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.userAgent(appVersion), forHTTPHeaderField: "User-Agent")
        let response: HTTPURLResponse
        do {
            (_, response) = try await http.send(request)
        } catch {
            listeningLog.log("ListenBrainz unreachable: \(error.localizedDescription, privacy: .public)")
            throw ScrobbleError.tryAgainLater(after: nil)
        }
        if let error = Self.error(for: response) {
            listeningLog.log("ListenBrainz answered \(response.statusCode, privacy: .public)")
            throw error
        }
    }

    /// Nil for success.
    static func error(for response: HTTPURLResponse) -> ScrobbleError? {
        switch response.statusCode {
        case 200..<300: return nil
        case 401, 403: return .signInAgain
        case 429:
            let wait = response.value(forHTTPHeaderField: "X-RateLimit-Reset-In").flatMap(TimeInterval.init)
            return .tryAgainLater(after: wait.map { $0 + 1 })
        case 400, 413: return .refused
        default: return .tryAgainLater(after: nil)
        }
    }

    static func userAgent(_ appVersion: String) -> String {
        "SecondChair/\(appVersion) ( https://madewithmerritt.com/?contact=1 )"
    }

    static func isSendable(_ track: ListenTrack) -> Bool {
        !clean(track.title).isEmpty && !clean(track.artist).isEmpty
    }

    /// Without the characters ListenBrainz refuses, and trimmed as it would.
    static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{0}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The request body. Only what's known is sent: a field it doesn't have
    /// is left out, never sent empty or as zero.
    static func body(type: String, listens: [(ListenTrack, Date?)], appVersion: String) throws -> Data {
        struct Document: Encodable {
            var listen_type: String
            var payload: [Item]
        }
        struct Item: Encodable {
            var listened_at: Int?
            var track_metadata: Metadata
        }
        struct Metadata: Encodable {
            var artist_name: String
            var track_name: String
            var release_name: String?
            var additional_info: Info
        }
        struct Info: Encodable {
            var duration_ms: Int?
            var submission_client = "Second Chair"
            var submission_client_version: String
            var media_player = "Music"
            var music_service: String?
            var origin_url: String?
        }
        let items = listens.map { track, startedAt in
            let album = clean(track.album)
            let milliseconds = Int((track.duration * 1000).rounded())
            // Apple Music's own songs say so; a song of the person's own
            // files is a private collection, so it doesn't.
            let catalogID = track.catalogID.flatMap { $0.allSatisfy(\.isNumber) && !$0.isEmpty ? $0 : nil }
            return Item(listened_at: startedAt.map { Int($0.timeIntervalSince1970) },
                        track_metadata: Metadata(
                            artist_name: clean(track.artist),
                            track_name: clean(track.title),
                            release_name: album.isEmpty ? nil : album,
                            additional_info: Info(
                                duration_ms: milliseconds > 0 && milliseconds <= longestMilliseconds ? milliseconds : nil,
                                submission_client_version: appVersion,
                                music_service: catalogID == nil ? nil : "music.apple.com",
                                origin_url: catalogID.map { "https://music.apple.com/song/\($0)" })))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Document(listen_type: type, payload: items))
    }
}
