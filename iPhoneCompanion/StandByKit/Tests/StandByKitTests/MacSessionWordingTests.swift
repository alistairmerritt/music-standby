import Testing
@testable import StandByKit

/// The words above Home's song while the Mac's session is live (8 December
/// 2026): never "Playing" from a state that may be stale.
@Suite struct MacSessionWordingTests {
    private let connected = ConnectionState.connected(macName: "MacBook Pro")

    @Test func aCurrentStateSaysPlayingOrPaused() {
        #expect(MacSessionWording.assess(connection: connected, macReportsSong: true, isPlaying: true) == .playing)
        #expect(MacSessionWording.assess(connection: connected, macReportsSong: true, isPlaying: false) == .paused)
        #expect(MacSessionWording.playing.text == "Playing on Mac")
        #expect(MacSessionWording.paused.text == "Paused on Mac")
    }

    @Test func reconnectingNeverSaysPlaying() {
        // Home keeps the last state through a blip, playing included.
        for connection: ConnectionState in [.reconnecting, .connecting, .disconnected] {
            #expect(MacSessionWording.assess(connection: connection, macReportsSong: true, isPlaying: true) == .unconfirmed)
        }
        #expect(MacSessionWording.unconfirmed.text == "On Mac")
    }

    @Test func aKeptSongIsntPausedOrPlaying() {
        // Music stopped or quit: the Mac reports no song and Home keeps the last.
        #expect(MacSessionWording.assess(connection: connected, macReportsSong: false, isPlaying: false) == .unconfirmed)
        #expect(MacSessionWording.assess(connection: connected, macReportsSong: false, isPlaying: true) == .unconfirmed)
    }

    @Test func aMacAwayOrAFailureSaysNothingOfPlaying() {
        for connection: ConnectionState in [.macOffline(macName: "MacBook Pro", away: .asleep), .macOffline(macName: "MacBook Pro"),
                                            .failed("No relay")] {
            #expect(MacSessionWording.assess(connection: connection, macReportsSong: true, isPlaying: true) == .unconfirmed)
        }
    }
}
