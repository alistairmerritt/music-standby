import Foundation

/// One of Home's Continue Listening buttons (14 December 2026, adaptive
/// listening; moved here to be tested, 14 December 2026). Each acts on the
/// song shown above it: the session that leads, or the other device's in
/// its own sheet. Play resumes; Continue moves the song to the other
/// device (14 December 2026, from review).
public enum ContinueAction: String, Hashable, Sendable, CaseIterable {
    /// Continue on iPhone under the Mac's song: that song moves here.
    case macToPhone
    /// Continue on Mac under this iPhone's song: that song moves to the Mac.
    case phoneToMac
    /// Open in Apple Music: the song shown, as a tap on its title opens it,
    /// for the Mac's song as for this iPhone's (19 December 2026:
    /// it was Open Apple Music, which opened the app, and only under this
    /// iPhone's song).
    case openMusic

    /// Where a hand-over takes the music; nil for the others.
    public var destination: ListeningDevice? {
        switch self {
        case .macToPhone: .iPhone
        case .phoneToMac: .mac
        case .openMusic: nil
        }
    }

    public var title: String {
        switch self {
        case .macToPhone: "Continue on \(ThisDevice.name)"
        case .phoneToMac: "Continue on Mac"
        case .openMusic: "Open in Apple Music"
        }
    }

    public var workingTitle: String {
        switch self {
        case .macToPhone: "Continuing on \(ThisDevice.name)…"
        case .phoneToMac: "Continuing on Mac…"
        case .openMusic: title
        }
    }

    public var symbol: String {
        switch self {
        case .macToPhone: ThisDevice.symbol
        case .phoneToMac: "laptopcomputer"
        case .openMusic: "arrow.up.forward"
        }
    }
}

/// Which of Home's Continue Listening buttons show, in what order, which
/// one is prominent, and the words under them (14 December 2026, adaptive
/// listening review §4, §6, §8–9).
///
/// One Continue for the song shown, always to the other device: Play
/// resumes a song where it is, so Continue never names the device it's on
/// (14 December 2026, from review).
///
/// - The Mac's song, playing or paused: Continue on iPhone moves it here.
/// - This iPhone's song, playing or paused: Continue on Mac moves it to the
///   Mac.
/// - Either song: Open in Apple Music, a link while Continue can be used
///   (19 December 2026: under the Mac's song too, even while the Mac is
///   away, as opening a page asks nothing of the Mac).
///
/// The prominent one is always something that works. Continue on Mac waits,
/// quiet and greyed with its reason, while the Mac can't be asked; then Open
/// in Apple Music is the prominent one. It is too under the last song of a
/// Mac that's closed or out of reach, where it's all there is to do (19
/// December 2026, from review). Under the song of a Mac that answers, with
/// nothing to continue, it stays a link: the Mac's controls are right there.
/// The song shown is the one that leads Home, or the other device's in its
/// own sheet (`make(_:for:)`).
public struct ContinueOptions: Equatable, Sendable {
    /// What the choice is made from.
    public struct Context: Sendable {
        public var listening: ListeningState
        /// The Mac's state is current, so it can be asked to play.
        public var macIsLive: Bool
        /// Why the Mac can't be asked now, in a few words.
        public var macAwayReason: String?
        /// The Mac said it went away, and why: asleep, its last song can
        /// still continue here, as it can't be playing (review §11).
        public var macAway: MacAway?
        /// Continue Listening can't work in either direction (set up on the
        /// Mac, reconnect, or allow Apple Music here).
        public var blocked: Bool
        /// Apple Music here can't play the Mac's song (no subscription).
        public var needsAppleMusic: Bool
        /// The Mac's song can be continued here at all.
        public var canContinueOnPhone: Bool
        /// The Mac's song has no catalogue ID: it's looked up here first.
        public var macSongHasNoCatalogID: Bool
        /// The Mac's queue has the iPhone's song, so the Mac skips to it.
        public var macQueueHasPhoneSong: Bool
        /// Nothing has been continued from this iPhone yet, so what Continue
        /// does is said in full (`explanations`).
        public var isFirstTime: Bool

        public init(listening: ListeningState, macIsLive: Bool, macAwayReason: String? = nil, macAway: MacAway? = nil, blocked: Bool = false,
                    needsAppleMusic: Bool = false, canContinueOnPhone: Bool = true, macSongHasNoCatalogID: Bool = false,
                    macQueueHasPhoneSong: Bool = false, isFirstTime: Bool = false) {
            self.listening = listening
            self.macIsLive = macIsLive
            self.macAwayReason = macAwayReason
            self.macAway = macAway
            self.blocked = blocked
            self.needsAppleMusic = needsAppleMusic
            self.canContinueOnPhone = canContinueOnPhone
            self.macSongHasNoCatalogID = macSongHasNoCatalogID
            self.macQueueHasPhoneSong = macQueueHasPhoneSong
            self.isFirstTime = isFirstTime
        }
    }

    /// The buttons, in order.
    public var actions: [ContinueAction]
    /// Shown greyed: Continue on Mac while the Mac can't be asked.
    public var unavailable: Set<ContinueAction>
    /// The one drawn prominent: Continue, if it can be used; otherwise Open
    /// in Apple Music, except under the song of a Mac that answers.
    public var prominent: ContinueAction?
    /// What each will do, in full, for VoiceOver; none for Open in Apple Music.
    public var captions: [ContinueAction: String]
    /// The words shown with Continue: only what the button doesn't already
    /// say (19 December 2026, from review). That's a song that would be
    /// replaced and what will pause, why the Mac can't be asked, or that the
    /// Mac may play the song another way; and, until something has been
    /// continued once, all of it.
    public var explanations: [ContinueAction: String]
    /// The question before a hand-over that would stop a different song
    /// playing at its destination; nil for every other.
    public var confirmations: [ContinueAction: Confirmation]

    public struct Confirmation: Equatable, Sendable {
        public var title: String
        public var button: String
    }

    public func isEnabled(_ action: ContinueAction) -> Bool { !unavailable.contains(action) }

    /// The buttons for `device`'s song, or with none, the song that leads.
    public static func make(_ context: Context, for device: ListeningDevice? = nil) -> ContinueOptions {
        let listening = context.listening
        guard let shown = device.map(listening.session) ?? listening.primarySession else {
            return ContinueOptions(actions: [], unavailable: [], prominent: nil, captions: [:], explanations: [:], confirmations: [:])
        }
        let macPlaying = listening.mac?.isPlaying == true
        let phonePlaying = listening.iPhone?.isPlaying == true

        var actions: [ContinueAction] = []
        var unavailable: Set<ContinueAction> = []
        switch shown.device {
        case .mac:
            if offersMacToPhone(context, phonePlaying: phonePlaying) { actions.append(.macToPhone) }
            // Apple Music, wherever the Mac's song is shown (19 December 2026).
            actions.insert(.openMusic, at: 0)
        case .iPhone:
            // Any Apple Music song can go to the Mac: one its queue doesn't
            // have goes as its station. Not a song of this iPhone's own.
            if !context.blocked, shown.track.catalogID != nil {
                actions.append(.phoneToMac)
                if !context.macIsLive { unavailable.insert(.phoneToMac) }
            }
            // Apple Music, wherever this iPhone's song is shown, playing or
            // paused (14 December 2026, from review: it was only while it
            // played).
            actions.insert(.openMusic, at: 0)
        }
        let prominent = actions.first { $0 != .openMusic && !unavailable.contains($0) }
            ?? (shown.device == .iPhone || !context.macIsLive ? actions.first { !unavailable.contains($0) } : nil)

        var captions: [ContinueAction: String] = [:]
        for action in actions {
            if let caption = caption(for: action, context: context, macPlaying: macPlaying, phonePlaying: phonePlaying) {
                captions[action] = caption
            }
        }
        var confirmations: [ContinueAction: Confirmation] = [:]
        for action in actions {
            if let confirmation = confirmation(for: action, listening: listening) { confirmations[action] = confirmation }
        }
        var explanations: [ContinueAction: String] = [:]
        for action in actions {
            if let words = explanation(for: action, context: context, caption: captions[action], replaces: confirmations[action] != nil,
                                       macPlaying: macPlaying, phonePlaying: phonePlaying) { explanations[action] = words }
        }
        return ContinueOptions(actions: actions, unavailable: unavailable, prominent: prominent, captions: captions,
                               explanations: explanations, confirmations: confirmations)
    }

    /// The Mac's song can move here: not when this iPhone already plays it.
    /// With the Mac away, only when it's asleep: then its last song plays
    /// here from where it stopped. Closed, or lost, it may still be playing,
    /// and it couldn't be paused (review §11).
    private static func offersMacToPhone(_ context: Context, phonePlaying: Bool) -> Bool {
        guard !context.blocked, !context.needsAppleMusic, context.macIsLive || context.macAway == .asleep,
              context.canContinueOnPhone, let mac = context.listening.mac else { return false }
        return !(phonePlaying && context.listening.iPhone?.track.isSameSong(as: mac.track) == true)
    }

    /// What will happen, as the hand-over will do it: what moves, from
    /// where, and what pauses or is replaced. "Will pause" only when the
    /// other side plays (23 November 2026). "This song", the one above, so
    /// Continue on Mac under the iPhone's song can't be read as playing the
    /// Mac's own paused song (review §4).
    static func caption(for action: ContinueAction, context: Context, macPlaying: Bool, phonePlaying: Bool) -> String? {
        switch action {
        case .macToPhone:
            // On a line of its own (19 December 2026, from review).
            let macWillPause = macPlaying ? "\nYour Mac will pause." : ""
            if !context.macIsLive {
                return "Your Mac is asleep. This song plays here from where it stopped."
                    + (phonePlaying ? " It replaces what’s playing on this \(ThisDevice.name)." : "")
            }
            if phonePlaying { return "Replaces what’s playing on this \(ThisDevice.name)." + macWillPause }
            return (context.macSongHasNoCatalogID
                ? "Finds this song in Apple Music and plays it here from the same point."
                : "Plays this song here from the same point.")
                + macWillPause
        case .phoneToMac:
            if !context.macIsLive { return context.macAwayReason ?? "Your Mac isn’t available right now." }
            let iPhoneWillPause = phonePlaying ? "\nYour \(ThisDevice.name) will pause." : ""
            if macPlaying { return "Replaces what’s playing on your Mac." + iPhoneWillPause }
            return context.macQueueHasPhoneSong
                ? "Plays this song on your Mac from the same point." + iPhoneWillPause
                : "Plays this song on your Mac. If your Mac can’t play this playlist or album, it plays the song’s station." + iPhoneWillPause
        // Leaves for Apple Music: the button says so (review §4).
        case .openMusic: return nil
        }
    }

    /// Which of a caption's words show on screen (`explanations`).
    private static func explanation(for action: ContinueAction, context: Context, caption: String?, replaces: Bool,
                                    macPlaying: Bool, phonePlaying: Bool) -> String? {
        switch action {
        case .openMusic: return nil
        case .macToPhone:
            // The Mac's card, with the song, has said it's asleep.
            if !context.macIsLive {
                return "This song plays here from where it stopped."
                    + (phonePlaying ? "\nIt replaces what’s playing on this \(ThisDevice.name)." : "")
            }
            return replaces || context.isFirstTime ? caption : nil
        case .phoneToMac:
            if !context.macIsLive || replaces || context.isFirstTime { return caption }
            return macPlaying || context.macQueueHasPhoneSong ? nil
                : "If your Mac can’t play this playlist or album,\nit plays the song’s station."
        }
    }

    /// Whether moving the other device's song to `destination` would stop
    /// a different song playing there: Home asks first, and a widget's
    /// Continue opens Home to ask rather than replace it (14 December 2026).
    public static func replacesPlaying(at destination: ListeningDevice, in listening: ListeningState) -> Bool {
        confirmation(for: destination == .iPhone ? .macToPhone : .phoneToMac, listening: listening) != nil
    }

    /// Only a hand-over that would stop a different song already playing
    /// at its destination asks first (review §9). Every other is at once.
    static func confirmation(for action: ContinueAction, listening: ListeningState) -> Confirmation? {
        guard let destination = action.destination, let moving = listening.session(destination.other),
              let there = listening.session(destination), there.isPlaying, !there.track.isSameSong(as: moving.track) else { return nil }
        let place = destination == .iPhone ? "this \(ThisDevice.name)" : "your Mac"
        return Confirmation(title: "Replace “\(there.track.title)” on \(place) with “\(moving.track.title)”?", button: action.title)
    }
}
