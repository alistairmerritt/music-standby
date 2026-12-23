import Foundation
import Testing
@testable import StandByKit

/// The iPhone's volume buttons belong to the system's player, so Second
/// Chair asks for it for the Mac only while the Mac's session leads
/// (14 December 2026, from review).
@Suite struct SystemPlayerClaimTests {
    @Test func theMacsSessionLeadingAsksForTheMac() {
        #expect(SystemPlayerClaim.asksForTheMac(lead: .mac, phonePlays: false, macPlays: true))
        #expect(SystemPlayerClaim.asksForTheMac(lead: .mac, phonePlays: false, macPlays: false))
        #expect(SystemPlayerClaim.asksForTheMac(lead: .mac, phonePlays: true, macPlays: true))
    }

    @Test func thisIPhonesSessionLeadingNeverAsks() {
        #expect(!SystemPlayerClaim.asksForTheMac(lead: .iPhone, phonePlays: true, macPlays: false))
        #expect(!SystemPlayerClaim.asksForTheMac(lead: .iPhone, phonePlays: false, macPlays: false), "paused")
        #expect(!SystemPlayerClaim.asksForTheMac(lead: .iPhone, phonePlays: true, macPlays: true), "both play")
    }

    /// Home's reading may be a moment old on coming to the front.
    @Test func appleMusicHerePlayingOverAPausedMacOverrulesAnOldLead() {
        #expect(!SystemPlayerClaim.asksForTheMac(lead: .mac, phonePlays: true, macPlays: false))
    }

    /// Before Home shows (pairing, the first run), the rule of 17 November.
    @Test func beforeHomeSaysTheEarlierRuleStands() {
        #expect(SystemPlayerClaim.asksForTheMac(lead: nil, phonePlays: false, macPlays: false))
        #expect(SystemPlayerClaim.asksForTheMac(lead: nil, phonePlays: true, macPlays: true))
        #expect(!SystemPlayerClaim.asksForTheMac(lead: nil, phonePlays: true, macPlays: false))
    }
}

@MainActor
@Suite struct VolumeButtonsFollowTheLeadTests {
    /// The case found in review: this iPhone's paused song shown first, and
    /// opening Second Chair sent the volume buttons to the Mac.
    @Test func comingToTheFrontAsksNothingWhileThisIPhonesPausedSessionLeads() async {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        await h.play()
        await h.transport.emit(.playback(message(revision: 2, state: .paused)))
        await eventually("paused") { h.model.attributes?.isPlaying == false }
        await h.model.listeningLeadChanged(to: .iPhone)
        let before = h.controller.primaryRequests
        #expect(await h.model.sceneDidBecomeActive() == .deferredToPhone)
        #expect(h.controller.primaryRequests == before, "the volume buttons stay with this iPhone")
        #expect(h.controller.isActive, "the Mac's player stays, and still updates")
    }

    @Test func comingToTheFrontAsksNothingWhileBothPlayAndThisIPhoneLeads() async {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        await h.play()
        h.model.phonePlaysMusic = { true }
        await h.model.listeningLeadChanged(to: .iPhone)
        let before = h.controller.primaryRequests
        #expect(await h.model.sceneDidBecomeActive() == .deferredToPhone)
        #expect(h.controller.primaryRequests == before)
    }

    @Test func comingToTheFrontStillAsksWhileTheMacsPausedSessionLeads() async {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        await h.play()
        await h.transport.emit(.playback(message(revision: 2, state: .paused)))
        await eventually("paused") { h.model.attributes?.isPlaying == false }
        await h.model.listeningLeadChanged(to: .mac)
        let before = h.controller.primaryRequests
        #expect(await h.model.sceneDidBecomeActive() == .requested(refused: nil))
        #expect(h.controller.primaryRequests == before + 1)
    }

    /// Continue on Mac, or the Mac playing again, with Second Chair open:
    /// the volume buttons go back to the Mac.
    @Test func theMacTakingTheLeadInFrontAsksAgain() async {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        await h.play()
        await h.model.listeningLeadChanged(to: .iPhone)
        h.model.phonePlaysMusic = { true }
        _ = await h.model.sceneDidBecomeActive()
        let before = h.controller.primaryRequests
        h.model.phonePlaysMusic = { false }
        await h.model.listeningLeadChanged(to: .mac)
        #expect(h.controller.primaryRequests == before + 1)
        await h.model.listeningLeadChanged(to: .mac)
        #expect(h.controller.primaryRequests == before + 1, "once, on the change")
        await h.model.listeningLeadChanged(to: .iPhone)
        #expect(h.controller.primaryRequests == before + 1, "this iPhone taking the lead asks nothing")
    }

    /// iOS honours the request only from an app in front.
    @Test func theMacTakingTheLeadInTheBackgroundAsksNothing() async {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        await h.play()
        await h.model.listeningLeadChanged(to: .iPhone)
        _ = await h.model.sceneDidBecomeActive()
        await h.model.sceneDidEnterBackground()
        let before = h.controller.primaryRequests
        await h.model.listeningLeadChanged(to: .mac)
        #expect(h.controller.primaryRequests == before)
    }

    /// Home first saying who leads isn't a change of lead: coming to the
    /// front has already asked, or not.
    @Test func homeFirstSayingTheMacLeadsAsksNothingMore() async {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        await h.play()
        _ = await h.model.sceneDidBecomeActive()
        let before = h.controller.primaryRequests
        await h.model.listeningLeadChanged(to: .mac)
        #expect(h.controller.primaryRequests == before)
    }

    /// A new session for the Mac's song while this iPhone's leads: started,
    /// so the Lock Screen and StandBy can show it, but not put first.
    @Test func aSessionStartedWhileThisIPhoneLeadsDoesNotAsk() async {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        await h.model.listeningLeadChanged(to: .iPhone)
        await h.play()
        #expect(h.controller.activations.count == 1)
        #expect(h.controller.primaryRequests == 0)
    }

    @Test func aSessionStartedWhileTheMacLeadsAsks() async {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await h.connected()
        await h.model.listeningLeadChanged(to: .mac)
        await h.play()
        #expect(h.controller.primaryRequests == 1)
    }

    // MARK: Left open through a long pause (24 December 2026)

    private func pausedInFront(for seconds: TimeInterval, _ h: Harness) async {
        await h.connected()
        await h.play()
        await h.model.listeningLeadChanged(to: .mac)
        _ = await h.model.sceneDidBecomeActive()
        await h.transport.emit(.playback(message(revision: 2, state: .paused)))
        await eventually("paused") { h.model.attributes?.isPlaying == false }
        h.clock.advance(seconds)
    }

    @Test func musicAfterALongPauseInFrontAsksOnce() async {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await pausedInFront(for: 500, h)
        let before = h.controller.primaryRequests
        await h.transport.emit(.playback(message(revision: 3)))
        await eventually("asked") { h.controller.primaryRequests == before + 1 }
        await h.transport.emit(.playback(message(revision: 4)))
        await eventually("next song") { h.model.latestMessage?.revision == 4 }
        #expect(h.controller.primaryRequests == before + 1, "once")
    }

    @Test(arguments: [false, true])
    func musicAfterAPauseAsksNothing(whenThisIPhonePlays: Bool) async {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await pausedInFront(for: whenThisIPhonePlays ? 500 : 60, h)
        h.model.phonePlaysMusic = { whenThisIPhonePlays }
        let before = h.controller.primaryRequests
        await h.transport.emit(.playback(message(revision: 3)))
        await eventually("plays") { h.model.attributes?.isPlaying == true }
        await h.transport.emit(.playback(message(revision: 4)))
        await eventually("next song") { h.model.latestMessage?.revision == 4 }
        #expect(h.controller.primaryRequests == before)
    }

    @Test func musicAfterALongPauseInTheBackgroundAsksNothing() async {
        let h = Harness()
        let task = await h.run()
        defer { task.cancel() }
        await pausedInFront(for: 500, h)
        await h.model.sceneDidEnterBackground()
        let before = h.controller.primaryRequests
        await h.transport.emit(.playback(message(revision: 3)))
        await eventually("plays") { h.model.attributes?.isPlaying == true }
        #expect(h.controller.primaryRequests == before)
    }
}
