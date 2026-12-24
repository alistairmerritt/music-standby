import Foundation
import Network
import Testing
@testable import StandByKit

@Suite struct HTTPResponseReaderTests {
    private func read(_ text: String, by size: Int = .max, maxBytes: Int? = nil) throws -> HTTPResponseReader {
        var reader = HTTPResponseReader(maxBytes: maxBytes)
        var rest = Data(text.utf8)
        while !rest.isEmpty { try reader.take(rest.prefix(size)); rest = Data(rest.dropFirst(size)) }
        return reader
    }

    @Test(arguments: [1, 2, 7, 4096]) func aResponseReadsTheSameHoweverItArrives(size: Int) throws {
        let reader = try read("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nX-Thing:  a b \r\n\r\nhello", by: size)
        #expect(reader.isComplete && reader.leavesConnectionOpen)
        #expect(reader.status == 200 && reader.body == Data("hello".utf8))
        #expect(reader.headers["x-thing"] == "a b")
    }

    @Test(arguments: [1, 3, 4096]) func aChunkedResponseIsPutTogether(size: Int) throws {
        let reader = try read("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5;x=1\r\nhello\r\n6\r\n world\r\n0\r\nT: 1\r\n\r\n", by: size)
        #expect(reader.isComplete && reader.leavesConnectionOpen)
        #expect(reader.body == Data("hello world".utf8))
    }

    @Test func noContentIsCompleteAtOnce() throws {
        let reader = try read("HTTP/1.1 204 No Content\r\n\r\n")
        #expect(reader.isComplete)
    }

    @Test func anInterimAnswerIsPassedOver() throws {
        let reader = try read("HTTP/1.1 103 Early Hints\r\nLink: x\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")
        #expect(reader.isComplete && reader.status == 200 && reader.headers["link"] == nil)
    }

    @Test func aCutOffResponseIsNotTakenForAWholeOne() throws {
        var short = try read("HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nhello")
        #expect(!short.isComplete)
        #expect(throws: HTTPResponseReader.Failure.malformed) { try short.end() }
        var chunked = try read("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n")
        #expect(throws: HTTPResponseReader.Failure.malformed) { try chunked.end() }
    }

    @Test func withoutALengthItEndsWithTheConnection() throws {
        var reader = try read("HTTP/1.1 200 OK\r\n\r\nhello")
        #expect(!reader.isComplete)
        try reader.end()
        #expect(reader.body == Data("hello".utf8) && !reader.leavesConnectionOpen)
    }

    @Test(arguments: ["Connection: close\r\nContent-Length: 0\r\n\r\n", "Content-Length: 0\r\n\r\nHTTP/1.1 200 OK\r\n"])
    func aConnectionThatClosesOrHasBytesLeftOverIsNotUsedAgain(rest: String) throws {
        let reader = try read("HTTP/1.1 200 OK\r\n" + rest)
        #expect(!reader.leavesConnectionOpen)
    }

    @Test(arguments: ["SSH-2.0-x\r\n\r\n", "HTTP/1.1 abc\r\n\r\n", "HTTP/1.1 101 Switching\r\n\r\n",
                      "HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\n", "HTTP/1.1 200 OK\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\n",
                      "HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip, chunked\r\n\r\n", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n",
                      "HTTP/1.1 200 OK\r\nno colon\r\n\r\n"])
    func nonsenseIsRefused(text: String) {
        #expect(throws: HTTPResponseReader.Failure.malformed) { try read(text) }
    }

    @Test func nothingGrowsWithoutLimit() {
        #expect(throws: HTTPResponseReader.Failure.malformed) { try read("HTTP/1.1 200 OK\r\nX: " + String(repeating: "a", count: 40_000)) }
        #expect(throws: HTTPResponseReader.Failure.tooLong) { try read("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n7fffffffffffffff\r\n", maxBytes: 10) }
        #expect(throws: HTTPResponseReader.Failure.tooLong) { try read("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n6\r\nabcdef\r\n6\r\n", maxBytes: 10) }
    }
}

@Suite(.serialized) struct DirectHTTPTests {
    private func request(_ port: UInt16, _ path: String = "/a", method: String = "GET", timeout: TimeInterval = 5) -> URLRequest {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!, timeoutInterval: timeout)
        request.httpMethod = method
        return request
    }

    private let ok = Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8)

    @Test func aBurstSharesAConnectionAndTheNextOneDoesNot() async throws {
        let server = try LoopbackServer(keepsOpen: true) { [ok] _ in ok }
        let port = try await server.start(); defer { server.stop() }
        let http = DirectHTTP(window: 0.3)
        for _ in 0..<3 {
            let body = try await http.send(request(port), maxBytes: nil).0
            #expect(body == Data("ok".utf8))
        }
        #expect(server.connections == 1)
        try await Task.sleep(for: .milliseconds(600))
        _ = try await http.send(request(port), maxBytes: nil)
        #expect(server.connections == 2)
    }

    @Test func requestsAtOnceEachGetTheirOwnAnswer() async throws {
        let server = try LoopbackServer(keepsOpen: true) { head in
            let path = head.split(separator: " ")[1]
            return Data("HTTP/1.1 200 OK\r\nContent-Length: \(path.utf8.count)\r\n\r\n\(path)".utf8)
        }
        let port = try await server.start(); defer { server.stop() }
        let http = DirectHTTP()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<12 {
                group.addTask {
                    let body = try await http.send(request(port, "/n\(i)"), maxBytes: nil).0
                    #expect(body == Data("/n\(i)".utf8))
                }
            }
            try await group.waitForAll()
        }
    }

    @Test func aConnectionTheRelayClosedIsReplacedForARequestThatCanBeRepeated() async throws {
        let server = try LoopbackServer { _ in Data("HTTP/1.1 200 OK\r\nX-Protocol-Version: 1\r\nContent-Length: 2\r\n\r\n{}".utf8) }
        let port = try await server.start(); defer { server.stop() }
        let client = RelayClient(configuration: RelayConfiguration(baseURL: URL(string: "http://127.0.0.1:\(port)")!)!, http: DirectHTTP(), token: { "t" })
        // The server says nothing of closing, and closes: the next request finds a dead connection.
        for _ in 0..<4 { try await client.registerStartToken("ab") }
        #expect(server.requests.count >= 4)
    }

    @Test func cancellingEndsItAtOnce() async throws {
        let server = try LoopbackServer { _ in nil }
        let port = try await server.start(); defer { server.stop() }
        let started = Date()
        let task = Task { try await DirectHTTP().send(request(port), maxBytes: nil) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Date().timeIntervalSince(started) < 2)
    }

    @Test func silenceTimesOut() async throws {
        let server = try LoopbackServer { _ in nil }
        let port = try await server.start(); defer { server.stop() }
        await #expect(throws: URLError(.timedOut)) { try await DirectHTTP().send(request(port, timeout: 0.3), maxBytes: nil) }
    }

    @Test func aResponseCutShortIsAnError() async throws {
        let server = try LoopbackServer { _ in Data("HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\nhalf".utf8) }
        let port = try await server.start(); defer { server.stop() }
        await #expect(throws: URLError.self) { try await DirectHTTP().send(request(port), maxBytes: nil) }
    }

    @Test func theRequestIsWrittenAsHTTPExpects() throws {
        var request = URLRequest(url: URL(string: "https://relay.example/v1/a%20b?s=1%2F2")!)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        let target = try #require(DirectHTTP.Target(request.url!))
        #expect(target.secure && target.port == 443)
        let text = String(decoding: try DirectHTTP.message(for: request, target: target), as: UTF8.self)
        #expect(text.hasPrefix("POST /v1/a%20b?s=1%2F2 HTTP/1.1\r\nHost: relay.example\r\n"))
        #expect(text.contains("\r\nAuthorization: Bearer t\r\n") && text.contains("\r\nContent-Length: 2\r\n"))
        #expect(text.hasSuffix("\r\n\r\n{}"))
    }

    @Test func aLineBreakInAHeaderSendsNothing() throws {
        var request = URLRequest(url: URL(string: "https://relay.example/")!)
        request.setValue("a\r\nX-Evil: 1", forHTTPHeaderField: "X-Thing")
        let target = try #require(DirectHTTP.Target(request.url!))
        let sent = try? DirectHTTP.message(for: request, target: target)
        #expect(sent.map { !String(decoding: $0, as: UTF8.self).contains("\r\nX-Evil") } ?? true)
    }

    @Test(arguments: ["http://relay.example/", "ftp://relay.example/", "file:///etc/hosts"])
    func onlyHTTPSLeavesThisDevice(url: String) {
        #expect(DirectHTTP.Target(URL(string: url)!) == nil)
    }
}
