import Testing
@testable import StandByKit

/// "Update Second Chair on your Mac" (16 December 2026).
@Suite struct MacCompatibilityTests {
    @Test func versionsCompareNumberByNumber() throws {
        #expect(try #require(AppVersion("0.5.10")) > #require(AppVersion("0.5.9")))
        #expect(try #require(AppVersion("0.6")) > #require(AppVersion("0.5.99")))
        #expect(try #require(AppVersion("0.5")) == #require(AppVersion("0.5.0")))
        #expect(AppVersion("msbctl") == nil && AppVersion("test") == nil && AppVersion("0.5.x") == nil && AppVersion("") == nil)
    }

    @Test func anOlderMacIsAskedToUpdate() {
        #expect(MacCompatibility.assess(installed: "0.5.0", needed: "0.5.1") == .update(installed: "0.5.0", needed: "0.5.1"))
        #expect(MacCompatibility.assess(installed: "0.4.2", needed: "0.5.1") == .update(installed: "0.4.2", needed: "0.5.1"))
    }

    @Test func theSameOrNewerIsCurrent() {
        #expect(MacCompatibility.assess(installed: "0.5.1", needed: "0.5.1") == .current)
        #expect(MacCompatibility.assess(installed: "0.6.0", needed: "0.5.1") == .current)
        #expect(MacCompatibility.assess(installed: "0.5.10", needed: "0.5.9") == .current)
    }

    @Test func nothingIsSaidWithoutAVersion() {
        #expect(MacCompatibility.assess(installed: nil) == .unknown, "an older relay, or a Mac that hasn't said")
        #expect(MacCompatibility.assess(installed: "msbctl") == .unknown, "the development tool")
        #expect(MacCompatibility.unknown.footer == nil && MacCompatibility.current.footer == nil)
    }

    @Test func theFooterSaysWhatToGetAndWhere() {
        let footer = MacCompatibility.update(installed: "0.5.0", needed: "0.5.1").footer
        #expect(footer == "Your Mac has Second Chair 0.5.0. Update it to 0.5.1 or later from madewithmerritt.com/second-chair.")
    }

    @Test func theNeededVersionIsOneThatsBeenReleased() {
        // Raised only once that Mac release is out (0.5.1 was published on 14 December 2026).
        #expect(MacCompatibility.assess(installed: "0.5.1") == .current)
    }
}
