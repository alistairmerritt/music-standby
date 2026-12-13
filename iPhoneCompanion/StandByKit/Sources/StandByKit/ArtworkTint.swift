import CoreGraphics
import Foundation

/// A widget's background colour, taken from the song's artwork (13 December
/// 2026), in the restrained manner of Apple Music's own widgets: a dark,
/// muted colour with the artwork's character, under white text.
///
/// Not the most common pixel, which for most covers is a background, a
/// border or black. The artwork is read in OKLab, where distances match what
/// people see, and:
/// 1. its hue is that of its mean colour, with pixels near black or white
///    counting less; where its hues cancel out, the peak of a histogram in
///    which each pixel counts by its chroma (greys barely count);
/// 2. how much colour the background takes depends on how colourful the
///    artwork is overall, so a mostly grey cover with a red stamp gets a hint
///    of red, and a saturated one gets the most the background allows;
/// 3. its lightness follows the artwork's a little (a dark cover gives a
///    darker background), within a band that keeps white text legible.
///
/// A monochrome cover gives a neutral grey. Everything is clamped to the sRGB
/// gamut, and white text on the result has a contrast of at least 9:1.
public struct ArtworkTint: Codable, Equatable, Hashable, Sendable {
    /// sRGB components, 0 to 1.
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// For no artwork, or artwork that can't be read: Apple Music's dark
    /// grey, a little lighter than the old widget's `white: 0.13`.
    public static let neutral = ArtworkTint(oklch: OKLCH(l: Tuning.neutralLightness, c: 0, h: 0))

    /// Changing anything below changes every cached tint: bump this with it.
    static let version = 1

    enum Tuning {
        /// The background's lightness band (OKLab L). Apple Music's widget
        /// over an olive cover measured about 0.32 (13 December 2026).
        static let lightness: ClosedRange<Double> = 0.27...0.35
        static let neutralLightness = 0.31
        /// The most chroma the background takes: muted, never vivid.
        static let maxChroma = 0.048
        /// The least, for a cover just colourful enough to count: a hint.
        static let minChroma = 0.010
        /// Below this overall colourfulness a cover counts as monochrome.
        static let monochrome = 0.010
        /// How far the hues must agree (mean colour over mean chroma) for
        /// the mean colour's hue to stand: two equal hues up to about 105°
        /// apart blend; further apart, the stronger one wins.
        static let coherence = 0.6
        /// Overall colourfulness at which the background takes `maxChroma`.
        static let fullColour = 0.11
        static let hueBins = 36
        static let sample = 32
    }

    // MARK: - From an image

    /// The tint for an image. Cheap: the image is drawn at 32 × 32 first.
    public static func from(_ image: CGImage) -> ArtworkTint {
        guard let pixels = samples(of: image), !pixels.isEmpty else { return .neutral }
        return from(pixels: pixels)
    }

    /// The tint for a set of sRGB pixels (0–255), for tests and the image path.
    static func from(pixels: [(UInt8, UInt8, UInt8)]) -> ArtworkTint {
        let labs = pixels.map { OKLab(srgb: (Double($0.0) / 255, Double($0.1) / 255, Double($0.2) / 255)) }
        let count = Double(labs.count)
        let meanLightness = labs.reduce(0) { $0 + $1.l } / count
        // Overall colourfulness: the mean chroma of every pixel.
        let colourfulness = labs.reduce(0) { $0 + $1.chroma } / count

        // Background lightness: within the band, following the artwork's.
        let band = Tuning.lightness
        let lightness = min(max(band.lowerBound + (band.upperBound - band.lowerBound) * meanLightness, band.lowerBound), band.upperBound)
        guard colourfulness >= Tuning.monochrome, let hue = hue(of: labs) else {
            return ArtworkTint(oklch: OKLCH(l: lightness, c: 0, h: 0))
        }
        let amount = min(max((colourfulness - Tuning.monochrome) / (Tuning.fullColour - Tuning.monochrome), 0), 1)
        let chroma = Tuning.minChroma + (Tuning.maxChroma - Tuning.minChroma) * amount
        return ArtworkTint(oklch: OKLCH(l: lightness, c: chroma, h: hue))
    }

    /// The artwork's hue, in radians: the direction of its mean colour in
    /// OKLab, which blends the hues it has the way the eye averages them (an
    /// olive for a green cover with a cream border, as Apple Music's widget
    /// gives). Where the hues cancel out (red against blue), the mean says
    /// little, and the strongest hue in the histogram stands instead.
    static func hue(of labs: [OKLab]) -> Double? {
        var a = 0.0, b = 0.0, chroma = 0.0, total = 0.0
        for lab in labs {
            let w = edgeWeight(lab)
            a += lab.a * w
            b += lab.b * w
            chroma += lab.chroma * w
            total += w
        }
        guard total > 0, chroma > 0 else { return nil }
        let coherence = (a * a + b * b).squareRoot() / chroma
        if coherence >= Tuning.coherence { return atan2(b, a) }
        return dominantHue(labs)
    }

    /// Pixels near black or white carry less: their hue is mostly noise.
    static func edgeWeight(_ lab: OKLab) -> Double {
        min(1, max(0.15, min(lab.l, 1 - lab.l) * 4))
    }

    /// The hue where the chroma-weighted histogram peaks, in radians, or nil
    /// when nothing in the image has a hue to speak of.
    static func dominantHue(_ labs: [OKLab]) -> Double? {
        let bins = Tuning.hueBins
        var weight = [Double](repeating: 0, count: bins)
        var sumA = [Double](repeating: 0, count: bins)
        var sumB = [Double](repeating: 0, count: bins)
        for lab in labs {
            let c = lab.chroma
            guard c > 0.01 else { continue }
            let w = c * edgeWeight(lab)
            var angle = atan2(lab.b, lab.a)
            if angle < 0 { angle += 2 * .pi }
            let bin = min(Int(angle / (2 * .pi) * Double(bins)), bins - 1)
            weight[bin] += w
            sumA[bin] += lab.a / c * w
            sumB[bin] += lab.b / c * w
        }
        // Smoothed over neighbours, so a hue split across two bins isn't lost.
        var best = -1, bestScore = 0.0
        for i in 0..<bins {
            let score = weight[(i + bins - 1) % bins] * 0.5 + weight[i] + weight[(i + 1) % bins] * 0.5
            if score > bestScore { bestScore = score; best = i }
        }
        guard best >= 0, bestScore > 0 else { return nil }
        // The circular mean of the peak and its neighbours.
        var a = 0.0, b = 0.0
        for offset in -1...1 {
            let i = (best + offset + bins) % bins
            a += sumA[i]
            b += sumB[i]
        }
        return atan2(b, a)
    }

    /// The image drawn small in sRGB, as pixels. Transparent pixels are skipped.
    static func samples(of image: CGImage) -> [(UInt8, UInt8, UInt8)]? {
        let side = Tuning.sample
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return nil }
        let bytes = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        var pixels: [(UInt8, UInt8, UInt8)] = []
        pixels.reserveCapacity(side * side)
        for i in 0..<(side * side) {
            let alpha = bytes[i * 4 + 3]
            guard alpha > 127 else { continue }
            // Un-premultiply; nearly opaque anyway.
            let scale = 255 / Double(alpha)
            pixels.append((UInt8(min(255, Double(bytes[i * 4]) * scale)), UInt8(min(255, Double(bytes[i * 4 + 1]) * scale)),
                           UInt8(min(255, Double(bytes[i * 4 + 2]) * scale))))
        }
        return pixels
    }

    // MARK: - Contrast

    /// WCAG contrast of white text at `opacity` over this colour.
    public func contrastOfWhite(opacity: Double = 1) -> Double {
        let mix = { (c: Double) in c * (1 - opacity) + opacity }
        let text = Self.luminance(mix(red), mix(green), mix(blue))
        let background = Self.luminance(red, green, blue)
        return (max(text, background) + 0.05) / (min(text, background) + 0.05)
    }

    static func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
        0.2126 * OKLab.linear(r) + 0.7152 * OKLab.linear(g) + 0.0722 * OKLab.linear(b)
    }

    /// OKLab lightness and chroma, for tests and diagnostics.
    public var lightnessAndChroma: (lightness: Double, chroma: Double) {
        let lab = OKLab(srgb: (red, green, blue))
        return (lab.l, lab.chroma)
    }

    init(oklch: OKLCH) {
        // Into the sRGB gamut by giving up chroma, never lightness or hue.
        var chroma = oklch.c
        var rgb = OKLab(l: oklch.l, a: chroma * cos(oklch.h), b: chroma * sin(oklch.h)).srgb
        while !(rgb.0 >= 0 && rgb.0 <= 1 && rgb.1 >= 0 && rgb.1 <= 1 && rgb.2 >= 0 && rgb.2 <= 1), chroma > 0.001 {
            chroma *= 0.9
            rgb = OKLab(l: oklch.l, a: chroma * cos(oklch.h), b: chroma * sin(oklch.h)).srgb
        }
        red = min(max(rgb.0, 0), 1)
        green = min(max(rgb.1, 0), 1)
        blue = min(max(rgb.2, 0), 1)
    }
}

// MARK: - Cache

extension ArtworkTint {
    static let cacheKey = "widget.artworkTints"
    static let cacheLimit = 48

    /// The tint for an artwork ID, worked out once and kept in the App Group,
    /// so the widget doesn't read the image's pixels on every reload.
    /// `image` is called only when the tint isn't cached; nil keeps nothing.
    public static func cached(id: String, in defaults: UserDefaults, image: () -> CGImage?) -> ArtworkTint? {
        let key = "\(version):\(id)"
        var cache = (defaults.data(forKey: cacheKey)).flatMap { try? JSONDecoder().decode([String: CachedTint].self, from: $0) } ?? [:]
        if let hit = cache[key] { return hit.tint }
        guard let image = image() else { return nil }
        let tint = from(image)
        cache[key] = CachedTint(tint: tint, at: Date())
        if cache.count > cacheLimit {
            for old in cache.sorted(by: { $0.value.at < $1.value.at }).prefix(cache.count - cacheLimit) { cache[old.key] = nil }
        }
        if let data = try? JSONEncoder().encode(cache) { defaults.set(data, forKey: cacheKey) }
        return tint
    }

    struct CachedTint: Codable {
        var tint: ArtworkTint
        var at: Date
    }
}

// MARK: - OKLab

/// Björn Ottosson's OKLab, from and to sRGB.
struct OKLab {
    var l: Double
    var a: Double
    var b: Double

    var chroma: Double { (a * a + b * b).squareRoot() }

    init(l: Double, a: Double, b: Double) {
        self.l = l
        self.a = a
        self.b = b
    }

    init(srgb: (Double, Double, Double)) {
        let r = Self.linear(srgb.0), g = Self.linear(srgb.1), bl = Self.linear(srgb.2)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * bl)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * bl)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * bl)
        self.l = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
    }

    var srgb: (Double, Double, Double) {
        let l_ = l + 0.3963377774 * a + 0.2158037573 * b
        let m_ = l - 0.1055613458 * a - 0.0638541728 * b
        let s_ = l - 0.0894841775 * a - 1.2914855480 * b
        let l3 = l_ * l_ * l_, m3 = m_ * m_ * m_, s3 = s_ * s_ * s_
        let r = 4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3
        let g = -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3
        let bl = -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3
        return (Self.gamma(r), Self.gamma(g), Self.gamma(bl))
    }

    static func linear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    static func gamma(_ c: Double) -> Double {
        c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
    }
}

struct OKLCH {
    var l: Double
    var c: Double
    /// Radians.
    var h: Double
}
