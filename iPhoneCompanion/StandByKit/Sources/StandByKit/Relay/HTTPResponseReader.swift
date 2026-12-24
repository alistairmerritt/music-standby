import Foundation

/// Reads one HTTP/1.1 response as its bytes arrive. No network: `DirectHTTP`
/// feeds it.
struct HTTPResponseReader {
    enum Failure: Error { case malformed, tooLong }

    static let headLimit = 16 * 1024
    /// Nothing the relay sends comes near this; a stop for a caller without its own.
    static let bodyLimit = 8 * 1024 * 1024

    private enum Part { case head, body(left: Int), untilClose, chunkSize, chunk(left: Int), chunkEnd, trailer, done }

    private let maxBytes: Int
    private var part = Part.head
    private var pending = Data()
    private var closes = false
    private(set) var status = 0
    private(set) var headers: [String: String] = [:]
    private(set) var body = Data()

    init(maxBytes: Int? = nil) { self.maxBytes = maxBytes ?? Self.bodyLimit }

    var isComplete: Bool { if case .done = part { true } else { false } }
    var hasStarted: Bool { status != 0 || !pending.isEmpty }
    /// The connection can take another request: the response said where it ended, and nothing follows it.
    var leavesConnectionOpen: Bool { isComplete && !closes && pending.isEmpty }

    mutating func take(_ data: Data) throws {
        pending.append(data)
        while try step() {}
    }

    /// The other side closed. Only a response without a length ends that way.
    mutating func end() throws {
        if case .untilClose = part { part = .done; closes = true }
        guard isComplete else { throw Failure.malformed }
    }

    /// One part further; false when more bytes are needed.
    private mutating func step() throws -> Bool {
        switch part {
        case .head:
            guard let line = pending.range(of: Data("\r\n\r\n".utf8)) else {
                guard pending.count <= Self.headLimit else { throw Failure.malformed }
                return false
            }
            guard pending.distance(from: pending.startIndex, to: line.lowerBound) <= Self.headLimit else { throw Failure.malformed }
            let head = Data(pending[..<line.lowerBound])
            pending = Data(pending[line.upperBound...])
            try readHead(head)
            return true
        case .body(let left):
            guard left > 0 else { part = .done; return false }
            guard let count = try moveToBody(atMost: left) else { return false }
            part = .body(left: left - count)
            return true
        case .untilClose:
            return try moveToBody(atMost: .max) != nil
        case .chunkSize:
            guard let line = try nextLine() else { return false }
            let digits = line.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
            guard !digits.isEmpty, digits.allSatisfy(\.isHexDigit), let size = Int(digits, radix: 16) else { throw Failure.malformed }
            guard size <= maxBytes - body.count else { throw Failure.tooLong }
            part = size == 0 ? .trailer : .chunk(left: size)
            return true
        case .chunk(let left):
            guard let count = try moveToBody(atMost: left) else { return false }
            part = left == count ? .chunkEnd : .chunk(left: left - count)
            return true
        case .chunkEnd:
            guard let line = try nextLine() else { return false }
            guard line.isEmpty else { throw Failure.malformed }
            part = .chunkSize
            return true
        case .trailer:
            guard let line = try nextLine() else { return false }
            if line.isEmpty { part = .done }
            return true
        case .done:
            return false
        }
    }

    private mutating func moveToBody(atMost limit: Int) throws -> Int? {
        guard !pending.isEmpty else { return nil }
        let count = min(limit, pending.count)
        guard count <= maxBytes - body.count else { throw Failure.tooLong }
        body.append(pending.prefix(count))
        pending = count == pending.count ? Data() : Data(pending.dropFirst(count))
        return count
    }

    private mutating func nextLine() throws -> String? {
        guard let end = pending.range(of: Data("\r\n".utf8)) else {
            guard pending.count <= Self.headLimit else { throw Failure.malformed }
            return nil
        }
        let line = String(decoding: pending[..<end.lowerBound], as: UTF8.self)
        pending = Data(pending[end.upperBound...])
        return line
    }

    private mutating func readHead(_ data: Data) throws {
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard first.count >= 2, first[0].hasPrefix("HTTP/1."), first[1].count == 3, let code = Int(first[1]), code >= 100 else { throw Failure.malformed }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon > line.startIndex else { throw Failure.malformed }
            let name = line[..<colon].lowercased(), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // Two lengths that disagree: no telling where the response ends.
            if name == "content-length", let before = fields[name], before != value { throw Failure.malformed }
            fields[name] = name == "content-length" ? value : fields[name].map { "\($0), \(value)" } ?? value
        }
        // An interim answer; the real one follows. An upgrade was never asked for.
        guard code >= 200 else {
            guard code != 101 else { throw Failure.malformed }
            return
        }
        status = code
        headers = fields
        closes = fields["connection"]?.lowercased().contains("close") == true || first[0] == "HTTP/1.0"
        if code == 204 || code == 304 {
            part = .done
        } else if let encoding = fields["transfer-encoding"] {
            guard encoding.lowercased() == "chunked" else { throw Failure.malformed }
            part = .chunkSize
        } else if let length = fields["content-length"] {
            guard !length.isEmpty, length.allSatisfy(\.isASCII), length.allSatisfy(\.isNumber), let count = Int(length) else { throw Failure.malformed }
            guard count <= maxBytes else { throw Failure.tooLong }
            body.reserveCapacity(count)
            part = .body(left: count)
        } else {
            part = .untilClose
        }
    }
}
