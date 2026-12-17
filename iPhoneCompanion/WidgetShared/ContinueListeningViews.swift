import StandByKit
import SwiftUI
import UIKit
import WidgetKit

// The Continue Listening widget's views (22 November 2026; refined 13
// December 2026 against Apple Music's widget, `WidgetDesign`). Shared so the
// app can draw them for review (`-widgetPreview`, development builds).

/// One moment of either widget: the snapshot as it stood, and how it's drawn
/// at `date` (a timeline carries an entry for each moment the picture ages).
struct MusicWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
    let artwork: UIImage?
    let tint: ArtworkTint?
    /// Up Next's covers, by the song's place in it: the large size only.
    let queueCovers: [Int: UIImage]
    /// Continue Listening only (14 December 2026): this iPhone's session as
    /// Second Chair last saw it, its cover and colour, and which session led
    /// last in the app, for when the times can't tell.
    let phone: PhoneSnapshot?
    let phoneArtwork: UIImage?
    let phoneTint: ArtworkTint?
    let previousPrimary: ListeningDevice?

    var phase: WidgetPhase { snapshot.phase(at: date) }
    /// The Mac's Up Next, only while it's current (`WidgetSnapshot.upNext(at:)`).
    var upNext: WidgetUpNext? { snapshot?.upNext(at: date) }
    var note: WidgetNote? { snapshot?.note(at: date) }
    var hasSong: Bool { snapshot?.title != nil || phoneLeads }

    /// Both sessions as the widget can tell them at `date`, and which leads.
    var listening: ListeningState {
        ListeningPrimary.widgetState(mac: snapshot, phone: phone, at: date, previous: previousPrimary)
    }

    /// This iPhone's session is the one to show.
    var phoneLeads: Bool { phone != nil && listening.primary == .iPhone }
    /// The leading session's colour, for the background.
    var shownTint: ArtworkTint? { phoneLeads ? phoneTint : tint }

    init(date: Date, snapshot: WidgetSnapshot?, artwork: UIImage?, tint: ArtworkTint?, queueCovers: [Int: UIImage] = [:],
         phone: PhoneSnapshot? = nil, phoneArtwork: UIImage? = nil, phoneTint: ArtworkTint? = nil,
         previousPrimary: ListeningDevice? = nil) {
        self.date = date
        self.snapshot = snapshot
        self.artwork = artwork
        self.tint = tint
        self.queueCovers = queueCovers
        self.phone = phone
        self.phoneArtwork = phoneArtwork
        self.phoneTint = phoneTint
        self.previousPrimary = previousPrimary
    }

    /// Reads the cover and its colour for `snapshot`, and with `upNext`, the
    /// covers of the songs after it; with `includesPhone`, this iPhone's
    /// session and its cover too.
    init(date: Date, snapshot: WidgetSnapshot?, upNext: Bool = false, includesPhone: Bool = false) {
        let imagery = WidgetImagery.load(artworkID: snapshot?.artworkID)
        let covers = upNext ? WidgetImagery.queueCovers(for: snapshot?.upNext) : [:]
        let phone = includesPhone ? PhoneSnapshot.load() : nil
        let phoneImagery: (image: UIImage?, tint: ArtworkTint?) = phone.map(WidgetImagery.phone) ?? (nil, nil)
        self.init(date: date, snapshot: snapshot, artwork: imagery.image, tint: imagery.tint, queueCovers: covers,
                  phone: phone, phoneArtwork: phoneImagery.image, phoneTint: phoneImagery.tint,
                  previousPrimary: includesPhone ? ListeningPrimary.load() : nil)
    }

    /// The same pictures at a later moment.
    func at(_ later: Date) -> MusicWidgetEntry {
        MusicWidgetEntry(date: later, snapshot: snapshot, artwork: artwork, tint: tint, queueCovers: queueCovers,
                         phone: phone, phoneArtwork: phoneArtwork, phoneTint: phoneTint, previousPrimary: previousPrimary)
    }

    static var placeholder: MusicWidgetEntry {
        let now = Date()
        return MusicWidgetEntry(
            date: now,
            snapshot: WidgetSnapshot(macName: "Mac", title: "Low Sun", artist: "Drift Hotel", album: "Breakwater",
                                     artworkID: "mock-art-low-sun", macPlaying: true, updatedAt: now,
                                     elapsed: 30, capturedAt: now, duration: 214, canGoNext: true, canGoPrevious: true,
                                     upNext: demoUpNext(after: "Low Sun", artist: "Drift Hotel")),
            upNext: true)
    }

    /// The demo's songs after one of them, for the gallery and for review.
    static func demoUpNext(after title: String, artist: String) -> WidgetUpNext {
        let tracks = MockLibrary.standard.tracks
        let start = (tracks.firstIndex { $0.title == title } ?? 0) + 1
        let songs = (0..<WidgetUpNext.shown).map { offset in
            let track = tracks[(start + offset) % tracks.count]
            return WidgetUpNext.Song(position: offset, title: track.title, artist: track.artist)
        }
        return WidgetUpNext(afterTitle: title, afterArtist: artist, songs: songs, takesCommands: true)
    }

    /// The title when there's no song, and, in the small size, the line
    /// under it (the medium has the state's capitals above instead).
    var emptyTitle: String { phase == .notPaired ? "Pair with Mac" : "Not Playing" }
    var emptySubtitle: String { phase.label }
}

typealias ContinueListeningEntry = MusicWidgetEntry

struct ContinueListeningView: View {
    let entry: MusicWidgetEntry
    /// Set when drawn outside a widget, for review.
    var familyOverride: WidgetFamily?
    @Environment(\.widgetFamily) private var environmentFamily
    private var family: WidgetFamily { familyOverride ?? environmentFamily }

    private var snapshot: WidgetSnapshot? { entry.snapshot }
    private var phase: WidgetPhase { entry.phase }
    /// This iPhone's session, when it's the one shown.
    private var iPhone: DeviceSession? { entry.phoneLeads ? entry.listening.iPhone : nil }
    private var shownArtwork: UIImage? { iPhone == nil ? entry.artwork : entry.phoneArtwork }
    /// The Mac's last song, greyed, once it went to the iPhone: only when the
    /// iPhone's own session isn't known to show instead.
    private var greyed: Bool { iPhone == nil && phase == .onIPhone }
    private var shownTitle: String { iPhone?.track.title ?? snapshot?.title ?? entry.emptyTitle }
    private var shownArtist: String { iPhone?.track.artist ?? snapshot?.artist ?? "" }
    private var shownLabel: String { iPhone?.label ?? phase.label }

    var body: some View {
        Group {
            if family == .systemMedium { medium } else { small }
        }
        .dynamicTypeSize(...WidgetDesign.largestType)
    }

    // MARK: Small

    private var small: some View {
        GeometryReader { proxy in
            let side = (proxy.size.height * WidgetDesign.smallArtworkShare).rounded()
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    WidgetArtwork(image: shownArtwork, side: side, greyed: greyed)
                        .invalidatableContent()
                    Spacer(minLength: 4)
                    WidgetDeviceSymbol(phase: phase, iPhone: iPhone)
                        .invalidatableContent()
                }
                Spacer(minLength: 2)
                VStack(alignment: .leading, spacing: 0) {
                    Text(shownTitle)
                        .font(WidgetDesign.smallTitle)
                        .foregroundStyle(WidgetDesign.primary)
                    secondaryLine(font: WidgetDesign.smallSubtitle)
                }
                .lineLimit(1)
                .invalidatableContent()
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilityText)
                if entry.hasSong {
                    Spacer(minLength: 2)
                    button
                        .frame(height: WidgetDesign.buttonHeight)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Medium

    private var medium: some View {
        GeometryReader { proxy in
            HStack(alignment: .top, spacing: WidgetDesign.columnSpacing) {
                WidgetArtwork(image: shownArtwork, side: proxy.size.height, greyed: greyed)
                    .invalidatableContent()
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        WidgetDeviceSymbol(phase: phase, iPhone: iPhone)
                            .invalidatableContent()
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 0) {
                        stateLine
                        Text(shownTitle)
                            .font(WidgetDesign.mediumTitle)
                            .foregroundStyle(WidgetDesign.primary)
                        if entry.hasSong {
                            Text(shownArtist)
                                .font(WidgetDesign.mediumSubtitle)
                                .foregroundStyle(WidgetDesign.secondary)
                        }
                    }
                    .lineLimit(1)
                    .invalidatableContent()
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(accessibilityText)
                    if entry.hasSong {
                        button
                            .frame(height: WidgetDesign.buttonHeight)
                            .padding(.top, WidgetDesign.buttonGap)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Parts

    /// The medium size's capitals: where the music is, as Home says it, or a
    /// button's note for a moment.
    @ViewBuilder private var stateLine: some View {
        if let note = entry.note {
            WidgetNoteText(note: note, font: WidgetDesign.label)
                .textCase(.uppercase)
        } else if let away = awayReason {
            // The reason the button opens Second Chair, with little weight.
            ViewThatFits(in: .horizontal) {
                stateText("\(shownLabel) · \(away)")
                stateText(shownLabel)
            }
        } else {
            stateText(shownLabel)
        }
    }

    private func stateText(_ text: String) -> some View {
        Text(text)
            .font(WidgetDesign.label)
            .textCase(.uppercase)
            .foregroundStyle(WidgetDesign.secondary)
            .lineLimit(1)
    }

    /// Why the button is Try Again rather than Continue on Mac. (The Mac's
    /// own song says so already: "Mac unavailable".)
    private var awayReason: String? {
        guard iPhone != nil, case .checkMac(let away)? = buttonKind else { return nil }
        return away == .asleep ? "Mac asleep" : "Mac unavailable"
    }

    /// The small size's second line: the artist, as Apple Music's has. The
    /// device symbol says where the music is; this says so in words only
    /// when the Mac's state is no longer known, or a button has a note.
    @ViewBuilder private func secondaryLine(font: Font) -> some View {
        if let note = entry.note {
            WidgetNoteText(note: note, font: font)
        } else {
            Text(smallSecondary)
                .font(font)
                .foregroundStyle(WidgetDesign.secondary)
        }
    }

    private var smallSecondary: String {
        if let awayReason { return awayReason }
        if let iPhone { return iPhone.isLive ? iPhone.track.artist : iPhone.label }
        guard let snapshot, snapshot.title != nil else { return entry.emptySubtitle }
        switch phase {
        case .lastKnown, .macAway: return phase.label
        default: return snapshot.artist ?? ""
        }
    }

    private var accessibilityText: String {
        if let iPhone { return [iPhone.label, iPhone.track.title, iPhone.track.artist].joined(separator: ", ") }
        guard let snapshot, let title = snapshot.title else { return "\(entry.emptyTitle), \(entry.emptySubtitle)" }
        return [phase.label, title, snapshot.artist].compactMap { $0 }.joined(separator: ", ")
    }

    /// What the button does (14 December 2026, review §10).
    enum ButtonKind: Equatable {
        /// The iPhone's song, to the Mac.
        case continueOnMac(ListeningTrack)
        /// The Mac's song, here.
        case continueOnIPhone(ListeningTrack?)
        /// The Mac is known to be away: Try Again checks it, as the Mac's
        /// own widget does, rather than a Continue that can't work.
        case checkMac(MacAway)
        /// No song can be named for a Continue: Second Chair opens.
        case open
        /// Continue toward a device playing a different song: Home opens
        /// and asks before replacing it (14 December 2026). Drawn as Continue.
        case review(to: ListeningDevice, ListeningTrack?)
    }

    /// Continue, toward the device the music isn't on, with the song shown,
    /// which moves or nothing does (14 December 2026). Where that can't work
    /// (review §10–11):
    /// - Try Again for the iPhone's song with the Mac heard to be away in
    ///   the last 15 minutes (after that it may be back, and Continue
    ///   tries), and for the Mac's song with the Mac closed or lost: it may
    ///   still be playing, and couldn't be paused. Asleep, it continues here,
    ///   as on Home;
    /// - Open for the Mac's last song once it went to the iPhone, with no
    ///   iPhone session to name (before, a greyed Continue on Mac with no
    ///   song): Second Chair reads Apple Music here again.
    ///
    /// Toward a device known to play a different song, Continue opens Home,
    /// which asks first (14 December 2026). If the widget doesn't know, the
    /// hand-over itself checks, and declines rather than replace it.
    var buttonKind: ButtonKind? {
        guard entry.hasSong else { return nil }
        if let iPhone {
            if case .away(let away) = snapshot?.macAvailability(at: entry.date) { return .checkMac(away) }
            if ContinueOptions.replacesPlaying(at: .mac, in: entry.listening) { return .review(to: .mac, iPhone.track) }
            return .continueOnMac(iPhone.track)
        }
        if phase == .onIPhone { return .open }
        if case .macAway(let away) = phase, away != .asleep { return .checkMac(away) }
        let track = snapshot.flatMap { snapshot in
            snapshot.title.map { ListeningTrack(title: $0, artist: snapshot.artist ?? "", album: snapshot.album ?? "",
                                                duration: snapshot.duration.flatMap { $0 > 0 ? $0 : nil }) }
        }
        if ContinueOptions.replacesPlaying(at: .iPhone, in: entry.listening) { return .review(to: .iPhone, track) }
        return .continueOnIPhone(track)
    }

    @ViewBuilder private var button: some View {
        switch buttonKind {
        case .continueOnMac(let track)?:
            Button(intent: WidgetContinueOnMacIntent(expecting: track)) {
                pill("laptopcomputer", full: "Continue", short: "Continue")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Continue on Mac")
        case .continueOnIPhone(let track)?:
            Button(intent: WidgetContinueOnIPhoneIntent(expecting: track)) {
                pill(ThisDevice.symbol, full: "Continue", short: "Continue")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Continue on \(ThisDevice.name)")
        case .checkMac(let away)?:
            Button(intent: MacCheckAgainIntent()) {
                pill("arrow.clockwise", full: "Try Again", short: "Try Again")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Check the Mac again")
            .accessibilityHint(away == .asleep ? "Your Mac is asleep." : "Your Mac isn’t available.")
        case .review(let device, let track)?:
            Button(intent: WidgetReviewContinueIntent(to: device, expecting: track)) {
                pill(device == .mac ? "laptopcomputer" : ThisDevice.symbol, full: "Continue", short: "Continue")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(device == .mac ? "Continue on Mac" : "Continue on \(ThisDevice.name)")
            .accessibilityHint("Opens Second Chair to confirm replacing what’s playing.")
        case .open?:
            Button(intent: WidgetOpenAppIntent()) {
                pill("arrow.up.forward.app", full: "Open Second Chair", short: "Open")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open Second Chair")
        case nil:
            Color.clear
        }
    }

    /// The medium size has room for a few more words ("Open Second Chair").
    /// Continue keeps to one word with the destination's glyph in both
    /// sizes, as Music's Play, and VoiceOver says where (review §10, 14
    /// December 2026): beside the cover, "Continue on Mac" fitted only
    /// without its glyph, and "Continue on iPhone" is longer still.
    @ViewBuilder private func pill(_ symbol: String, full: String, short: String) -> some View {
        if family == .systemMedium {
            ViewThatFits(in: .horizontal) {
                WidgetPillLabel(symbol: symbol, text: full)
                WidgetPillLabel(symbol: symbol, text: short)
            }
        } else {
            ViewThatFits(in: .horizontal) {
                WidgetPillLabel(symbol: symbol, text: short)
                WidgetPillLabel(symbol: symbol, text: "Open")
            }
        }
    }
}
