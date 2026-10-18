import Cocoa

/// Deterministic cover palettes. Sampling never resizes/interpolates the source.
/// OKLab matrices: https://bottosson.github.io/posts/oklab/ (public-domain implementation).
/// Contrast: https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html
struct ColorExtractor {
    struct RGB: Equatable, Sendable {
        var r: Double
        var g: Double
        var b: Double
        var components: [Double] { [r, g, b] }
        var cgColor: CGColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1).cgColor }
        init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
        init?(_ color: CGColor) {
            guard let c = NSColor(cgColor: color)?.usingColorSpace(.sRGB) else { return nil }
            self.init(c.redComponent, c.greenComponent, c.blueComponent)
        }
        static let black = RGB(0, 0, 0)
        static let white = RGB(1, 1, 1)
        var luminance: Double { 0.2126 * Self.linear(r) + 0.7152 * Self.linear(g) + 0.0722 * Self.linear(b) }
        static func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        static func encoded(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        func over(_ background: RGB, opacity: Double) -> RGB {
            RGB(background.r + (r - background.r) * opacity,
                background.g + (g - background.g) * opacity,
                background.b + (b - background.b) * opacity)
        }
    }

    struct Lab: Equatable {
        var l: Double
        var a: Double
        var b: Double
        var chroma: Double { hypot(a, b) }
        init(_ rgb: RGB) {
            let r = RGB.linear(rgb.r), g = RGB.linear(rgb.g), b = RGB.linear(rgb.b)
            let x = cbrt(0.4122214708*r + 0.5363325363*g + 0.0514459929*b)
            let y = cbrt(0.2119034982*r + 0.6806995451*g + 0.1073969566*b)
            let z = cbrt(0.0883024619*r + 0.2817188376*g + 0.6299787005*b)
            l = 0.2104542553*x + 0.7936177850*y - 0.0040720468*z
            a = 1.9779984951*x - 2.4285922050*y + 0.4505937099*z
            self.b = 0.0259040371*x + 0.7827717662*y - 0.8086757660*z
        }
        func distance(_ other: Lab) -> Double { sqrt(pow(l-other.l, 2) + pow(a-other.a, 2) + pow(b-other.b, 2)) }
        private var linearRGB: RGB {
            let x = pow(l + 0.3963377774*a + 0.2158037573*b, 3)
            let y = pow(l - 0.1055613458*a - 0.0638541728*b, 3)
            let z = pow(l - 0.0894841775*a - 1.2914855480*b, 3)
            return RGB(4.0767416621*x - 3.3077115913*y + 0.2309699292*z,
                       -1.2684380046*x + 2.6097574011*y - 0.3413193965*z,
                       -0.0041960863*x - 0.7034186147*y + 1.7076147010*z)
        }
        func color(lightness: Double? = nil, maxChroma: Double = 1) -> RGB {
            var target = self
            target.l = min(1, max(0, lightness ?? l))
            let factor = min(1, maxChroma / max(chroma, 0.000001))
            target.a *= factor; target.b *= factor
            // Bring out-of-gamut colors into sRGB by reducing chroma, preserving hue.
            for _ in 0..<64 {
                let rgb = target.linearRGB
                if rgb.components.allSatisfy({ $0 >= -0.000001 && $0 <= 1.000001 }) {
                    return RGB(RGB.encoded(min(1,max(0,rgb.r))), RGB.encoded(min(1,max(0,rgb.g))), RGB.encoded(min(1,max(0,rgb.b))))
                }
                target.a *= 0.9; target.b *= 0.9
            }
            let gray = RGB.encoded(pow(target.l, 3))
            return RGB(gray, gray, gray)
        }
    }

    struct Swatch: Equatable { var color: RGB; var population: Double }
    struct Scheme: Equatable, Identifiable {
        let id: String
        let background: RGB
        let text: RGB
        var contrast: Double { ColorExtractor.contrast(background, text) }
    }
    static let fallback = Scheme(id: "Cover palette", background: RGB(0.12, 0.12, 0.12), text: RGB(0.96, 0.96, 0.96))
    private final class PaletteBox: NSObject {
        let schemes: [Scheme]
        init(_ schemes: [Scheme]) { self.schemes = schemes }
    }
    @MainActor private static let cache: NSCache<NSImage, PaletteBox> = {
        let cache = NSCache<NSImage, PaletteBox>(); cache.countLimit = 4; return cache
    }()

    static func contrast(_ first: RGB, _ second: RGB) -> Double {
        (max(first.luminance, second.luminance) + 0.05) / (min(first.luminance, second.luminance) + 0.05)
    }

    /// Raise secondary-text opacity only as far as needed. Never change a manual color.
    static func readableOpacity(text: RGB, background: RGB, preferred: Double, minimum: Double = 4.5) -> Double {
        let start = min(1, max(0, preferred))
        if contrast(text.over(background, opacity: start), background) >= minimum { return start }
        guard contrast(text, background) >= minimum else { return 1 }
        var low = start, high = 1.0
        for _ in 0..<20 {
            let mid = (low + high) / 2
            if contrast(text.over(background, opacity: mid), background) >= minimum { high = mid } else { low = mid }
        }
        return high
    }

    /// Native-resolution sRGB histogram, with alpha-weighted stratified samples.
    static func palette(from image: NSImage) -> [Swatch] {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        let width = source.width, height = source.height
        // Refuse pathological allocations rather than silently using filtered colors.
        guard width > 0, height > 0, Double(width) * Double(height) <= 64_000_000,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let data = context.data else { return [] }
        context.interpolationQuality = .none
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        struct Bin { var weight = 0.0; var r = 0.0; var g = 0.0; var b = 0.0 }
        var histogram: [Int: Bin] = [:]
        func sample(_ x: Int, _ y: Int, area: Double = 1) {
            let offset = (y * width + x) * 4
            let alpha = Double(pixels[offset + 3]) / 255
            guard alpha > 0 else { return }
            let r = min(1, Double(pixels[offset]) / 255 / alpha)
            let g = min(1, Double(pixels[offset+1]) / 255 / alpha)
            let b = min(1, Double(pixels[offset+2]) / 255 / alpha)
            let key = (Int(r * 255) >> 3) << 10 | (Int(g * 255) >> 3) << 5 | (Int(b * 255) >> 3)
            let weight = alpha * area
            var bin = histogram[key, default: Bin()]
            bin.weight += weight; bin.r += r * weight; bin.g += g * weight; bin.b += b * weight
            histogram[key] = bin
        }
        if width * height <= 65_536 {
            for y in 0..<height { for x in 0..<width { sample(x, y) } }
        } else {
            let ratio = Double(width) / Double(height)
            let columns = min(width, max(1, Int((16_384 * ratio).squareRoot())))
            let rows = min(height, max(1, 16_384 / columns))
            var state: UInt64 = 0x53414D504C45
            func offset(_ size: Int) -> Int {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return Int((state >> 32) % UInt64(size))
            }
            for row in 0..<rows {
                let y0 = row * height / rows, y1 = (row+1) * height / rows
                for column in 0..<columns {
                    let x0 = column * width / columns, x1 = (column+1) * width / columns
                    for _ in 0..<4 {
                        sample(x0 + offset(x1-x0), y0 + offset(y1-y0), area: Double((x1-x0)*(y1-y0)) / 4)
                    }
                }
            }
        }
        struct Cluster { var lab: Lab; var weight: Double }
        var clusters: [Cluster] = []
        let bins = histogram.sorted { $0.value.weight == $1.value.weight ? $0.key < $1.key : $0.value.weight > $1.value.weight }
        for (_, bin) in bins {
            let lab = Lab(RGB(bin.r/bin.weight, bin.g/bin.weight, bin.b/bin.weight))
            let neutral = lab.chroma < 0.03
            let nearest = clusters.indices.filter { (clusters[$0].lab.chroma < 0.03) == neutral }
                .min { clusters[$0].lab.distance(lab) < clusters[$1].lab.distance(lab) }
            if let index = nearest, clusters[index].lab.distance(lab) < 0.075 || clusters.count >= 48 {
                let old = clusters[index], weight = old.weight + bin.weight
                clusters[index].lab.l = (old.lab.l * old.weight + lab.l * bin.weight) / weight
                clusters[index].lab.a = (old.lab.a * old.weight + lab.a * bin.weight) / weight
                clusters[index].lab.b = (old.lab.b * old.weight + lab.b * bin.weight) / weight
                clusters[index].weight = weight
            } else { clusters.append(Cluster(lab: lab, weight: bin.weight)) }
        }
        let total = clusters.reduce(0) { $0 + $1.weight }
        return clusters.enumerated().sorted { $0.element.weight == $1.element.weight ? $0.offset < $1.offset : $0.element.weight > $1.element.weight }
            .map { Swatch(color: $0.element.lab.color(), population: $0.element.weight / total) }
    }

    @MainActor static func recommendedSchemes(from image: NSImage?) -> [Scheme] {
        guard let image else { return [fallback] }
        if let cached = cache.object(forKey: image) { return cached.schemes }
        let colors = palette(from: image)
        let schemes = schemes(from: colors)
        cache.setObject(PaletteBox(schemes), forKey: image)
        return schemes
    }

    static func schemes(from palette: [Swatch]) -> [Scheme] {
        guard let dominant = palette.first else { return [fallback] }
        let accent = palette.filter { $0.population >= 0.005 && Lab($0.color).chroma >= 0.04 }
            .max { $0.population * min(Lab($0.color).chroma, 0.2) < $1.population * min(Lab($1.color).chroma, 0.2) }?.color ?? dominant.color
        func foreground(_ bg: RGB) -> RGB {
            // Use an existing cover color when it already provides strong contrast.
            if let original = palette.first(where: { contrast(bg, $0.color) >= 7 }) { return original.color }
            let dark = Lab(accent).color(lightness: 0.20, maxChroma: 0.055)
            let light = Lab(accent).color(lightness: 0.97, maxChroma: 0.015)
            if contrast(bg, dark) >= 7 { return dark }
            if contrast(bg, light) >= 7 { return light }
            return contrast(bg, .black) > contrast(bg, .white) ? .black : .white
        }
        let faithful = Lab(dominant.color).color(maxChroma: 0.16)
        let dark = Lab(accent).color(lightness: 0.27, maxChroma: 0.08)
        let light = Lab(accent).color(lightness: 0.94, maxChroma: 0.035)
        return [("Cover palette", faithful), ("Dark palette", dark), ("Light palette", light)].map {
            Scheme(id: $0.0, background: $0.1, text: foreground($0.1))
        }
    }
}
