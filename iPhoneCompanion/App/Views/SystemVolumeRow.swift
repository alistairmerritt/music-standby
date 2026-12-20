import AVFoundation
import MediaPlayer
import SwiftUI

/// This iPhone's volume in Home's player (14 December 2026): the system's
/// own slider (`MPVolumeView`), the one way iOS lets an app offer it, drawn
/// as the Mac's `VolumeRow` is: a thumbless line between two speakers. The
/// hardware buttons move it too.
struct SystemVolumeRow: View {
    /// iOS draws the slider only while this iPhone's volume can be set from
    /// here: not while the system's player is another device's with no
    /// volume of its own (Second Chair's own player for a Mac that's asleep),
    /// nor on a route whose volume is fixed (21 December 2026, from
    /// seen on an iPhone: two speakers with no line between them). Then the
    /// row is drawn greyed, whole, until the slider comes back.
    @State private var available = true

    var body: some View {
        VolumeLine(unavailable: !available) {
            // 32 points tall, to keep the slider easy to take hold of; 24 to
            // the eye, as the Mac's.
            SystemVolumeSlider(available: $available)
                .frame(height: 32)
                .padding(.vertical, -4)
                .overlay {
                    if !available {
                        Capsule().fill(Color.primary.opacity(0.12)).frame(height: ThumblessTrack.lightThickness)
                            .accessibilityHidden(true)
                    }
                }
        }
        .accessibilityElement(children: available ? .contain : .ignore)
        .accessibilityLabel(available ? "" : "Volume")
        .accessibilityValue(available ? "" : "Unavailable")
    }
}

/// `MPVolumeView`, its slider in the Mac row's colours and thickness. Its
/// thumb is clear but keeps a finger's size, so the line's end can still be
/// dragged.
private struct SystemVolumeSlider: UIViewRepresentable {
    @Binding var available: Bool
    @Environment(\.colorScheme) private var colorScheme

    func makeUIView(context: Context) -> MPVolumeView {
        let view = CentredVolumeView(frame: .zero)
        view.setVolumeThumbImage(Self.clearThumb, for: .normal)
        let binding = $available
        view.onAvailability = { shown in
            // Told during layout: change SwiftUI's state after it.
            Task { @MainActor in if binding.wrappedValue != shown { binding.wrappedValue = shown } }
        }
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        // As `ThumblessTrack` draws the Mac's volume.
        let ink: UIColor = colorScheme == .dark ? .white : .black
        view.setMinimumVolumeSliderImage(Self.line(ink.withAlphaComponent(ThumblessTrack.lightFill)), for: .normal)
        view.setMaximumVolumeSliderImage(Self.line(ink.withAlphaComponent(ThumblessTrack.lightRest)), for: .normal)
    }

    /// A stretchable rounded line.
    private static func line(_ color: UIColor) -> UIImage {
        let side = ThumblessTrack.lightThickness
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
///
/// It also says whether iOS is drawing the slider at all. iOS hides it, with
/// no notice to the app, whenever the volume can't be set from here; the
/// slider's own `isHidden` and `alpha` are the only sign, so they're watched,
/// and read again when the audio route changes.
private final class CentredVolumeView: MPVolumeView {
    var onAvailability: ((Bool) -> Void)?
    private var watching: [NSKeyValueObservation] = []
    private weak var watched: UISlider?
    private var routeObserver: NSObjectProtocol?

    override init(frame: CGRect) {
        super.init(frame: frame)
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil,
                                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setNeedsLayout() }
        }
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    deinit {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
    }

    override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect {
        let rect = super.volumeSliderRect(forBounds: bounds)
        return CGRect(x: rect.minX, y: bounds.midY - rect.height / 2, width: rect.width, height: rect.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let slider = subviews.lazy.compactMap { $0 as? UISlider }.first
        if slider !== watched {
            watched = slider
            watching = [slider?.observe(\.isHidden) { [weak self] _, _ in MainActor.assumeIsolated { self?.report() } },
                        slider?.observe(\.alpha) { [weak self] _, _ in MainActor.assumeIsolated { self?.report() } }]
                .compactMap { $0 }
        }
        report()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        report()
    }

    private func report() {
        guard window != nil else { return }
        let slider = watched
        onAvailability?(slider.map { !$0.isHidden && $0.alpha > 0.01 && $0.isEnabled } ?? false)
    }
}
