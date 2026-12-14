import Foundation

/// One of Home's Continue Listening buttons (14 December 2026, adaptive
/// listening; moved here to be tested, 14 December 2026). Each acts on the
/// song Home shows above it, the session that leads.
public enum ContinueAction: String, Hashable, Sendable, CaseIterable {
    /// Continue on iPhone under the Mac's song: that song moves here.
    case macToPhone
    /// Continue on Mac under this iPhone's song: that song moves to the Mac.
    case phoneToMac
    /// Continue on Mac under the Mac's own paused song: it plays on there.
    case resumeMac
    /// Continue on iPhone under this iPhone's paused song: it plays on here.
    case resumePhone
    /// Open Apple Music, where the iPhone's song has its controls.
    case openMusic

    /// Where a hand-over takes the music; nil for the others.
    public var destination: ListeningDevice? {
        switch self {
        case .macToPhone: .iPhone
        case .phoneToMac: .mac
        case .resumeMac, .resumePhone, .openMusic: nil
        }
    }

    /// The device the song plays on afterwards; nil for Open Apple Music.
    public var playsOn: ListeningDevice? {
        switch self {
        case .macToPhone, .resumePhone: .iPhone
        case .phoneToMac, .resumeMac: .mac
        case .openMusic: nil
        }
    }

    public var title: String {
        switch self {
        case .macToPhone, .resumePhone: "Continue on \(ThisDevice.name)"
        case .phoneToMac, .resumeMac: "Continue on Mac"
        case .openMusic: "Open Apple Music"
        }
    }

    /// The device alone, under the both-paused heading "Continue on".
    public var shortTitle: String {
        switch playsOn {
        case .iPhone?: ThisDevice.name
        case .mac?: "Mac"
        case nil: title
        }
    }

    public var workingTitle: String {
        switch self {
        case .macToPhone, .resumePhone: "Continuing on \(ThisDevice.name)…"
        case .phoneToMac, .resumeMac: "Continuing on Mac…"
        case .openMusic: title
        }
    }

    public var symbol: String {
        switch self {
        case .macToPhone, .resumePhone: ThisDevice.symbol
        case .phoneToMac, .resumeMac: "laptopcomputer"
        case .openMusic: "arrow.up.forward"
        }
    }
}

/// Which of Home's Continue Listening buttons show, in what order, which
/// one is prominent, and the words under them (14 December 2026, adaptive
/// listening review §4, §6, §8–9).
///
/// - Under the Mac's song: Continue on iPhone moves it here; while the Mac
///   is paused, Continue on Mac plays it on there.
/// - Under this iPhone's song: Continue on Mac moves it to the Mac; Open
///   Apple Music while it plays, or Continue on iPhone while it's paused.
///
/// Moving the song comes first and is prominent. Continue on Mac under the
/// iPhone's song waits, quiet and greyed with its reason, while the Mac
/// can't be asked; then the next button is the prominent one. With both
/// devices paused, the two are one choice ("Continue on" Mac or iPhone)
/// with one line of words.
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

        public init(listening: ListeningState, macIsLive: Bool, macAwayReason: String? = nil, macAway: MacAway? = nil, blocked: Bool = false,
                    needsAppleMusic: Bool = false, canContinueOnPhone: Bool = true, macSongHasNoCatalogID: Bool = false,
                    macQueueHasPhoneSong: Bool = false) {
            self.listening = listening
            self.macIsLive = macIsLive
            self.macAwayReason = macAwayReason
            self.macAway = macAway
            self.blocked = blocked
            self.needsAppleMusic = needsAppleMusic
            self.canContinueOnPhone = canContinueOnPhone
            self.macSongHasNoCatalogID = macSongHasNoCatalogID
            self.macQueueHasPhoneSong = macQueueHasPhoneSong
        }
    }

    /// The buttons, in order.
    public var actions: [ContinueAction]
    /// Shown greyed: Continue on Mac while the Mac can't be asked.
    public var unavailable: Set<ContinueAction>
    /// The one drawn prominent: the first that can be used.
    public var prominent: ContinueAction?
    /// Both devices paused on the song shown: the two are one choice.
    public var isPair: Bool
    /// The words under each button; none for Open Apple Music.
    public var captions: [ContinueAction: String]
    /// For the pair, one line under both.
    public var pairCaption: String?
    /// The question before a hand-over that would stop a different song
    /// playing at its destination; nil for every other.
    public var confirmations: [ContinueAction: Confirmation]

    public struct Confirmation: Equatable, Sendable {
        public var title: String
        public var button: String
    }

    public func isEnabled(_ action: ContinueAction) -> Bool { !unavailable.contains(action) }

    public static func make(_ context: Context) -> ContinueOptions {
        let listening = context.listening
        guard let shown = listening.primarySession else {
            return ContinueOptions(actions: [], unavailable: [], prominent: nil, isPair: false, captions: [:], pairCaption: nil,
                                   confirmations: [:])
        }
        let macPlaying = listening.mac?.isPlaying == true
        let phonePlaying = listening.iPhone?.isPlaying == true

        var actions: [ContinueAction] = []
        var unavailable: Set<ContinueAction> = []
        switch shown.device {
        case .mac:
            if offersMacToPhone(context, phonePlaying: phonePlaying) { actions.append(.macToPhone) }
            if context.macIsLive, !shown.isPlaying { actions.append(.resumeMac) }
        case .iPhone:
            // Any Apple Music song can go to the Mac: one its queue doesn't
            // have goes as its station. Not a song of this iPhone's own.
            if !context.blocked, shown.track.catalogID != nil {
                actions.append(.phoneToMac)
                if !context.macIsLive { unavailable.insert(.phoneToMac) }
            }
            actions.append(shown.isPlaying ? .openMusic : .resumePhone)
        }
        let prominent = actions.first { !unavailable.contains($0) }
        // Both paused, and both buttons usable: one choice.
        let isPair = actions.count == 2 && unavailable.isEmpty && !macPlaying && !phonePlaying
            && Set(actions.compactMap(\.playsOn)).count == 2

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
        return ContinueOptions(actions: actions, unavailable: unavailable, prominent: prominent, isPair: isPair,
                               captions: captions, pairCaption: isPair ? pairCaption(shown: shown, context: context) : nil,
                               confirmations: confirmations)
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
            if !context.macIsLive {
                return "Your Mac is asleep. This song plays here from where it stopped."
                    + (phonePlaying ? " It replaces what’s playing on this \(ThisDevice.name)." : "")
            }
            if phonePlaying { return "Replaces what’s playing on this \(ThisDevice.name)." + (macPlaying ? " Your Mac will pause." : "") }
            return (context.macSongHasNoCatalogID
                ? "Finds this song in Apple Music and plays it here from the same point."
                : "Plays this song here from the same point.")
                + (macPlaying ? " Your Mac will pause." : "")
        case .phoneToMac:
            if !context.macIsLive { return context.macAwayReason ?? "Your Mac isn’t available right now." }
            let iPhoneWillPause = phonePlaying ? " Your \(ThisDevice.name) will pause." : ""
            if macPlaying { return "Replaces what’s playing on your Mac." + iPhoneWillPause }
            return context.macQueueHasPhoneSong
                ? "Plays this song on your Mac from the same point." + iPhoneWillPause
                : "Plays this song on your Mac. If your Mac can’t play this playlist or album, it plays the song’s station." + iPhoneWillPause
        case .resumeMac: return "Plays on your Mac from where it paused."
        case .resumePhone: return "Plays on this \(ThisDevice.name) from where it paused."
        // Leaves for Apple Music: the button says so (review §4).
        case .openMusic: return nil
        }
    }

    /// One line for both destinations, by how the cross-device one works.
    static func pairCaption(shown: DeviceSession, context: Context) -> String {
        switch shown.device {
        case .mac:
            return context.macSongHasNoCatalogID
                ? "Picks up from where it paused. This \(ThisDevice.name) finds the song in Apple Music first."
                : "Picks up from where it paused."
        case .iPhone:
            return context.macQueueHasPhoneSong
                ? "Picks up from where it paused."
                : "Picks up from where it paused. If your Mac can’t play this playlist or album, it plays the song’s station."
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
