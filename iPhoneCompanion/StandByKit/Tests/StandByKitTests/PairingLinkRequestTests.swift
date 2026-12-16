import Foundation
import Testing
@testable import StandByKit

/// QR pairing (16 December 2026): a scanned link only ever fills in a code.
struct PairingLinkRequestTests {
    private let link = URL(string: "https://madewithmerritt.com/second-chair/pair/#code=482916")!

    private func decide(_ url: URL, paired: String? = nil, inDemo: Bool = false,
                        pairing: String? = nil, awaiting: String? = nil) -> PairingLinkRequest {
        PairingLinkRequest.decide(url, pairedMacName: paired, inDemo: inDemo, pairingCode: pairing, awaitingMacName: awaiting)
    }

    @Test func anUnpairedIPhoneClaimsTheCode() {
        #expect(decide(link) == .pair(code: "482916", leaveDemo: false))
    }

    @Test func aPairedIPhoneIsNeverRepairedByALink() {
        #expect(decide(link, paired: "Studio Mac") == .alreadyPaired(macName: "Studio Mac"))
        #expect(decide(link, paired: "Studio Mac", pairing: "482916") == .alreadyPaired(macName: "Studio Mac"))
    }

    @Test func theDemoGivesWayToARealMac() {
        #expect(decide(link, paired: "Demo Mac", inDemo: true) == .pair(code: "482916", leaveDemo: true))
    }

    @Test func aSecondScanOfTheSameCodeChangesNothing() {
        #expect(decide(link, pairing: "482916") == .ignore)
        #expect(decide(link, pairing: "482916", awaiting: "Studio Mac") == .ignore)
    }

    @Test func aDifferentCodeDoesNotReplaceAPairingInProgress() {
        #expect(decide(link, pairing: "111111", awaiting: "Studio Mac") == .alreadyPairing(macName: "Studio Mac"))
        #expect(decide(link, pairing: "111111") == .alreadyPairing(macName: nil))
    }

    @Test func badAndForeignLinks() {
        #expect(decide(URL(string: "https://madewithmerritt.com/second-chair/pair/#code=48291")!) == .invalid)
        #expect(decide(URL(string: "https://madewithmerritt.com/second-chair/pair/")!, paired: "Studio Mac") == .invalid)
        #expect(decide(URL(string: "secondchair://session/mac")!) == .ignore)
        #expect(decide(URL(string: "https://madewithmerritt.com/second-chair/guide/")!) == .ignore)
        #expect(decide(URL(string: "https://example.org/second-chair/pair/#code=482916")!) == .ignore)
    }
}
