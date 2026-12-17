import MediaPlayer
import SwiftUI

/// This iPhone's volume in Home's player (14 December 2026): the system's
/// own slider (`MPVolumeView`), the one way iOS lets an app offer it, drawn
/// as the Mac's `VolumeRow` is: a thumbless line between two speakers. The
/// hardware buttons move it too.
struct SystemVolumeRow: View {
    @ScaledMetric(relativeTo: .caption) private var speakerSize: CGFloat = 14

    var body: some View {
        HStack(spacing: 14) {
            speaker("speaker.fill")
            SystemVolumeSlider()
                .frame(height: 32)
            speaker("speaker.wave.3.fill")
        }
    }

    private func speaker(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: min(speakerSize, 22), weight: .medium))
            .foregroundStyle(.primary.opacity(0.62))
            // Pictures: VoiceOver adjusts the system's slider itself.
            .accessibilityHidden(true)
    }
}

/// `MPVolumeView`, its slider in the Mac row's colours and thickness. Its
/// thumb is clear but keeps a finger's size, so the line's end can still be
/// dragged.
private struct SystemVolumeSlider: UIViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme

    func makeUIView(context: Context) -> MPVolumeView {
        let view = CentredVolumeView(frame: .zero)
        view.setVolumeThumbImage(Self.clearThumb, for: .normal)
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        // As `ThumblessTrack`: the primary colour, filled at 85%, the rest at 28%.
        let ink: UIColor = colorScheme == .dark ? .white : .black
        view.setMinimumVolumeSliderImage(Self.line(ink.withAlphaComponent(0.85)), for: .normal)
        view.setMaximumVolumeSliderImage(Self.line(ink.withAlphaComponent(0.28)), for: .normal)
    }

    private static let thickness: CGFloat = 7

    /// A stretchable rounded line, `thickness` tall.
    private static func line(_ color: UIColor) -> UIImage {
        let side = thickness
        let image = UIGraphicsImageRenderer(size: CGSize(width: side + 2, height: side)).image { _ in
            color.setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: side + 2, height: side), cornerRadius: side / 2).fill()
        }
        let cap = side / 2
        return image.resizableImage(withCapInsets: UIEdgeInsets(top: 0, left: cap, bottom: 0, right: cap))
    }

    private static let clearThumb: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 28, height: 28)).image { _ in }
}

/// The slider level with the speakers: `MPVolumeView` draws it at the top of
/// its frame, so it sat above them (14 December 2026, from review, seen on
/// the iPhone; the Simulator draws no slider).
private final class CentredVolumeView: MPVolumeView {
    override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect {
        let rect = super.volumeSliderRect(forBounds: bounds)
        return CGRect(x: rect.minX, y: bounds.midY - rect.height / 2, width: rect.width, height: rect.height)
    }
}
