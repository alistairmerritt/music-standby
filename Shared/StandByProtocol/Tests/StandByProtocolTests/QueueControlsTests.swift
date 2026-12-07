import Foundation
import Testing
@testable import StandByProtocol

/// The queue's controls (7 December 2026).
@Suite struct QueueControlCommandTests {
    @Test func eachNeedsItsValue() {
        #expect(RemoteCommand.playQueueItem(at: 0, title: "Small Hours", catalogID: "1440000001").hasRequiredValue)
        #expect(RemoteCommand.playQueueItem(at: 24, title: "Small Hours", catalogID: nil).hasRequiredValue, "no catalogue ID is fine")
        #expect(!RemoteCommand.playQueueItem(at: 25, title: "Small Hours", catalogID: nil).hasRequiredValue, "past what a Mac sends")
        #expect(!RemoteCommand.playQueueItem(at: -1, title: "Small Hours", catalogID: nil).hasRequiredValue)
        #expect(!RemoteCommand.playQueueItem(at: 0, title: " ", catalogID: nil).hasRequiredValue, "a title to check it by")
        #expect(!RemoteCommand.playQueueItem(at: 0, title: "A", catalogID: "1&x=2").hasRequiredValue, "digits only")
        #expect(!RemoteCommand(kind: .playQueueItem, title: "A").hasRequiredValue)
        #expect(RemoteCommand.setShuffle(false).hasRequiredValue)
        #expect(!RemoteCommand(kind: .setShuffle).hasRequiredValue)
        #expect(RemoteCommand.setRepeat(.one).hasRequiredValue)
        #expect(!RemoteCommand.setRepeat("sometimes").hasRequiredValue, "a mode Music doesn't know")
        #expect(!RemoteCommand(kind: .setRepeat).hasRequiredValue)
        #expect(RemoteCommand.clearUpNext().hasRequiredValue)
        #expect(CommandKind.playQueueItem.requiredValue == "queueIndex")
        #expect(CommandKind.clearUpNext.requiredValue == nil)
    }

    @Test func goOverTheWireUnderTheseNames() throws {
        let id = UUID(uuidString: "5C1F7A9E-2B4D-4C61-8E3F-0A9B8C7D6E5F")!
        let play = RemoteCommand.playQueueItem(at: 3, title: "Small Hours", catalogID: "1440000001", id: id)
        let json = try #require(String(data: try JSONEncoder().encode(play), encoding: .utf8))
        #expect(json.contains(#""kind":"playQueueItem""#) && json.contains(#""queueIndex":3"#))
        #expect(try JSONDecoder().decode(RemoteCommand.self, from: Data(json.utf8)) == play)
        let shuffle = try JSONEncoder().encode(RemoteCommand.setShuffle(true, id: id))
        #expect(String(data: shuffle, encoding: .utf8)?.contains(#""shuffle":true"#) == true)
        #expect(try JSONDecoder().decode(RemoteCommand.self, from: shuffle).shuffle == true)
    }

    /// A Mac before these kinds can still refuse one by its ID.
    @Test func anOlderMacCanStillRefuseThem() throws {
        let json = #"{"type":"command","command":{"id":"5C1F7A9E-2B4D-4C61-8E3F-0A9B8C7D6E5F","kind":"clearUpNext"}}"#
        #expect(try RelayFrame.decode(Data(json.utf8)) == .command(RemoteCommand(id: Fixture.commandID, kind: .clearUpNext)))
        #expect(ErrorCode.queueChanged.rawValue == "queue_changed")
    }

    @Test func playbackSaysWhenTheMacTakesThem() throws {
        var message = PlaybackMessage(revision: 1, state: .paused, elapsedTime: 0, capturedAt: Date(timeIntervalSince1970: 1_000_000),
                                      track: nil, canGoNext: false, canGoPrevious: false)
        message.queueControls = true
        let data = try JSONEncoder().encode(message)
        #expect(String(data: data, encoding: .utf8)?.contains(#""queueControls":true"#) == true)
        #expect(try JSONDecoder().decode(PlaybackMessage.self, from: data).queueControls == true)
        message.queueControls = nil
        #expect(String(data: try JSONEncoder().encode(message), encoding: .utf8)?.contains("queueControls") == false, "left out when unsaid")
    }

    @Test func playbackSaysWhenMusicWontChangeShuffleOrRepeat() throws {
        var message = PlaybackMessage(revision: 1, state: .paused, elapsedTime: 0, capturedAt: Date(timeIntervalSince1970: 1_000_000),
                                      track: nil, canGoNext: false, canGoPrevious: false)
        message.canShuffle = false
        message.canRepeat = true
        let data = try JSONEncoder().encode(message)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains(#""canShuffle":false"#) && json.contains(#""canRepeat":true"#))
        let decoded = try JSONDecoder().decode(PlaybackMessage.self, from: data)
        #expect(decoded.canShuffle == false && decoded.canRepeat == true)
        #expect(ErrorCode.unavailable.rawValue == "unavailable")
    }
}
