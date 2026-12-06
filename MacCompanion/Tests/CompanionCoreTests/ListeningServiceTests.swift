import Foundation
import ImageIO
import StandByProtocol
import Testing
import UniformTypeIdentifiers
@testable import CompanionCore

// ListenBrainz, the history and the controller (6 December 2026). Songs are
// the demo's invented ones; tokens are made up.

private let lowSun = ListenTrack(trackID: "A1", title: "Low Sun", artist: "Drift Hotel", album: "Breakwater", duration: 240, catalogID: "1000000001")
private let smallHours = ListenTrack(trackID: "B2", title: "Small Hours", artist: "Fen Lights", album: "Lit Windows", duration: 200)
private func at(_ t: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + t) }

/// Answers requests from a script, and remembers them.
final class FakeHTTP: ListeningHTTP, @unchecked Sendable {
    struct Answer {
        var status: Int
        var body: String = "{}"
        var headers: [String: String] = [:]
        var fails = false
        /// How long the answer takes.
        var waits: Duration = .zero
    }
    private let lock = NSLock()
    private var answers: [Answer]
    private(set) var requests: [URLRequest] = []
    /// Submissions that got their answer, rather than being cancelled first.
    private(set) var answeredSubmits = 0
    var fallback = Answer(status: 200, body: #"{"status":"ok"}"#)

    init(_ answers: [Answer] = []) { self.answers = answers }

    var count: Int { lock.withLock { requests.count } }
    var submits: [URLRequest] { lock.withLock { requests.filter { $0.url?.path == "/1/submit-listens" } } }

    func then(_ answer: Answer) { lock.withLock { answers.append(answer) } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let answer: Answer = lock.withLock {
            requests.append(request)
            return answers.isEmpty ? fallback : answers.removeFirst()
        }
        // Like URLSession, a cancelled request ends with an error.
        if answer.waits > .zero {
            do { try await Task.sleep(for: answer.waits) } catch { throw URLError(.cancelled) }
        }
        if request.url?.path == "/1/submit-listens" { lock.withLock { answeredSubmits += 1 } }
        if answer.fails { throw URLError(.notConnectedToInternet) }
        let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: "HTTP/2", headerFields: answer.headers)!
        return (Data(answer.body.utf8), response)
    }
}

private func json(_ request: URLRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
}

private func payload(_ request: URLRequest) -> [[String: Any]] {
    json(request)["payload"] as? [[String: Any]] ?? []
}

private let valid = FakeHTTP.Answer(status: 200, body: #"{"code":200,"message":"Token valid.","valid":true,"user_name":"fenlights"}"#)

@Suite struct ListenBrainzTests {
    @Test func aListenSaysOnlyWhatsKnown() throws {
        let body = try ListenBrainz.body(type: "single", listens: [(lowSun, at(0))], appVersion: "0.4")
        let document = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(document["listen_type"] as? String == "single")
        let item = try #require((document["payload"] as? [[String: Any]])?.first)
        #expect(item["listened_at"] as? Int == Int(at(0).timeIntervalSince1970))
        let metadata = try #require(item["track_metadata"] as? [String: Any])
        #expect(metadata["artist_name"] as? String == "Drift Hotel")
        #expect(metadata["track_name"] as? String == "Low Sun")
        #expect(metadata["release_name"] as? String == "Breakwater")
        let info = try #require(metadata["additional_info"] as? [String: Any])
        #expect(info["duration_ms"] as? Int == 240_000)
        #expect(info["music_service"] as? String == "music.apple.com")
        #expect(info["origin_url"] as? String == "https://music.apple.com/song/1000000001")
        #expect(info["submission_client"] as? String == "Second Chair")
    }

    @Test func aSongOfOnesOwnFilesIsntSaidToBeAppleMusics() throws {
        var file = smallHours
        file.duration = 0
        file.album = "  "
        let body = try ListenBrainz.body(type: "playing_now", listens: [(file, nil)], appVersion: "0.4")
        let text = String(decoding: body, as: UTF8.self)
        #expect(!text.contains("music_service"))
        #expect(!text.contains("origin_url"))
        #expect(!text.contains("duration_ms"), "never 0")
        #expect(!text.contains("release_name"), "never empty")
        #expect(!text.contains("listened_at"), "playing now has none")
    }

    @Test func listensItWouldRefuseArentSent() async throws {
        let http = FakeHTTP()
        let service = ListenBrainz(token: "made-up", http: http, appVersion: "0.4", now: { at(0) })
        let untitled = Listen(track: ListenTrack(trackID: "X", title: " ", artist: "Fen Lights", album: "", duration: 200), startedAt: at(-500), heard: 200)
        let future = Listen(track: smallHours, startedAt: at(7200), heard: 200)
        let good = Listen(track: lowSun, startedAt: at(-300), heard: 200)
        let skipped = try await service.submit([untitled, good, future])
        #expect(skipped == [untitled.id, future.id])
        #expect(payload(http.submits[0]).count == 1)
        #expect(json(http.submits[0])["listen_type"] as? String == "single")
        #expect(try await service.submit([untitled]) == [untitled.id])
        #expect(http.submits.count == 1, "nothing to send, nothing sent")
    }

    @Test func eachAnswerMeansWhatTheDocsSay() async {
        func outcome(_ answer: FakeHTTP.Answer) async -> ScrobbleError? {
            let service = ListenBrainz(token: "made-up", http: FakeHTTP([answer]), appVersion: "0.4", now: { at(0) })
            do { _ = try await service.submit([Listen(track: lowSun, startedAt: at(-300), heard: 200)]); return nil }
            catch { return error as? ScrobbleError }
        }
        #expect(await outcome(.init(status: 200)) == nil)
        #expect(await outcome(.init(status: 401)) == .signInAgain)
        #expect(await outcome(.init(status: 400)) == .refused)
        #expect(await outcome(.init(status: 429, headers: ["x-ratelimit-reset-in": "7"])) == .tryAgainLater(after: 8))
        #expect(await outcome(.init(status: 503)) == .tryAgainLater(after: nil))
        #expect(await outcome(.init(status: 200, fails: true)) == .tryAgainLater(after: nil))
    }

    @Test func theTokenGoesInTheHeaderOnly() async throws {
        let http = FakeHTTP([valid])
        #expect(await ListenBrainz.check(token: " made-up-token \n", http: http, appVersion: "0.4") == .valid(userName: "fenlights"))
        let request = try #require(http.requests.first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Token made-up-token")
        #expect(request.url?.absoluteString == "https://api.listenbrainz.org/1/validate-token")
        #expect(request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("SecondChair/0.4 ( https://") == true)
    }

    @Test func aTokenItDoesntKnowIsInvalid() async {
        let unknown = FakeHTTP.Answer(status: 200, body: #"{"code":200,"message":"Token invalid.","valid":false}"#)
        #expect(await ListenBrainz.check(token: "made-up", http: FakeHTTP([unknown]), appVersion: "0.4") == .invalid)
        #expect(await ListenBrainz.check(token: "made-up", http: FakeHTTP([.init(status: 401)]), appVersion: "0.4") == .invalid)
        #expect(await ListenBrainz.check(token: "made-up", http: FakeHTTP([.init(status: 200, fails: true)]), appVersion: "0.4") == .unreachable)
        #expect(await ListenBrainz.check(token: "made-up", http: FakeHTTP([.init(status: 502)]), appVersion: "0.4") == .unreachable)
        let http = FakeHTTP()
        #expect(await ListenBrainz.check(token: "   ", http: http, appVersion: "0.4") == .invalid)
        #expect(http.count == 0, "nothing to ask about")
    }
}

@Suite struct ListeningHistoryTests {
    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString)", isDirectory: true)
    }

    private func entry(_ track: ListenTrack, _ t: Double, artworkID: String? = nil) -> ListeningHistory.Entry {
        ListeningHistory.Entry(Listen(track: track, startedAt: at(t), heard: 200), artworkID: artworkID)
    }

    @Test func listensAreKeptInOrderAndForTheirTime() async throws {
        let url = folder()
        defer { try? FileManager.default.removeItem(at: url) }
        let history = ListeningHistory(folder: url)
        try await history.append(entry(lowSun, 0), artwork: nil)
        try await history.append(entry(smallHours, 40 * 86_400), artwork: nil)
        #expect(await history.load(now: at(41 * 86_400), retention: .forever).map(\.title) == ["Low Sun", "Small Hours"])
        #expect(await history.load(now: at(41 * 86_400), retention: .month).map(\.title) == ["Small Hours"])
        #expect(await history.load(now: at(41 * 86_400), retention: .forever).map(\.title) == ["Small Hours"], "dropped for good")
    }

    @Test func aLineCutShortIsSkipped() async throws {
        let url = folder()
        defer { try? FileManager.default.removeItem(at: url) }
        let history = ListeningHistory(folder: url)
        try await history.append(entry(lowSun, 0), artwork: nil)
        let handle = try FileHandle(forWritingTo: url.appendingPathComponent("history.jsonl"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"id":"half"#.utf8))
        try handle.close()
        try await history.append(entry(smallHours, 60), artwork: nil)
        #expect(await history.load(now: at(100), retention: .year).map(\.title) == ["Low Sun", "Small Hours"])
    }

    @Test func aLineItCantReadIsKept() async throws {
        let url = folder()
        defer { try? FileManager.default.removeItem(at: url) }
        let history = ListeningHistory(folder: url)
        try await history.append(entry(lowSun, 0), artwork: nil)
        // Written by a later version, say, then read by this one.
        let file = url.appendingPathComponent("history.jsonl")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"later":true}"#.utf8 + [0x0A]))
        try handle.close()
        try await history.append(entry(smallHours, 40 * 86_400), artwork: nil)
        #expect(await history.load(now: at(40 * 86_400 + 100), retention: .month).map(\.title) == ["Small Hours"])
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(!text.contains("Low Sun"), "past its time: gone")
        #expect(text.contains(#"{"later":true}"#), "can't be read: kept")
    }

    @Test func coversAreSmallAndGoWithTheirListens() async throws {
        let url = folder()
        defer { try? FileManager.default.removeItem(at: url) }
        let history = ListeningHistory(folder: url)
        let art = try #require(Self.png(side: 600))
        try await history.append(entry(lowSun, 0, artworkID: "art1"), artwork: art)
        let cover = try #require(history.coverURL(for: "art1"))
        let source = try #require(CGImageSourceCreateWithURL(cover as CFURL, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        #expect((properties?[kCGImagePropertyPixelWidth] as? Int ?? 0) <= ListeningHistory.coverPixels)
        _ = await history.load(now: at(40 * 86_400), retention: .month)
        #expect(history.coverURL(for: "art1") == nil, "its only listen has gone")
        try await history.erase()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    static func png(side: Int) -> Data? {
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

@Suite struct ListeningJournalTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func entry(_ track: ListenTrack, _ t: Double) -> ListeningHistory.Entry {
        ListeningHistory.Entry(Listen(track: track, startedAt: at(t), heard: 120), artworkID: nil)
    }

    @Test func newestFirstADayEachAndRepeatsShownOnce() {
        // at(0) is 15 January 2027, 08:00 UTC.
        let entries = [entry(lowSun, -86_400), entry(lowSun, 0), entry(lowSun, 300), entry(smallHours, 600), entry(lowSun, 900)]
        let days = ListeningJournal.days(entries, calendar: calendar)
        #expect(days.count == 2)
        #expect(days[0].rows.map(\.entry.title) == ["Low Sun", "Small Hours", "Low Sun"])
        #expect(days[0].rows.map(\.plays) == [1, 1, 2], "in a row: once, at its latest play")
        #expect(days[0].rows[2].entry.startedAt == at(300))
        #expect(days[1].rows.map(\.plays) == [1], "another day isn't the same run")
    }

    @Test func searchMatchesTitleArtistOrAlbumIgnoringCaseAndAccents() {
        let accented = ListenTrack(trackID: "C3", title: "Departures Café", artist: "Polly Atlas", album: "Concourse", duration: 200)
        let entries = [entry(lowSun, 0), entry(smallHours, 300), entry(accented, 600)]
        #expect(ListeningJournal.days(entries, matching: "WINDOWS", calendar: calendar).flatMap(\.rows).map(\.entry.title) == ["Small Hours"])
        #expect(ListeningJournal.days(entries, matching: "cafe", calendar: calendar).flatMap(\.rows).map(\.entry.title) == ["Departures Café"])
        #expect(ListeningJournal.days(entries, matching: "  ", calendar: calendar).flatMap(\.rows).count == 3)
        #expect(ListeningJournal.days(entries, matching: "breakwater hotel", calendar: calendar).isEmpty)
    }

    @Test func onlyAppleMusicSongsOpenInMusic() {
        #expect(ListeningJournal.appleMusicURL(for: entry(lowSun, 0), region: "GB")?.absoluteString
                == "music://music.apple.com/gb/song/1000000001")
        #expect(ListeningJournal.appleMusicURL(for: entry(smallHours, 0)) == nil, "one's own file")
        let odd = ListenTrack(trackID: "D4", title: "Ticket Hall", artist: "Polly Atlas", album: "Concourse", duration: 200, catalogID: "l.abc")
        #expect(ListeningJournal.appleMusicURL(for: entry(odd, 0)) == nil, "only a catalogue ID")
    }
}

@MainActor
@Suite(.serialized) struct ListeningControllerTests {
    final class Clock: @unchecked Sendable {
        var t: Double = 0
        var date: Date { at(t) }
    }

    struct Setup {
        let folder: URL
        let defaults: UserDefaults
        let tokens = MemoryListeningTokenStore()
        let http: FakeHTTP
        let clock = Clock()

        init(http: FakeHTTP = FakeHTTP()) {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent("listening-\(UUID().uuidString)", isDirectory: true)
            defaults = UserDefaults(suiteName: "listening-tests-\(UUID().uuidString)")!
            self.http = http
        }

        @MainActor func controller() -> ListeningController {
            let clock = clock
            return ListeningController(folder: folder, tokens: tokens, http: http, defaults: defaults, appVersion: "0.4", now: { clock.date })
        }

        var files: [String] {
            (FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String]) ?? []
        }
    }

    private func snapshot(_ track: ListenTrack?, _ position: Double, _ state: PlaybackState = .playing, at t: Double) -> MusicSnapshot {
        MusicSnapshot(state: state, position: position, capturedAt: at(t),
                      track: track.map { MusicTrack(title: $0.title, artist: $0.artist, album: $0.album, albumArtist: "", duration: $0.duration, persistentID: $0.trackID) })
    }

    /// Plays from `from` to `to` seconds into the song, a read every 2 s, starting at `start`.
    private func play(_ c: ListeningController, _ setup: Setup, _ track: ListenTrack, from: Double = 0, to: Double, start: Double) {
        var position = from
        while position <= to {
            setup.clock.t = start + position - from
            c.observe(snapshot(track, position, at: setup.clock.t), catalogID: track.catalogID, artwork: nil)
            position += 2
        }
    }

    @Test func withEverythingOffNothingIsKeptOrSent() async {
        let setup = Setup()
        let c = setup.controller()
        #expect(!c.isActive)
        for i in 0..<500 { play(c, setup, i.isMultiple(of: 2) ? lowSun : smallHours, to: 130, start: Double(i) * 200) }
        await c.settle()
        #expect(setup.files.isEmpty)
        #expect(setup.http.count == 0)
        #expect(c.service == .off)
    }

    @Test func theHistoryAloneSendsNothing() async {
        let setup = Setup()
        let c = setup.controller()
        c.setHistory(true)
        play(c, setup, lowSun, to: 130, start: 0)
        play(c, setup, smallHours, to: 30, start: 200)
        await c.settle()
        #expect(await c.loadHistory().map(\.title) == ["Low Sun"], "only what was heard enough")
        #expect(setup.http.count == 0)
    }

    @Test func turningTheHistoryOffDeletesIt() async {
        let setup = Setup()
        let c = setup.controller()
        c.setHistory(true)
        play(c, setup, lowSun, to: 130, start: 0)
        await c.settle()
        c.setHistory(false)
        await c.settle()
        #expect(setup.files.isEmpty, "the history and the play in progress")
        c.setHistory(true)
        #expect(await c.loadHistory().isEmpty)
    }

    @Test func oldListensGoEvenIfTheHistoryIsNeverOpened() async throws {
        let setup = Setup()
        let c = setup.controller()
        c.setHistory(true)
        c.setRetention(.month)
        play(c, setup, lowSun, to: 130, start: 0)
        await c.settle()
        play(c, setup, smallHours, to: 110, start: 40 * 86_400)
        await c.settle()
        let file = setup.folder.appendingPathComponent("History/history.jsonl")
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 1, "the month-old listen went on the next day's song")
        #expect(lines.first?.contains("Small Hours") == true)
    }

    @Test func aRelaunchDropsWhatsPastItsTime() async throws {
        let setup = Setup()
        let c = setup.controller()
        c.setHistory(true)
        c.setRetention(.month)
        play(c, setup, lowSun, to: 130, start: 0)
        await c.settle()
        setup.clock.t = 40 * 86_400
        let relaunched = setup.controller()
        await relaunched.settle()
        let file = setup.folder.appendingPathComponent("History/history.jsonl")
        #expect((try? String(contentsOf: file, encoding: .utf8))?.isEmpty ?? true)
    }

    @Test func aHistoryTurnedOffJustBeforeQuittingIsGoneAtLaunch() async throws {
        let setup = Setup()
        let c = setup.controller()
        c.setHistory(true)
        play(c, setup, lowSun, to: 130, start: 0)
        await c.settle()
        c.setHistory(false)
        // As if the app quit before the deletion ran.
        let history = setup.folder.appendingPathComponent("History", isDirectory: true)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        try Data("{}\n".utf8).write(to: history.appendingPathComponent("history.jsonl"))
        _ = setup.controller()
        #expect(!FileManager.default.fileExists(atPath: history.path))
    }

    @Test func savedSettingsMissingAFieldKeepTheRest() {
        let setup = Setup()
        setup.defaults.set(Data(#"{"historyOn":true,"listenBrainzUser":"fenlights","retention":"someday"}"#.utf8),
                           forKey: "listening.settings")
        let c = setup.controller()
        #expect(c.settings.historyOn)
        #expect(c.settings.listenBrainzUser == "fenlights")
        #expect(c.settings.retention == .year, "one it can't read is its default")
        #expect(!c.settings.sendsNowPlaying)
    }

    @Test func aConnectedServiceGetsEachListenOnce() async {
        let setup = Setup(http: FakeHTTP([valid]))
        let c = setup.controller()
        #expect(await c.connect(token: "made-up") == .connected)
        #expect(setup.tokens.load() == "made-up")
        #expect(c.settings.listenBrainzUser == "fenlights")
        play(c, setup, lowSun, to: 200, start: 0)
        await c.settle()
        #expect(setup.http.submits.count == 1)
        #expect(c.service == .upToDate)
        // Relaunched mid-song: the same play isn't counted again.
        c.saveNow()
        let again = setup.controller()
        play(again, setup, lowSun, from: 202, to: 238, start: 300)
        await again.settle()
        #expect(setup.http.submits.count == 1)
    }

    @Test func offlineListensWaitAndGoTogether() async {
        let setup = Setup(http: FakeHTTP([valid]))
        let c = setup.controller()
        _ = await c.connect(token: "made-up")
        setup.http.then(.init(status: 200, fails: true))
        play(c, setup, lowSun, to: 130, start: 0)
        await c.settle()
        guard case .waiting(1, _) = c.service else { Issue.record("expected one waiting, got \(c.service)"); return }
        // Later, back online: the next listen takes the first with it.
        setup.clock.t = 4000
        play(c, setup, smallHours, to: 110, start: 4000)
        await c.settle()
        #expect(c.service == .upToDate)
        let last = setup.http.submits.last.map(payload) ?? []
        #expect(last.count == 2)
        #expect(json(setup.http.submits.last!)["listen_type"] as? String == "import")
    }

    @Test func aTokenThatStopsWorkingKeepsTheQueue() async {
        let setup = Setup(http: FakeHTTP([valid, .init(status: 401)]))
        let c = setup.controller()
        _ = await c.connect(token: "made-up")
        play(c, setup, lowSun, to: 130, start: 0)
        await c.settle()
        #expect(c.service == .needsToken)
        play(c, setup, smallHours, to: 110, start: 300)
        await c.settle()
        #expect(setup.http.submits.count == 1, "nothing more is sent until a new token")
        #expect(c.waiting == 2, "Settings says what would be lost")
        setup.http.then(valid)
        #expect(await c.connect(token: "made-up-2") == .connected)
        await c.settle()
        #expect(payload(setup.http.submits.last!).count == 2, "both kept and sent")
    }

    @Test func aTokenMissingAtLaunchKeepsListensForTheAccount() async {
        let setup = Setup(http: FakeHTTP([valid]))
        let first = setup.controller()
        _ = await first.connect(token: "made-up")
        await first.settle()
        setup.tokens.delete()
        let c = setup.controller()
        #expect(c.service == .needsToken)
        play(c, setup, lowSun, to: 130, start: 0)
        await c.settle()
        #expect(setup.http.submits.isEmpty)
        setup.http.then(valid)
        #expect(await c.connect(token: "made-up-2") == .connected)
        await c.settle()
        #expect(payload(setup.http.submits.last!).count == 1, "sent once the token is back")
    }

    @Test func anotherAccountDoesntGetWhatWaited() async {
        let setup = Setup(http: FakeHTTP([valid, .init(status: 401)]))
        let c = setup.controller()
        _ = await c.connect(token: "made-up")
        play(c, setup, lowSun, to: 130, start: 0)
        await c.settle()
        #expect(c.service == .needsToken)
        setup.http.then(.init(status: 200, body: #"{"valid":true,"user_name":"pollyatlas"}"#))
        #expect(await c.connect(token: "made-up-2") == .connected)
        await c.settle()
        #expect(setup.http.submits.count == 1, "only the refused try; nothing goes to the new account")
        #expect(c.service == .upToDate)
    }

    @Test func disconnectingForgetsTheTokenAndWhatWaits() async {
        let setup = Setup(http: FakeHTTP([valid, .init(status: 503)]))
        let c = setup.controller()
        _ = await c.connect(token: "made-up")
        play(c, setup, lowSun, to: 130, start: 0)
        await c.settle()
        await c.disconnect()
        #expect(setup.tokens.load() == nil)
        #expect(c.settings.listenBrainzUser == nil)
        #expect(c.service == .off)
        #expect(setup.files.isEmpty, "nothing else was on")
        let before = setup.http.count
        play(c, setup, smallHours, to: 110, start: 300)
        await c.settle()
        #expect(setup.http.count == before)
    }

    @Test func aWrongTokenConnectsNothing() async {
        let setup = Setup(http: FakeHTTP([.init(status: 200, body: #"{"valid":false}"#)]))
        let c = setup.controller()
        #expect(await c.connect(token: "made-up") == .invalid)
        #expect(setup.tokens.load() == nil)
        #expect(!c.isActive)
    }

    @Test func nowPlayingOnlyWhenAskedAndNotForEveryResume() async {
        let setup = Setup(http: FakeHTTP([valid]))
        let c = setup.controller()
        _ = await c.connect(token: "made-up")
        play(c, setup, lowSun, to: 10, start: 0)
        await c.settle()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(setup.http.submits.isEmpty, "off by default")
        c.setSendsNowPlaying(true)
        play(c, setup, smallHours, to: 10, start: 100)
        c.observe(snapshot(smallHours, 10, .paused, at: 120), catalogID: nil, artwork: nil)
        play(c, setup, smallHours, from: 10, to: 20, start: 130)
        try? await Task.sleep(for: .milliseconds(100))
        let nowPlaying = setup.http.submits.filter { json($0)["listen_type"] as? String == "playing_now" }
        #expect(nowPlaying.count == 1)
    }

    @Test func aListenCountedJustBeforeQuittingIsKept() async {
        let setup = Setup(http: FakeHTTP([valid]))
        let c = setup.controller()
        _ = await c.connect(token: "made-up")
        await c.settle()
        play(c, setup, lowSun, to: 130, start: 0)
        // Quit at once: nothing queued has run.
        c.saveNow()
        #expect(c.waiting == 1)
        let saved = ListeningFile(url: setup.folder.appendingPathComponent("listening.json")).load()
        #expect(saved?.play?.counted == true)
        #expect(saved?.ledger.pending.map(\.track.title) == ["Low Sun"], "saved with the play that counted it")
        await c.settle()
        #expect(setup.http.submits.count == 1, "and sent once")
    }

    @Test func nothingIsWrittenWhilePaused() async throws {
        let setup = Setup()
        let c = setup.controller()
        c.setHistory(true)
        play(c, setup, lowSun, to: 20, start: 0)
        c.observe(snapshot(lowSun, 20, .paused, at: 22), catalogID: nil, artwork: nil)
        await c.settle()
        let url = setup.folder.appendingPathComponent("listening.json")
        try FileManager.default.removeItem(at: url)
        for t in stride(from: 24.0, through: 624, by: 2) {
            setup.clock.t = t
            c.observe(snapshot(lowSun, 20, .paused, at: t), catalogID: nil, artwork: nil)
        }
        await c.settle()
        #expect(!FileManager.default.fileExists(atPath: url.path), "ten minutes paused: no write")
        play(c, setup, lowSun, from: 20, to: 100, start: 626)
        await c.settle()
        #expect(FileManager.default.fileExists(atPath: url.path), "playing: kept")
    }

    @Test func aSlowSendHoldsUpNothingElse() async {
        let slow = FakeHTTP.Answer(status: 200, body: #"{"status":"ok"}"#, waits: .seconds(2))
        let setup = Setup(http: FakeHTTP([valid, slow]))
        let c = setup.controller()
        _ = await c.connect(token: "made-up")
        c.setHistory(true)
        let kept = setup.folder.appendingPathComponent("History", isDirectory: true).path
        play(c, setup, lowSun, to: 130, start: 0)
        #expect(await until { setup.http.submits.count == 1 }, "its send has started")
        #expect(await until { FileManager.default.fileExists(atPath: kept) }, "and it's in the history")
        c.setHistory(false)
        #expect(await until { !FileManager.default.fileExists(atPath: kept) }, "deleted without waiting for the send")
        let started = Date()
        await c.disconnect()
        #expect(Date().timeIntervalSince(started) < 1, "Disconnect doesn't wait for it either")
        #expect(setup.tokens.load() == nil)
        await c.settle()
        #expect(setup.http.submits.count == 1)
        #expect(setup.http.answeredSubmits == 0, "the send under way was cancelled")
        #expect(c.service == .off, "a send ending late changes nothing")
    }

    @Test func aSendUnderWayShowsAsSending() async {
        // Settings says "Sending…", and Disconnect's warning depends on it
        // (review, 6 December 2026).
        let slow = FakeHTTP.Answer(status: 200, body: #"{"status":"ok"}"#, waits: .seconds(1))
        let setup = Setup(http: FakeHTTP([valid, slow]))
        let c = setup.controller()
        _ = await c.connect(token: "made-up")
        #expect(c.service == .upToDate)
        play(c, setup, lowSun, to: 130, start: 0)
        #expect(await until { setup.http.submits.count == 1 }, "its send has started")
        #expect(c.service == .sending)
        #expect(await until({ c.service == .upToDate }, within: 3), "and once it's answered")
        #expect(c.waiting == 0)
    }

    @Test func aRetryWaitingItsTimeIsntSending() async {
        let setup = Setup(http: FakeHTTP([valid, .init(status: 503)]))
        let c = setup.controller()
        _ = await c.connect(token: "made-up")
        play(c, setup, lowSun, to: 130, start: 0)
        #expect(await until { if case .waiting(1, _?) = c.service { true } else { false } })
        // Counted at 162 s, before the retry at 180 s.
        let short = ListenTrack(trackID: "C3", title: "Paper Boats", artist: "Fen Lights", album: "Lit Windows", duration: 62)
        play(c, setup, short, to: 40, start: 130)
        await c.settle()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(setup.http.submits.count == 1, "nothing sent before its time")
        if case .waiting(2, _?) = c.service {} else { Issue.record("still waiting, not sending: \(c.service)") }
    }

    @Test func disconnectingTurnsOffWhatsPlayingNow() async {
        let setup = Setup(http: FakeHTTP([valid, valid]))
        let c = setup.controller()
        _ = await c.connect(token: "made-up")
        c.setSendsNowPlaying(true)
        await c.disconnect()
        #expect(!c.settings.sendsNowPlaying, "it was asked for that account")
        #expect(!setup.controller().settings.sendsNowPlaying, "and saved")
        _ = await c.connect(token: "another")
        play(c, setup, smallHours, to: 10, start: 100)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!setup.http.submits.contains { json($0)["listen_type"] as? String == "playing_now" },
                "another account starts with it off")
    }

    @Test func quittingWaitsForTheHistoryButNotTheNetwork() async {
        let slow = FakeHTTP.Answer(status: 200, body: #"{"status":"ok"}"#, waits: .seconds(2))
        let setup = Setup(http: FakeHTTP([valid, slow]))
        let c = setup.controller()
        _ = await c.connect(token: "made-up")
        c.setHistory(true)
        play(c, setup, lowSun, to: 130, start: 0)
        let started = Date()
        await c.finish()
        #expect(Date().timeIntervalSince(started) < 1)
        let file = setup.folder.appendingPathComponent("History/history.jsonl")
        #expect(FileManager.default.fileExists(atPath: file.path), "the song just counted has its row")
        await c.settle()
    }

    @Test func clearingTheHistoryClearsASongCountedJustBefore() async {
        let setup = Setup()
        let c = setup.controller()
        c.setHistory(true)
        play(c, setup, lowSun, to: 130, start: 0)
        await c.clearHistory()
        await c.settle()
        #expect(await c.loadHistory().isEmpty)
    }

    /// Real time, for what runs apart: true once `condition` holds.
    private func until(_ condition: () -> Bool, within seconds: Double = 1) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// A long day: thousands of songs, most skipped, with the history on.
    @Test func aLongDayStaysSmall() async throws {
        let setup = Setup()
        let c = setup.controller()
        c.setHistory(true)
        var t: Double = 0
        for i in 0..<3000 {
            let track = ListenTrack(trackID: "T\(i % 400)", title: "Low Sun \(i % 400)", artist: "Drift Hotel", album: "Breakwater", duration: 200)
            // Every tenth heard enough; the rest skipped after 6 s.
            play(c, setup, track, to: i.isMultiple(of: 10) ? 104 : 6, start: t)
            t += i.isMultiple(of: 10) ? 106 : 8
        }
        await c.settle()
        let history = await c.loadHistory()
        #expect(history.count == 300)
        let queueFile = try FileManager.default.attributesOfItem(atPath: setup.folder.appendingPathComponent("listening.json").path)
        #expect((queueFile[.size] as? Int ?? .max) < 64_000, "no service: the queue file holds only what's needed for repeats")
    }
}
