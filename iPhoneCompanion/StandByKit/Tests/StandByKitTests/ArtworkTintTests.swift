import CoreGraphics
import Foundation
import Testing
@testable import StandByKit

/// The widget's background from the artwork (13 December 2026): muted, legible
/// and true to the cover, across the kinds of cover a library holds.
@Suite struct ArtworkTintTests {
    /// A cover drawn from rectangles of colour: (fraction of the height, r, g, b).
    private func cover(_ bands: [(Double, UInt8, UInt8, UInt8)], side: Int = 64) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var y = 0.0
        for band in bands {
            context.setFillColor(CGColor(srgbRed: Double(band.1) / 255, green: Double(band.2) / 255, blue: Double(band.3) / 255, alpha: 1))
            context.fill(CGRect(x: 0, y: y * Double(side), width: Double(side), height: band.0 * Double(side)))
            y += band.0
        }
        return context.makeImage()!
    }

    private func solid(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> CGImage { cover([(1, r, g, b)]) }

    /// The hue of a tint in degrees, 0–360, in OKLab.
    private func hue(_ tint: ArtworkTint) -> Double {
        let lab = OKLab(srgb: (tint.red, tint.green, tint.blue))
        let degrees = atan2(lab.b, lab.a) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    private func hue(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Double {
        let lab = OKLab(srgb: (Double(r) / 255, Double(g) / 255, Double(b) / 255))
        let degrees = atan2(lab.b, lab.a) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    private func angle(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(d, 360 - d)
    }

    // MARK: Kinds of cover

    @Test func monochromeCoversGiveANeutralGrey() {
        for image in [solid(128, 128, 128), cover([(0.5, 20, 20, 20), (0.5, 235, 235, 235)]), cover([(0.3, 90, 90, 90), (0.7, 160, 160, 160)])] {
            let tint = ArtworkTint.from(image)
            #expect(tint.lightnessAndChroma.chroma < 0.002)
        }
    }

    @Test func aMostlyWhiteCoverIsLightButStillDarkEnoughForWhiteText() {
        let white = ArtworkTint.from(cover([(0.9, 246, 244, 240), (0.1, 30, 30, 30)]))
        let black = ArtworkTint.from(cover([(0.9, 8, 8, 10), (0.1, 220, 220, 220)]))
        #expect(white.lightnessAndChroma.lightness > black.lightnessAndChroma.lightness)
        #expect(white.lightnessAndChroma.lightness <= ArtworkTint.Tuning.lightness.upperBound + 0.001)
        #expect(black.lightnessAndChroma.lightness >= ArtworkTint.Tuning.lightness.lowerBound - 0.001)
    }

    @Test func warmAndCoolCoversKeepTheirHue() {
        let warm = ArtworkTint.from(cover([(0.6, 214, 96, 44), (0.4, 120, 50, 30)]))
        let cool = ArtworkTint.from(cover([(0.6, 40, 90, 190), (0.4, 20, 40, 90)]))
        #expect(angle(hue(warm), hue(214, 96, 44)) < 20)
        #expect(angle(hue(cool), hue(40, 90, 190)) < 20)
    }

    @Test func saturatedCoversStayMuted() {
        for (r, g, b) in [(UInt8(255), UInt8(0), UInt8(0)), (0, 255, 0), (0, 0, 255), (255, 220, 0), (255, 0, 255)] {
            let tint = ArtworkTint.from(solid(r, g, b))
            #expect(tint.lightnessAndChroma.chroma <= ArtworkTint.Tuning.maxChroma + 0.002)
            #expect(tint.lightnessAndChroma.chroma > 0.02)
            #expect(angle(hue(tint), hue(r, g, b)) < 15)
        }
    }

    /// Not the commonest pixel: a grey cover with a red stamp is tinted red,
    /// faintly, rather than grey.
    @Test func aSmallAreaOfColourStillGivesAFaintTint() {
        let tint = ArtworkTint.from(cover([(0.75, 128, 128, 128), (0.25, 200, 30, 30)]))
        #expect(tint.lightnessAndChroma.chroma > 0.008)
        #expect(tint.lightnessAndChroma.chroma < ArtworkTint.Tuning.maxChroma * 0.8)
        #expect(angle(hue(tint), hue(200, 30, 30)) < 15)
    }

    /// Green with a cream border blends to an olive, as Apple Music's widget
    /// gave for such a cover (13 December 2026), not the green alone.
    @Test func neighbouringHuesBlend() {
        let tint = ArtworkTint.from(cover([(0.7, 50, 66, 50), (0.3, 250, 244, 220)]))
        let green = hue(50, 66, 50), cream = hue(250, 244, 220)
        let h = hue(tint)
        #expect(h > min(green, cream) && h < max(green, cream))
    }

    /// Red against blue cancels in the mean; the stronger hue stands instead
    /// of a grey.
    @Test func opposingHuesFallBackToTheStrongest() {
        let tint = ArtworkTint.from(cover([(0.6, 210, 30, 40), (0.4, 30, 60, 200)]))
        #expect(tint.lightnessAndChroma.chroma > 0.02)
        #expect(angle(hue(tint), hue(210, 30, 40)) < 25)
    }

    // MARK: Legibility

    @Test func whiteTextIsAlwaysLegible() {
        let covers = [solid(255, 255, 255), solid(0, 0, 0), solid(255, 255, 0), solid(0, 255, 255), solid(255, 0, 0),
                      cover([(0.5, 255, 255, 255), (0.5, 255, 230, 0)])]
        for image in covers {
            let tint = ArtworkTint.from(image)
            #expect(tint.contrastOfWhite() >= 9)
            // The secondary line, white at 0.76 as Apple Music's measured.
            #expect(tint.contrastOfWhite(opacity: 0.76) >= 4.5)
        }
        #expect(ArtworkTint.neutral.contrastOfWhite() >= 9)
    }

    @Test func staysInsideTheSRGBGamut() {
        for (r, g, b) in [(UInt8(0), UInt8(0), UInt8(255)), (255, 255, 0), (0, 255, 255), (255, 0, 255)] {
            let tint = ArtworkTint.from(solid(r, g, b))
            for c in [tint.red, tint.green, tint.blue] { #expect(c >= 0 && c <= 1) }
        }
    }

    // MARK: Stability and cache

    @Test func noiseDoesNotChangeTheTint() {
        let plain = ArtworkTint.from(cover([(0.6, 180, 80, 40), (0.4, 60, 40, 30)]))
        let noisy = ArtworkTint.from(cover([(0.3, 182, 78, 41), (0.3, 178, 82, 38), (0.2, 62, 40, 31), (0.2, 58, 41, 29)]))
        #expect(abs(plain.red - noisy.red) < 0.02 && abs(plain.green - noisy.green) < 0.02 && abs(plain.blue - noisy.blue) < 0.02)
    }

    @Test func theBundledCoversAllGiveATint() throws {
        for name in ["low-sun", "small-hours", "rooftop-season", "ticket-hall", "tidewater", "allotment"] {
            let data = try #require(MockArtwork.cover(id: "mock-art-\(name)"))
            let image = try #require(MockArtwork.decode(data))
            let tint = ArtworkTint.from(image)
            #expect(tint.contrastOfWhite() >= 9)
            #expect(tint.lightnessAndChroma.chroma <= ArtworkTint.Tuning.maxChroma + 0.002)
        }
    }

    @Test func theCacheWorksItOutOnce() {
        let suite = "artwork-tint-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        var reads = 0
        let first = ArtworkTint.cached(id: "a1", in: defaults) { reads += 1; return solid(200, 40, 40) }
        let second = ArtworkTint.cached(id: "a1", in: defaults) { reads += 1; return solid(0, 0, 200) }
        #expect(reads == 1)
        #expect(first == second)
        // Without an image nothing is kept, so a later read can still work it out.
        #expect(ArtworkTint.cached(id: "a2", in: defaults) { nil } == nil)
        #expect(ArtworkTint.cached(id: "a2", in: defaults) { solid(0, 0, 200) } != nil)
    }

    @Test func theCacheStaysSmall() {
        let suite = "artwork-tint-cache-size"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        for i in 0..<(ArtworkTint.cacheLimit + 10) { _ = ArtworkTint.cached(id: "id\(i)", in: defaults) { solid(UInt8(i % 255), 40, 40) } }
        let data = defaults.data(forKey: ArtworkTint.cacheKey)!
        let cache = try! JSONDecoder().decode([String: ArtworkTint.CachedTint].self, from: data)
        #expect(cache.count == ArtworkTint.cacheLimit)
    }
}
