import Foundation
import Testing
@testable import StandByProtocol

@Suite struct PairingLinkTests {
    private func parse(_ text: String) -> PairingLink.Parsed {
        guard let url = URL(string: text) else { return .notPairing }
        return PairingLink.parse(url)
    }

    @Test func theMacsLinkCarriesOnlyTheCodeInTheFragment() throws {
        let url = try #require(PairingLink.url(for: "482916"))
        #expect(url.absoluteString == "https://madewithmerritt.com/second-chair/pair/#code=482916")
        #expect(url.query == nil)
        #expect(PairingLink.parse(url) == .code("482916"))
    }

    @Test func onlySixDigitsMakeALink() {
        for code in ["", "48291", "4829160", "48291a", "４８２９１６", "482 91", "-48291", "48291\n"] {
            #expect(PairingLink.url(for: code) == nil, "\(code)")
        }
        #expect(PairingLink.url(for: "000000") != nil)
    }

    @Test func theSmallVariationsAreAccepted() {
        #expect(parse("https://madewithmerritt.com/second-chair/pair#code=482916") == .code("482916"))
        #expect(parse("https://www.madewithmerritt.com/second-chair/pair/#code=482916") == .code("482916"))
        #expect(parse("HTTPS://MadeWithMerritt.com/second-chair/pair/#code=482916") == .code("482916"))
    }

    @Test func otherLinksAreNotPairing() {
        for text in [
            "https://madewithmerritt.com/second-chair/",
            "https://madewithmerritt.com/second-chair/getting-started/",
            "https://madewithmerritt.com/second-chair/pair/extra#code=482916",
            "https://madewithmerritt.com/second-chair/pairing/#code=482916",
            "http://madewithmerritt.com/second-chair/pair/#code=482916",
            "https://madewithmerritt.com.example.org/second-chair/pair/#code=482916",
            "https://example.org/second-chair/pair/#code=482916",
            "https://evil.madewithmerritt.com/second-chair/pair/#code=482916",
            "secondchair://session/mac",
            "secondchair://pair/#code=482916",
            "file:///second-chair/pair/#code=482916",
        ] {
            #expect(parse(text) == .notPairing, "\(text)")
        }
    }

    @Test func aPairingLinkWithABadCodeIsInvalid() {
        for text in [
            "https://madewithmerritt.com/second-chair/pair/",
            "https://madewithmerritt.com/second-chair/pair/#",
            "https://madewithmerritt.com/second-chair/pair/#code=",
            "https://madewithmerritt.com/second-chair/pair/#code=48291",
            "https://madewithmerritt.com/second-chair/pair/#code=4829160",
            "https://madewithmerritt.com/second-chair/pair/#code=48291a",
            "https://madewithmerritt.com/second-chair/pair/#code=%34%38%32%39%31%36",
            "https://madewithmerritt.com/second-chair/pair/#code=482916&mac=x",
            "https://madewithmerritt.com/second-chair/pair/#Code=482916",
            "https://madewithmerritt.com/second-chair/pair/#482916",
            "https://madewithmerritt.com/second-chair/pair/?code=482916",
            "https://madewithmerritt.com/second-chair/pair/?code=482916#code=482916",
            "https://madewithmerritt.com:8443/second-chair/pair/#code=482916",
            "https://someone@madewithmerritt.com/second-chair/pair/#code=482916",
        ] {
            #expect(parse(text) == .invalid, "\(text)")
        }
    }

    @Test func aVeryLongLinkIsNotRead() {
        let padding = String(repeating: "0", count: 300)
        #expect(parse("https://madewithmerritt.com/second-chair/pair/#code=482916\(padding)") == .notPairing)
    }
}
