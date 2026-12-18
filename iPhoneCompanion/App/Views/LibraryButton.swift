import SwiftUI

/// What the Add to Library control shows (7 December 2026).
enum LibraryControlState: Equatable {
    /// Not in the library, and it can be added.
    case available
    /// Not looked up yet.
    case checking
    case adding
    /// Added just now.
    case added
    case inLibrary
    /// It can't be added: no Apple Music access, Sync Library off, or a song
    /// Apple Music doesn't have.
    case unavailable

    var canTap: Bool { self == .available }
    var isInLibrary: Bool { self == .added || self == .inLibrary }
}

/// Add to Library, beside the Mac's song on Home, where Apple Music has its
/// own song action (7 December 2026; it was in the song's ••• menu). A +,
/// then a checkmark, in one fixed 44-point square, so nothing moves as it
/// changes. It only ever adds: a song in the library shows a checkmark that
/// isn't a button, so a tap can't remove it.
///
/// 8 December 2026: smaller and lighter, as Apple Music's star is beside its
/// title: a 21-point glyph at 92%, with no container. The glyph sits on the
/// right margin, as the speaker and the chevron below do, and its 44-point
/// square runs past it. The +, the checkmark and the spinner share one
/// centre, so nothing shifts as it changes.
struct LibraryButton: View {
    let state: LibraryControlState
    let action: () -> Void
    /// In a glass circle this wide, centred, with the same glyph as its
    /// round neighbours: an iPhone on its side (14 December 2026). Without
    /// one, the glyph sits at the trailing edge, as in the song's row.
    var circle: CGFloat? = nil
    /// The glyph at the usual text size.
    static let glyph: CGFloat = 21
    @ScaledMetric(relativeTo: .title3) private var scaledGlyph: CGFloat = LibraryButton.glyph
    /// Grows with the text, not past 26.
    private var glyphSize: CGFloat { min(scaledGlyph, 26) }

    var body: some View {
        Group {
            if state.canTap {
                Button(action: action) { mark }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add to Library")
            } else {
                mark
                    .accessibilityElement()
                    .accessibilityLabel(state.isInLibrary ? "In Library" : "Add to Library")
                    .accessibilityValue(state == .adding ? "Adding" : state.isInLibrary ? "" : "Unavailable")
            }
        }
        .foregroundStyle(.primary)
        .animation(.smooth(duration: 0.25), value: state)
        .padding(.trailing, circle == nil ? -(22 - glyphSize / 2) : 0)
    }

    private var mark: some View {
        ZStack {
            if state == .adding {
                // The system's grey spinner all but vanished over dark
                // artwork: tinted with the text's colour, it shows.
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                    .tint(Color.primary)
                    .opacity(0.92)
                    .transition(.opacity)
            } else {
                Image(systemName: state.isInLibrary ? "checkmark" : "plus")
                    .font(circle == nil ? .system(size: glyphSize, weight: .medium) : .body.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                    // Checking, or unavailable: there, but it can't be tapped.
                    .opacity(state == .checking || state == .unavailable ? 0.3 : 0.92)
                    .transition(.opacity)
            }
        }
        .frame(width: circle ?? 44, height: circle ?? 44)
        .background {
            if circle != nil { Circle().fill(.clear).glassEffect(.regular, in: .circle) }
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(.rect)
    }
}

/// What Add to Library says when it finishes: a capsule, a tap felt and
/// spoken; or an alert when it failed. Home and the Queue both have the +,
/// and only the one in front says it, so nothing comes twice and nothing
/// hides under the Queue (8 December 2026). A failure that lands while the
/// Queue is opening can go unsaid, and the + then stays a +: seen only with
/// a debug hook that fails an add at that moment (9 December 2026). A
/// failure with the Queue open shows there, and not again on Home.
struct LibraryFeedback: ViewModifier {
    let songActions: SongActions
    let isInFront: Bool

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if isInFront, let confirmation = songActions.confirmation {
                    ConfirmationCapsule(text: confirmation)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.smooth(duration: 0.35), value: songActions.confirmation)
            .sensoryFeedback(.success, trigger: songActions.confirmation) { _, new in isInFront && new != nil }
            // Said aloud too: VoiceOver doesn't read the capsule on its own.
            .onChange(of: songActions.confirmation) { _, new in
                if isInFront, let new { AccessibilityNotification.Announcement(new).post() }
            }
            .alert(LibraryChoiceSheet.failedTitle, isPresented: failed) {
                Button("OK") { songActions.dismissFailure() }
            } message: {
                Text(songActions.failureText)
            }
    }

    private var failed: Binding<Bool> {
        Binding(get: { isInFront && songActions.failure != nil },
                set: { if !$0 { songActions.dismissFailure() } })
    }
}

/// A short confirmation at the foot of Home, as Apple Music shows one.
struct ConfirmationCapsule: View {
    let text: String
    /// A checkmark for what was done; the song's links say what wasn't.
    var symbol = "checkmark"

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: .capsule)
            .accessibilityAddTraits(.isStaticText)
    }
}
