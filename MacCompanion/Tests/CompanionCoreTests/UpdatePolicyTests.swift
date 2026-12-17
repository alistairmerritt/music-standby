import Foundation
import StandByProtocol
import Testing
@testable import CompanionCore

/// The Mac app's own updates (Sparkle, 16 December 2026).
@Suite struct UpdatePolicyTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "UpdatePolicyTests-\(UUID().uuidString)")! }

    @Test func onlyABuildWithAPublicKeyUpdatesItself() {
        #expect(UpdatePolicy.canUpdate(info: ["SUPublicEDKey": "oH55VsO7"]))
        #expect(!UpdatePolicy.canUpdate(info: ["SUPublicEDKey": ""]))
        #expect(!UpdatePolicy.canUpdate(info: [:]), "a development build, or one made before the key existed")
    }

    @Test func betasOnlyForSomeoneWhoAsked() {
        let store = defaults()
        #expect(UpdatePolicy.allowedChannels(defaults: store).isEmpty)
        store.set(true, forKey: UpdatePolicy.betaKey)
        #expect(UpdatePolicy.allowedChannels(defaults: store) == ["beta"])
    }

    @Test func theFeedCanBeOverriddenOnlyInATestBuildAndOnlySafely() {
        let store = defaults()
        store.set("https://example.com/appcast.xml", forKey: UpdatePolicy.feedOverrideKey)
        #expect(UpdatePolicy.feedOverride(info: [:], defaults: store) == nil, "a released build ignores it")
        let test: [String: Any] = [UpdatePolicy.allowOverrideKey: true]
        #expect(UpdatePolicy.feedOverride(info: test, defaults: store) == "https://example.com/appcast.xml")
        store.set("http://127.0.0.1:8099/appcast.xml", forKey: UpdatePolicy.feedOverrideKey)
        #expect(UpdatePolicy.feedOverride(info: test, defaults: store) != nil, "plain HTTP to this Mac, for a local test")
        store.set("http://example.com/appcast.xml", forKey: UpdatePolicy.feedOverrideKey)
        #expect(UpdatePolicy.feedOverride(info: test, defaults: store) == nil, "plain HTTP elsewhere, never")
    }

    @Test func theMenuRemindsOnlyWhenSparkleDoesNotShowItself() {
        var reminder = UpdateReminder()
        reminder.willShow(version: "0.6.1", sparkleShows: true)
        #expect(reminder.available == nil, "near launch Sparkle shows its own window")
        reminder.willShow(version: "0.6.1", sparkleShows: false)
        #expect(reminder.available == "0.6.1")
        reminder.clear()
        #expect(reminder.available == nil)
    }
}
