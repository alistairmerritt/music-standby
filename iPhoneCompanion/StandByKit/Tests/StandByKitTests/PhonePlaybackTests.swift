import Foundation
import Testing
@testable import StandByKit

/// Home's player for this iPhone's session (14 December 2026, unified Now
/// Playing). Invented songs only.
@Suite struct PhonePlaybackTests {
    let song = ListeningTrack(title: "Rooftop Season", artist: "Remy Saint", album: "Daylight Savings",
                              catalogID: "1000000418", duration: 208)
    let readAt = Date(timeIntervalSince1970: 1_000_000)

    func session(_ track: ListeningTrack, _ playback: DevicePlayback = .playing) -> DeviceSession {
        DeviceSession(device: .iPhone, track: track, playback: playback, freshness: .live, activity: nil)
    }

    func read(_ title: String, at position: TimeInterval, playing: Bool = true, catalogID: String? = "1000000418") -> PhoneNowPlaying {
        PhoneNowPlaying(catalogID: catalogID, position: position, isPlaying: playing, title: title,
                        artist: "Remy Saint", album: "Daylight Savings", duration: 208)
    }

    @Test func previousRestartsOnceTheSongHasPlayedAFewSeconds() {
        #expect(PhonePlayback.previous(at: 0) == .songBefore)
        #expect(PhonePlayback.previous(at: 3) == .songBefore)
        #expect(PhonePlayback.previous(at: 3.5) == .restart)
        #expect(PhonePlayback.previous(at: 120) == .restart)
    }

    @Test func thePlayerRunsOnFromTheLastRead() {
        let attributes = PhonePlayback.attributes(for: session(song), read: read("Rooftop Season", at: 40), readAt: readAt)
        #expect(attributes.isPlaying)
        #expect(attributes.track?.title == "Rooftop Season")
        #expect(attributes.track?.album == "Daylight Savings")
        #expect(attributes.track?.duration == 208)
        #expect(attributes.track?.id == song.key)
        #expect(attributes.elapsed(at: readAt.addingTimeInterval(5)) == 45)
        #expect(attributes.canGoNext && attributes.canGoPrevious)
        #expect(attributes.volume == nil)
    }

    @Test func pausedHoldsItsPlace() {
        let attributes = PhonePlayback.attributes(for: session(song, .paused), read: read("Rooftop Season", at: 40, playing: false),
                                                  readAt: readAt)
        #expect(!attributes.isPlaying)
        #expect(attributes.elapsed(at: readAt.addingTimeInterval(30)) == 40)
    }

    @Test func aReadOfAnotherSongLendsNoPosition() {
        // The session is still the song a hand-over just played here; the
        // read hasn't caught up yet.
        let other = read("Ticket Hall", at: 90, catalogID: "1000000994")
        let now = readAt.addingTimeInterval(1)
        let attributes = PhonePlayback.attributes(for: session(song), read: other, readAt: readAt, now: now)
        #expect(attributes.elapsedTime == 0)
        #expect(attributes.timestamp == now)
        #expect(attributes.track?.title == "Rooftop Season")
    }

    /// A hand-over here: the song is where it was on the Mac until it has
    /// been read here, then wherever the read says.
    @Test func aSongJustMovedHereStartsWhereItWasOnTheMac() {
        let now = readAt.addingTimeInterval(1)
        let moved = PhonePlayback.attributes(for: session(song), read: nil, readAt: nil, movedAt: 72, now: now)
        #expect(moved.elapsed(at: now.addingTimeInterval(1)) == 73)
        let seen = PhonePlayback.attributes(for: session(song), read: read("Rooftop Season", at: 74), readAt: readAt, movedAt: 72)
        #expect(seen.elapsed(at: readAt) == 74)
    }

    @Test func aSongWithoutItsLengthTakesTheReadOne() {
        let unsized = ListeningTrack(title: "Rooftop Season", artist: "Remy Saint", album: "Daylight Savings",
                                     catalogID: "1000000418")
        let attributes = PhonePlayback.attributes(for: session(unsized), read: read("Rooftop Season", at: 10), readAt: readAt)
        #expect(attributes.track?.duration == 208)
    }

    @Test func aButtonsReadingCountsOnceTheNextAgrees() {
        var readings = PhoneControlReadings()
        let before = read("Rooftop Season", at: 40)
        let next = read("Ticket Hall", at: 0.3, catalogID: "1000000994")
        #expect(readings.observe(before) == nil)
        // Music between songs: no song, then the next one paused a moment.
        #expect(readings.observe(nil) == nil)
        #expect(readings.observe(read("Ticket Hall", at: 0, playing: false, catalogID: "1000000994")) == nil)
        #expect(readings.observe(next) == nil)
        let settled = read("Ticket Hall", at: 0.6, catalogID: "1000000994")
        #expect(readings.observe(settled) == settled)
    }

    @Test func aSeekCountsAtOnceItsSecondRead() {
        var readings = PhoneControlReadings()
        #expect(readings.observe(read("Rooftop Season", at: 120)) == nil)
        #expect(readings.observe(read("Rooftop Season", at: 120.3))?.position == 120.3)
    }

    @Test func aReadingWithoutASongNeverCounts() {
        var readings = PhoneControlReadings()
        let nameless = PhoneNowPlaying(catalogID: nil, position: 0, isPlaying: false)
        #expect(readings.observe(nameless) == nil)
        #expect(readings.observe(nameless) == nil)
    }
}
