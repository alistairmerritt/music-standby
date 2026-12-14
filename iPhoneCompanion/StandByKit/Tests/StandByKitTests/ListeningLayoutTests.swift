import Foundation
import Testing
@testable import StandByKit

/// Home's layouts by space, Keep Screen Awake and Display Mode's dimming
/// (14 December 2026). Sizes are inside the safe areas, as Home measures.
@Suite struct ListeningLayoutTests {
    func layout(_ width: Double, _ height: Double, large: Bool = false) -> ListeningLayout {
        ListeningLayout.decide(width: width, height: height, accessibilityText: large)
    }

    @Test func anIPhoneUprightKeepsItsColumn() {
        #expect(layout(402, 800) == .portrait)
        #expect(layout(375, 600) == .portrait)
        #expect(layout(440, 880) == .portrait)
    }

    @Test func anIPhoneOnItsSideGetsTheLandscapeLayout() {
        #expect(layout(750, 381) == .landscape)
        #expect(layout(832, 419) == .landscape)
        #expect(layout(620, 354) == .landscape)
    }

    @Test func anIPadGetsTheExpandedLayout() {
        #expect(layout(1210, 790) == .expanded(stacked: false))
        #expect(layout(834, 1150) == .expanded(stacked: true))
        #expect(layout(1032, 1340) == .expanded(stacked: true))
    }

    @Test func aNarrowWindowKeepsTheColumn() {
        // Half of an iPad in Split View, or Slide Over.
        #expect(layout(597, 790) == .portrait)
        #expect(layout(320, 700) == .portrait)
    }

    @Test func aSmallWideWindowTakesTheLandscapeLayout() {
        #expect(layout(700, 600) == .landscape)
        #expect(layout(900, 500) == .landscape)
    }

    @Test func theLargestTextScrollsRatherThanCrowdsAShortScreen() {
        #expect(layout(750, 381, large: true) == .portrait)
        #expect(layout(834, 1150, large: true) == .portrait)
        #expect(layout(1210, 790, large: true) == .expanded(stacked: false))
    }

    @Test func nothingMeasuredYetIsPortrait() {
        #expect(layout(0, 0) == .portrait)
    }

    @Test func displayModeIsOfferedWhereThereIsRoom() {
        #expect(!ListeningLayout.portrait.offersDisplayMode)
        #expect(ListeningLayout.landscape.offersDisplayMode)
        #expect(ListeningLayout.expanded(stacked: true).offersDisplayMode)
    }

    @Test func keepScreenAwakeIsOffUnlessChosen() {
        #expect(KeepScreenAwake.standard == .off)
        #expect(!KeepScreenAwake.off.holdsScreen(isActive: true, showsSong: true, isOnPower: true))
    }

    @Test func whileChargingNeedsPower() {
        let setting = KeepScreenAwake.whileCharging
        #expect(setting.holdsScreen(isActive: true, showsSong: true, isOnPower: true))
        #expect(!setting.holdsScreen(isActive: true, showsSong: true, isOnPower: false))
        #expect(setting.watchesPower)
        #expect(!KeepScreenAwake.always.watchesPower)
    }

    @Test func alwaysHoldsOnlyWhileActiveWithASong() {
        let setting = KeepScreenAwake.always
        #expect(setting.holdsScreen(isActive: true, showsSong: true, isOnPower: false))
        // Locked, in the background, or another app in front.
        #expect(!setting.holdsScreen(isActive: false, showsSong: true, isOnPower: true))
        // Nothing to show.
        #expect(!setting.holdsScreen(isActive: true, showsSong: false, isOnPower: true))
    }

    @Test func rapidChangesSettleOnTheLastState() {
        // The rule has no memory: whatever came before, the last inputs decide.
        let setting = KeepScreenAwake.whileCharging
        let states = [(true, true), (false, true), (true, false), (true, true), (false, false)]
        let held = states.map { setting.holdsScreen(isActive: $0.0, showsSong: true, isOnPower: $0.1) }
        #expect(held == [true, false, false, true, false])
    }

    @Test func settingsAreStoredByName() {
        #expect(KeepScreenAwake(rawValue: "whileCharging") == .whileCharging)
        #expect(KeepScreenAwake.allCases.map(\.title) == ["Off", "While Charging", "Always"])
    }

    @Test func displayModeDimsAfterTwoMinutesUntouched() {
        let touched = Date(timeIntervalSince1970: 1_000_000)
        #expect(!DisplayDimming.isDimmed(lastTouch: touched, now: touched.addingTimeInterval(119), enabled: true))
        #expect(DisplayDimming.isDimmed(lastTouch: touched, now: touched.addingTimeInterval(120), enabled: true))
        #expect(!DisplayDimming.isDimmed(lastTouch: touched, now: touched.addingTimeInterval(600), enabled: false))
    }
}

/// This device's words (14 December 2026). Only the mapping is tested: the
/// words themselves are set once per process, so tests leave them as iPhone.
@Suite struct ThisDeviceTests {
    @Test func anIPadIsCalledAnIPad() {
        #expect(ThisDevice.words(forModel: "iPad") == (name: "iPad", symbol: "ipad"))
    }

    @Test func everythingElseIsAnIPhone() {
        #expect(ThisDevice.words(forModel: "iPhone") == (name: "iPhone", symbol: "iphone"))
        #expect(ThisDevice.words(forModel: "iPod touch") == (name: "iPhone", symbol: "iphone"))
        #expect(ThisDevice.words(forModel: "") == (name: "iPhone", symbol: "iphone"))
    }

    @Test func untilSetTheWordsAreIPhones() {
        #expect(ThisDevice.name == "iPhone")
        #expect(ListeningDevice.iPhone.name == "iPhone")
        #expect(ContinueAction.macToPhone.title == "Continue on iPhone")
    }
}
