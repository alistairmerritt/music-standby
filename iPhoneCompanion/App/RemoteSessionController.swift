import Foundation
import NowPlaying
import Observation
import StandByKit
import os

/// The app's handle on the system remote session.
@MainActor
@Observable
final class RemoteSessionController: RemoteSessionControlling {
    private typealias Session = RemoteMediaSession<MacPlaybackAttributes>

    private var session: Session?
    /// Two calls that both find no session must not both start one.
    @ObservationIgnored private let turns = OneAtATime()
    @ObservationIgnored private let logger = Logger(subsystem: "com.alistairmerritt.MusicStandBy", category: "session")
    private(set) var lastError: String?
    private(set) var lastPrimaryError: String?

    var isActive: Bool { session != nil }
    var isSystemPrimary: Bool { session?.isSystemPrimary ?? false }
    var sessionID: String? { session?.id }

    /// Reuses a session that survived an app restart, otherwise starts one.
    /// Must run while the app is in the foreground for the primary request to count.
    func activate(with attributes: MacPlaybackAttributes, requestingPrimary: Bool) async {
        await turns.run { await self.start(with: attributes, requestingPrimary: requestingPrimary) }
    }

    private func start(with attributes: MacPlaybackAttributes, requestingPrimary: Bool) async {
        do {
            let current: Session
            let known = try await Session.sessions()
            logger.log("Asked to show the player; iOS has \(known.count), \(known.filter { $0.id == attributes.id }.count) of them this one")
            if let existing = known.first(where: { $0.id == attributes.id }) {
                do {
                    try await existing.update(attributes)
                } catch {
                    // Force-quit and opened again at once, iOS still has the
                    // player but its extension is only starting: it refuses
                    // the first update (25 December 2026, on an iPhone).
                    logger.log("The player that was there refused an update; once more")
                    try await Task.sleep(for: .seconds(1.5))
                    try await existing.update(attributes)
                }
                current = existing
            } else {
                current = try await Session.start(attributes: attributes)
            }
            session = current
            lastError = nil
        } catch {
            lastError = String(describing: error)
            return
        }
        if requestingPrimary { await requestPrimary() }
    }

    /// The system keeps a session after the app quits. A Shortcuts action
    /// that stops showing runs in a fresh launch that hasn't picked it up,
    /// because that happens only once the Mac's state arrives.
    func adoptExisting() async {
        guard session == nil, let existing = try? await Session.sessions().first else { return }
        session = existing
    }

    func publish(_ attributes: MacPlaybackAttributes) async {
        await turns.run { await self.send(attributes) }
    }

    private func send(_ attributes: MacPlaybackAttributes) async {
        guard let session else { return }
        do {
            try await session.update(attributes)
            lastError = nil
        } catch {
            // The system may have ended it. Drop the handle so the next update or
            // foreground activates again, reusing it if it is still there.
            self.session = nil
            lastError = String(describing: error)
        }
    }

    func deactivate() async {
        await turns.run { await self.end() }
    }

    private func end() async {
        guard let session else { return }
        do {
            try await session.end()
            lastError = nil
        } catch {
            lastError = String(describing: error)
        }
        self.session = nil
    }

    func requestPrimary() async {
        guard let session else { return }
        do {
            try await session.requestToBecomeSystemPrimary()
            lastPrimaryError = nil
        } catch {
            lastPrimaryError = String(describing: error)
        }
    }

    /// Forwards push-to-start tokens to the registrar for as long as the app runs.
    func observePushToStartTokens(registrar: any PushTokenRegistrar) async {
        if let token = Session.pushToStartToken {
            try? await registrar.registerStartToken(token.hexString)
        }
        for await token in Session.pushToStartTokenUpdates {
            try? await registrar.registerStartToken(token.hexString)
        }
    }
}
