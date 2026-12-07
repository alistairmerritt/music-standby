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
struct LibraryButton: View {
    let state: LibraryControlState
    let action: () -> Void
    /// Apple Music's star beside the title is about 21 points tall, in white.
    @ScaledMetric(relativeTo: .title3) private var size: CGFloat = 24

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
    }

    private var mark: some View {
        ZStack {
            if state == .adding {
                // The system's grey spinner all but vanished over dark
                // artwork: tinted with the text's colour, it shows.
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(Color.primary)
                    .transition(.opacity)
            } else {
                Image(systemName: state.isInLibrary ? "checkmark" : "plus")
                    .font(.system(size: min(size, 32), weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                    // Checking, or unavailable: there, but it can't be tapped.
                    .opacity(state == .checking || state == .unavailable ? 0.35 : 1)
                    .transition(.opacity)
            }
        }
        .frame(width: 44, height: 44)
        .contentShape(.rect)
    }
}

/// A short confirmation at the foot of Home, as Apple Music shows one.
struct ConfirmationCapsule: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "checkmark")
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: .capsule)
            .accessibilityAddTraits(.isStaticText)
    }
}
