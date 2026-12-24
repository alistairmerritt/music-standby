import Foundation
import StandByProtocol

/// What the companion keeps between launches.
public final class CompanionStore: @unchecked Sendable {
    // UserDefaults is thread-safe; this class adds no state of its own.
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private enum Key {
        static let lastRevision = "lastRevision"
        static let listeningSession = "listeningSession"
        static let listeningSessionSavedAt = "listeningSessionSavedAt"
        static let deviceID = "deviceID"
        static let phoneHasMusic = "phoneHasMusic"
        static let quietedVolume = "quietedVolume"
    }

    /// Written before each state frame is sent, so a crash can't reuse it.
    public var lastRevision: UInt64? {
        get { (defaults.object(forKey: Key.lastRevision) as? NSNumber)?.uint64Value }
        set {
            if let newValue { defaults.set(NSNumber(value: newValue), forKey: Key.lastRevision) }
            else { defaults.removeObject(forKey: Key.lastRevision) }
        }
    }

    /// The listening session open when last seen, so a companion restart in
    /// the middle of playback continues it instead of starting a new one.
    /// Only returned if saved within `maximumAge`.
    public func listeningSession(maximumAge: TimeInterval = 600, now: Date = Date()) -> UUID? {
        guard let text = defaults.string(forKey: Key.listeningSession),
              let savedAt = defaults.object(forKey: Key.listeningSessionSavedAt) as? Date,
              now.timeIntervalSince(savedAt) < maximumAge else { return nil }
        return UUID(uuidString: text)
    }

    public func saveListeningSession(_ id: UUID?, now: Date = Date()) {
        if let id {
            defaults.set(id.uuidString, forKey: Key.listeningSession)
            defaults.set(now, forKey: Key.listeningSessionSavedAt)
        } else {
            defaults.removeObject(forKey: Key.listeningSession)
            defaults.removeObject(forKey: Key.listeningSessionSavedAt)
        }
    }

    /// Music's volume from before it was silenced to find a song, until it's
    /// back: a crash in between would leave Music silent.
    public var quietedVolume: Int? {
        get { defaults.object(forKey: Key.quietedVolume) as? Int }
        set {
            if let newValue { defaults.set(newValue, forKey: Key.quietedVolume) } else { defaults.removeObject(forKey: Key.quietedVolume) }
        }
    }

    /// `Companion.phoneHasMusic`, kept so the menu still offers Continue from
    /// iPhone after the app restarts, as after an update or a login (seen 15
    /// November 2026). Music playing here clears it, as before.
    public var phoneHasMusic: Bool {
        get { defaults.bool(forKey: Key.phoneHasMusic) }
        set { defaults.set(newValue, forKey: Key.phoneHasMusic) }
    }

    /// Random, minted on first use. Never a serial number.
    public func deviceID() -> String {
        if let id = defaults.string(forKey: Key.deviceID) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: Key.deviceID)
        return id
    }

    public func deviceIdentity(name: String, appVersion: String?) -> DeviceIdentity {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return DeviceIdentity(id: deviceID(), name: name, kind: .mac, appVersion: appVersion,
                              osVersion: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)")
    }
}
