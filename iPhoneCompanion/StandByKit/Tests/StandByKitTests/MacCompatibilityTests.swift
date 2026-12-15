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

    @Test func anOlderMacIsRequiredToUpdateAndToldHow() {
        let old = MacCompatibility.assess(installed: "0.5.0", needed: "0.5.1", firstSelfUpdating: "0.6.0")
        #expect(old == .required(installed: "0.5.0", required: "0.5.1", updatesItself: false))
        let notice = old.notice
        #expect(notice?.isRequired == true)
        #expect(notice?.title == "Update Second Chair on your Mac")
        #expect(notice?.message == "A newer version is required to use some features.")
        #expect(notice?.versions == "Installed: 0.5.0 · Required: 0.5.1")
        #expect(notice?.howTo.contains("madewithmerritt.com/second-chair") == true, "before 0.6.0: the website")
        let selfUpdating = MacCompatibility.assess(installed: "0.6.0", needed: "0.6.2", firstSelfUpdating: "0.6.0")
        #expect(selfUpdating.notice?.howTo.contains("Check for Updates") == true, "from 0.6.0: the Mac's own menu")
    }

    @Test func anAvailableUpdateIsNotARequiredOne() {
        let state = MacCompatibility.assess(installed: "0.6.0", available: "0.6.1", needed: "0.5.1")
        #expect(state == .available(installed: "0.6.0", available: "0.6.1"))
        #expect(state.notice?.isRequired == false)
        #expect(state.notice?.versions == "Installed: 0.6.0 · Available: 0.6.1")
        #expect(state.notice?.howTo.contains("Check for Updates") == true)
        // Required wins over available.
        #expect(MacCompatibility.assess(installed: "0.5.0", available: "0.6.1", needed: "0.5.1").notice?.isRequired == true)
        // Not newer, or not a version: nothing.
        #expect(MacCompatibility.assess(installed: "0.6.1", available: "0.6.1", needed: "0.5.1") == .current)
        #expect(MacCompatibility.assess(installed: "0.6.1", available: "soon", needed: "0.5.1") == .current)
    }

    @Test func nothingIsSaidWithoutAVersion() {
        #expect(MacCompatibility.assess(installed: nil) == .unknown, "an older relay, or a Mac that hasn't said")
        #expect(MacCompatibility.assess(installed: "msbctl") == .unknown, "the development tool")
        #expect(MacCompatibility.unknown.notice == nil && MacCompatibility.current.notice == nil)
    }

    @Test func theNeededVersionIsOneThatsBeenReleased() {
        // Raised only once that Mac release is out (0.5.1 was published on 14 December 2026).
        #expect(MacCompatibility.assess(installed: "0.5.1") == .current)
    }
}
