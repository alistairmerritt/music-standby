import Foundation
import Testing
@testable import StandByKit

/// Get Now Playing on Mac's result (14 December 2026). Songs are invented.
@Suite struct MacNowPlayingReportTests {
    private let captured = Date(timeIntervalSince1970: 1_800_000_000)

    private func track(duration: TimeInterval = 200, catalogID: String? = "1700000001", artworkID: String? = String(repeating: "a", count: 64)) -> TrackMetadata {
        TrackMetadata(id: "pid:1", title: "Low Sun", artist: "Drift Hotel", album: "Breakwater", duration: duration,
                      artworkID: artworkID, catalogID: catalogID)
    }

    private func session(_ state: PlaybackState = .playing, connected: Bool = true, away: MacAway? = nil, elapsed: TimeInterval = 40,
                         track: TrackMetadata? = nil, volume: Double? = 0.6, noPlayback: Bool = false) -> SessionState {
        let message = PlaybackMessage(revision: 7, state: state, elapsedTime: elapsed, capturedAt: captured, track: track ?? self.track(),
                                      canGoNext: true, canGoPrevious: true, volume: volume)
        return SessionState(sessionID: "s1", mac: PairedMac(id: "m", name: "Studio Mac"), macConnected: connected, macAway: away,
                            playback: noPlayback ? nil : message, attributes: nil)
    }

    @Test func aPlayingMacIsCurrentWithEverySong() {
        let report = MacNowPlayingReport.from(session(), now: captured.addingTimeInterval(10))
        #expect(report.isCurrent)
        #expect(report.state == .playing)
        #expect(report.macStatus == .connected)
        #expect([report.title, report.artist, report.album] == ["Low Sun", "Drift Hotel", "Breakwater"])
        #expect(report.position == 50)          // 40 s when captured, plus the 10 s since
        #expect(report.duration == 200)
        #expect(report.progress == 25)
        #expect(report.volume == 60)
        #expect(report.appleMusicURL == URL(string: "https://music.apple.com/song/1700000001"))
        #expect(report.lastUpdated == captured)
        #expect(report.summary == "“Low Sun” by Drift Hotel is playing on your Mac.")
    }

    @Test func aPlayingPositionStopsAtTheEndOfTheSong() {
        let report = MacNowPlayingReport.from(session(), now: captured.addingTimeInterval(600))
        #expect(report.position == 200)
        #expect(report.progress == 100)
    }

    @Test func aPausedMacKeepsItsPosition() {
        let report = MacNowPlayingReport.from(session(.paused), now: captured.addingTimeInterval(600))
        #expect(report.state == .paused)
        #expect(report.position == 40)
        #expect(report.summary == "Your Mac is paused on “Low Sun” by Drift Hotel.")
    }

    // The last song is kept, but never as if it were still playing.
    @Test func aMacThatIsAwayGivesTheLastSongButNotAsCurrent() {
        let report = MacNowPlayingReport.from(session(.playing, connected: false, away: .asleep), now: captured.addingTimeInterval(3600))
        #expect(!report.isCurrent)
        #expect(report.state == .unavailable)
        #expect(report.lastKnownState == .playing)
        #expect(report.macStatus == .asleep)
        #expect(report.title == "Low Sun")
        #expect(report.position == 40)          // where it was, not an hour on
        #expect(report.lastUpdated == captured)
        #expect(report.summary == "Your Mac is asleep. The last song playing was “Low Sun” by Drift Hotel.")
    }

    @Test func eachWayOfBeingAwayIsNamed() {
        #expect(MacNowPlayingReport.from(session(connected: false, away: .quit)).macStatus == .closed)
        #expect(MacNowPlayingReport.from(session(connected: false, away: .lost)).macStatus == .offline)
        // A relay from before 25 November 2026 doesn't say why.
        #expect(MacNowPlayingReport.from(session(connected: false, away: nil)).macStatus == .offline)
        #expect(MacNowPlayingReport.from(session(.paused, connected: false, away: .quit)).summary
                == "Second Chair isn’t open on your Mac. The last song was “Low Sun” by Drift Hotel.")
        #expect(MacNowPlayingReport.from(session(connected: false, away: .lost)).summary.hasPrefix("Your Mac isn’t connected."))
    }

    @Test func aMacThatHasNeverPlayedHasNoSong() {
        let report = MacNowPlayingReport.from(session(noPlayback: true))
        #expect(report.isCurrent)
        #expect(report.state == .stopped)
        #expect(!report.hasSong)
        #expect(report.position == nil && report.lastUpdated == nil && report.lastKnownState == nil)
        #expect(report.summary == "Nothing is playing on your Mac.")
        let away = MacNowPlayingReport.from(session(connected: false, away: .asleep, noPlayback: true))
        #expect(away.summary == "Your Mac is asleep.")
    }

    @Test func musicClosedOrNotAllowedIsSaid() {
        #expect(MacNowPlayingReport.from(session(.notRunning)).state == .musicNotOpen)
        #expect(MacNowPlayingReport.from(session(.notRunning)).summary == "Music isn’t open on your Mac.")
        #expect(MacNowPlayingReport.from(session(.automationDenied)).state == .needsPermission)
    }

    @Test func musicThatCouldNotBeReadIsNotCurrent() {
        let report = MacNowPlayingReport.from(session(.error))
        #expect(!report.isCurrent)
        #expect(report.state == .unavailable)
        #expect(report.macStatus == .connected)
    }

    // A song outside Apple Music, a stream, a Mac that doesn't send volume.
    @Test func whatIsntKnownStaysEmpty() {
        let local = MacNowPlayingReport.from(session(track: track(duration: 0, catalogID: nil, artworkID: nil), volume: nil))
        #expect(local.appleMusicURL == nil)
        #expect(local.duration == nil && local.progress == nil)
        #expect(local.volume == nil)
        #expect(local.artworkID == nil)
        #expect(local.title == "Low Sun")
        #expect(MacNowPlayingReport.appleMusicURL(for: "") == nil)
        #expect(MacNowPlayingReport.appleMusicURL(for: "not a number") == nil)
    }

    @Test func aSongWithoutAnArtistIsStillNamed() {
        var unnamed = track()
        unnamed.artist = " "
        let report = MacNowPlayingReport.from(session(track: unnamed))
        #expect(report.artist == nil)
        #expect(report.summary == "“Low Sun” is playing on your Mac.")
    }

    // The raw values are kept in saved shortcuts.
    @Test func stateNamesAreFixed() {
        #expect(MacNowPlayingReport.State.allCases.map(\.rawValue) == ["playing", "paused", "stopped", "musicNotOpen", "needsPermission", "unavailable"])
        #expect(MacNowPlayingReport.MacStatus.allCases.map(\.rawValue) == ["connected", "asleep", "closed", "offline"])
    }
}
