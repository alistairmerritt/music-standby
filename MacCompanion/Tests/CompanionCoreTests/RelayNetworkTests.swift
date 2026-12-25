import Foundation
import StandByProtocol
import Testing
@testable import CompanionCore

/// Nothing answers at this address, so every try fails at once and the wait grows.
@Suite("The network coming back") struct RelayNetworkTests {
    private actor Tries {
        private(set) var count = 0
        func add() { count += 1 }
    }

    @Test func theNextTryComesAtOnceAndOnlyOnce() async throws {
        let transport = RelayTransport(client: RelayClient(baseURL: URL(string: "http://127.0.0.1:9")!), token: { "t" })
        let tries = Tries()
        let watching = Task {
            for await status in transport.statusUpdates {
                if case .connecting = status.phase { await tries.add() }
            }
        }
        defer { watching.cancel() }
        await transport.connect(hello: Hello(device: DeviceIdentity(id: "MAC", name: "Studio Mac", kind: .mac)))
        // Tries at about 0, 1 and 3 s; the next would be at 7.
        try await Task.sleep(for: .seconds(4.2))
        let before = await tries.count
        await transport.network(isThere: true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await tries.count == before, "it never went, so there's no hurry")
        await transport.network(isThere: false)
        await transport.network(isThere: true)
        await transport.network(isThere: true)
        try await Task.sleep(for: .milliseconds(500))
        #expect(await tries.count == before + 1)
        await transport.disconnect()
        let ended = await tries.count
        await transport.network(isThere: false)
        await transport.network(isThere: true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await tries.count == ended, "not after it was told to stop")
    }
}
