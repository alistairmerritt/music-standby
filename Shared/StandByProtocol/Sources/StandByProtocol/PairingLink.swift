import Foundation

/// The link in the Mac's pairing QR code (16 December 2026). The iPhone's
/// Camera opens it, and Second Chair takes it as if the six digits had been
/// typed: the same code, the same claim, the same Allow on the Mac.
///
/// The code is in the fragment, which browsers never send to a server, so the
/// website can't log it if the app isn't installed. Nothing else is in the
/// link: no Mac name, no IDs, no tokens. A code is good for five minutes and
/// for one claim, and the relay rate-limits guesses, exactly as when typed.
///
/// Parsing is strict: anything that isn't exactly this shape is not a code.
public enum PairingLink {
    public static let host = "madewithmerritt.com"
    public static let path = "/second-chair/pair/"

    /// Six ASCII digits, as the relay issues them.
    public static func isCode(_ text: String) -> Bool {
        text.utf8.count == 6 && text.utf8.allSatisfy { (0x30...0x39).contains($0) }
    }

    /// `https://madewithmerritt.com/second-chair/pair/#code=482916`, or nil
    /// for anything but six digits.
    public static func url(for code: String) -> URL? {
        guard isCode(code) else { return nil }
        return URL(string: "https://\(host)\(path)#code=\(code)")
    }

    public enum Parsed: Equatable, Sendable {
        /// A pairing link with a well-formed code.
        case code(String)
        /// A pairing link, but its code is missing or malformed.
        case invalid
        /// Not a pairing link at all: someone else's to handle, or nobody's.
        case notPairing
    }

    public static func parse(_ url: URL) -> Parsed {
        let text = url.absoluteString
        guard text.utf8.count <= 200,
              let parts = URLComponents(string: text),
              parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), host == Self.host || host == "www." + Self.host,
              parts.path == path || parts.path == String(path.dropLast())
        else { return .notPairing }
        guard parts.port == nil, parts.user == nil, parts.password == nil, parts.query == nil,
              let fragment = parts.percentEncodedFragment, fragment.hasPrefix("code=")
        else { return .invalid }
        let code = String(fragment.dropFirst("code=".count))
        return isCode(code) ? .code(code) : .invalid
    }
}
