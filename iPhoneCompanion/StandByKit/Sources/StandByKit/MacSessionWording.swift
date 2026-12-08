/// What Home says above the song while it shows the Mac's session live
/// (8 December 2026, direction R of the playback-source review): "Playing on
/// Mac" or "Paused on Mac", in plain words beside the Mac's symbol.
///
/// It says playing or paused only from a state the app knows is current: the
/// Mac connected, and Music on it reporting a song. Otherwise the session is
/// still the Mac's, but whether it plays isn't known, and it says only
/// "On Mac":
/// - connecting or reconnecting, when Home keeps the last state it had;
/// - Music on the Mac stopped or quit, when Home keeps the last song.
///
/// "On Mac" names the player that holds the session and takes the controls,
/// as "Paused on Mac at 1:12" does. The iPhone can't tell where the Mac's
/// sound goes (it may be AirPlay), so it never names a speaker.
public enum MacSessionWording: Equatable, Sendable, CaseIterable {
    case playing
    case paused
    /// The Mac's session, playing or not unknown.
    case unconfirmed

    /// - Parameters:
    ///   - connection: the connection as Home shows it.
    ///   - macReportsSong: Music on the Mac reported a song in its latest
    ///     state (`AppModel.macTrack`), rather than Home keeping the last one.
    ///   - isPlaying: the latest state's playing or paused.
    public static func assess(connection: ConnectionState, macReportsSong: Bool, isPlaying: Bool) -> MacSessionWording {
        guard case .connected = connection, macReportsSong else { return .unconfirmed }
        return isPlaying ? .playing : .paused
    }

    public var text: String {
        switch self {
        case .playing: "Playing on Mac"
        case .paused: "Paused on Mac"
        case .unconfirmed: "On Mac"
        }
    }
}
