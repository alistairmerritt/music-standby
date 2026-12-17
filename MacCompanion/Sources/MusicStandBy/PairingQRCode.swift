import CoreImage
import CoreImage.CIFilterBuiltins
import StandByProtocol
import SwiftUI

/// The pairing code as a QR code (16 December 2026): a `PairingLink` that the
/// iPhone's Camera opens in Second Chair. Black on white in both appearances,
/// whole points per module and no smoothing, so it scans from across a desk.
/// Made on the Mac, from the code alone: nothing is fetched.
struct PairingQRCode: View {
    let code: String
    /// Points per module. 3 makes a 33-module code 99 points, 117 with its
    /// quiet zone of three modules.
    var module: CGFloat = 3

    var body: some View {
        if let image = Self.image(for: code) {
            let side = CGFloat(image.width) * module
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .frame(width: side, height: side)
                .padding(module * 3)
                .background(.white, in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator, lineWidth: 0.5))
                .accessibilityElement()
                .accessibilityLabel("QR code for pairing")
                .accessibilityHint(MacMenuText.scanOrType)
        }
    }

    @MainActor private static var cache: (code: String, image: CGImage)?

    /// One module per pixel, with no margin of its own: the white tile is the
    /// quiet zone. Cached, as the card redraws every second.
    @MainActor static func image(for code: String) -> CGImage? {
        if let cache, cache.code == code { return cache.image }
        guard let url = PairingLink.url(for: code) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        // Core Image adds a one-module margin; the tile's padding replaces it.
        let trimmed = output.cropped(to: output.extent.insetBy(dx: 1, dy: 1))
        guard let image = CIContext(options: [.useSoftwareRenderer: true])
            .createCGImage(trimmed, from: trimmed.extent) else { return nil }
        cache = (code, image)
        return image
    }
}
