import AppKit
import CoreText

// Weight selection is font-specific. A wght axis is not available on every
// font, and CJK fallback runs need their own policy after Core Text resolves them.
enum RenderTypography {
    // Semantic weights are renderer inputs, not assumed physical font axes.
    enum Role {
        case body, secondary, emphasis
        init(weight: Double) { self = weight >= 700 ? .emphasis : weight >= 500 ? .secondary : .body }
    }
    struct Profile {
        let body: Double
        let secondary: Double
        let emphasis: Double
        func value(for role: Role) -> Double {
            switch role { case .body: return body; case .secondary: return secondary; case .emphasis: return emphasis }
        }
    }
    // Both ends live here. Fixed-face families use face indices instead of a
    // fabricated continuous weight axis. Unknown custom families stay conservative.
    // Idle text already recedes through opacity. Keep a normal-weight floor,
    // including small artist credits and CJK fallback, rather than also thinning
    // strokes that must survive video scaling and recompression.
    static let lexend = Profile(body: 400, secondary: 500, emphasis: 700)
    static let pingFang = Profile(body: 400, secondary: 500, emphasis: 600)
    static let hiragino = Profile(body: 4, secondary: 4, emphasis: 7)
    static let system = Profile(body: NSFont.Weight.regular.rawValue, secondary: 0.1333, emphasis: 0.4)
    static let weightAxis = 2003265652
    // Preserve the value already stored by the font picker, but resolve it to
    // the installed PostScript face instead of silently showing the system font.
    static let familyAliases = ["ToppanBunkyuGothic-Regular": "ToppanBunkyuGothicPr6N-Regular"]

    static func font(family: String, size: CGFloat, weight: Double) -> NSFont {
        let size = size.isFinite ? max(1, size) : 24
        if family.isEmpty || family == "System" {
            return NSFont.systemFont(ofSize: size, weight: NSFont.Weight(rawValue: system.value(for: Role(weight: weight))))
        }
        guard let base = NSFont(name: familyAliases[family] ?? family, size: size) else {
            return font(family: "System", size: size, weight: weight)
        }
        return calibratedFont(base, weight: weight)
    }

    private static func calibratedFont(_ base: NSFont, weight: Double) -> NSFont {
        let role = Role(weight: weight)
        let size = base.pointSize
        let name = base.fontName
        if name.hasPrefix("PingFang") {
            let prefix = name.components(separatedBy: "-")[0]
            let face = NSFont(name: prefix + (role == .emphasis ? "-Semibold" : role == .secondary ? "-Medium" : "-Regular"), size: size) ?? base
            // Named PingFang static faces can silently ignore wght. Use its
            // variable family only if the installed font actually exposes it.
            if let familyName = base.familyName {
                let target = pingFang.value(for: role)
                let descriptor = CTFontDescriptorCreateWithAttributes([
                    kCTFontNameAttribute: familyName, kCTFontVariationAttribute: [weightAxis: target]
                ] as CFDictionary)
                let candidate = CTFontCreateWithFontDescriptor(descriptor, size, nil) as NSFont
                if candidate.fontName.hasPrefix(prefix),
                   let applied = CTFontCopyVariation(candidate) as? [NSNumber: NSNumber],
                   let value = applied[NSNumber(value: weightAxis)], abs(value.doubleValue - target) < 0.1 {
                    return candidate
                }
            }
            return face
        }
        if name.hasPrefix("HiraginoSans-") {
            return NSFont(name: "HiraginoSans-W\(Int(hiragino.value(for: role)))", size: size) ?? base
        }
        if name.hasPrefix("ToppanBunkyuGothic") {
            return NSFont(name: role == .emphasis ? "ToppanBunkyuGothicPr6N-DB" : "ToppanBunkyuGothicPr6N-Regular", size: size) ?? base
        }
        let requestedWeight = name.hasPrefix("Lexend") ? lexend.value(for: role) : (weight.isFinite ? weight : 400)
        if let variable = variableFont(base, weight: requestedWeight) { return variable }
        // Static families (Helvetica and custom fonts) use their real bold face.
        // Preserve other traits, including an explicitly selected italic face.
        if role == .emphasis, let bold = CTFontCreateCopyWithSymbolicTraits(base, size, nil, .traitBold, .traitBold) {
            return bold as NSFont
        }
        return base
    }

    private static func variableFont(_ base: NSFont, weight: Double) -> NSFont? {
        if let axes = CTFontCopyVariationAxes(base) as? [NSDictionary],
           let axis = axes.first(where: { ($0[kCTFontVariationAxisIdentifierKey] as? NSNumber)?.intValue == weightAxis }),
           let minimum = axis[kCTFontVariationAxisMinimumValueKey] as? NSNumber,
           let maximum = axis[kCTFontVariationAxisMaximumValueKey] as? NSNumber {
            var variations = (CTFontCopyVariation(base) as? [NSNumber: NSNumber]) ?? [:]
            guard minimum.doubleValue.isFinite, maximum.doubleValue.isFinite,
                  minimum.doubleValue < maximum.doubleValue else { return nil }
            let target = min(maximum.doubleValue, max(minimum.doubleValue, weight))
            variations[NSNumber(value: weightAxis)] = NSNumber(value: target)
            let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontVariationAttribute: variations] as CFDictionary)
            let result = CTFontCreateCopyWithAttributes(base, base.pointSize, nil, descriptor) as NSFont
            // A silent no-op must not masquerade as supported interpolation.
            guard let applied = CTFontCopyVariation(result) as? [NSNumber: NSNumber],
                  let value = applied[NSNumber(value: weightAxis)],
                  abs(value.doubleValue - target) < 0.1 else { return nil }
            return result
        }
        return nil
    }

    static func attributed(_ text: String, font: NSFont, weight: Double, language: String?) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.font: font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
        if let language { attributes[NSAttributedString.Key(kCTLanguageAttributeName as String)] = language }
        let result = NSMutableAttributedString(string: text, attributes: attributes)
        // Resolve the user's actual fallback first: do not guess Japanese from
        // a Han character, replace a chosen custom family, or touch emoji runs.
        let line = CTLineCreateWithAttributedString(result)
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let attrs = CTRunGetAttributes(run) as NSDictionary
            guard let resolved = attrs[kCTFontAttributeName] as? NSFont else { continue }
            let range = CTRunGetStringRange(run)
            let nsRange = NSRange(location: range.location, length: range.length)
            if resolved.fontName.hasPrefix("PingFang") || resolved.fontName.hasPrefix("HiraginoSans-") || resolved.fontName.hasPrefix("ToppanBunkyuGothic") {
                var selected = resolved
                // Shared Han glyphs can resolve to SC even with a TC language
                // hint. Honor an explicit script selection for fallback only;
                // a directly chosen CJK font keeps the user's chosen family.
                if resolved.fontName.hasPrefix("PingFang"), !font.fontName.hasPrefix("PingFang") {
                    if language == "zh-Hans" { selected = NSFont(name: "PingFangSC-Regular", size: resolved.pointSize) ?? resolved }
                    if language == "zh-Hant" { selected = NSFont(name: "PingFangTC-Regular", size: resolved.pointSize) ?? resolved }
                }
                // Work with the resolved font object, not its generated variable
                // PostScript name, which need not round-trip through NSFont(name:).
                result.addAttribute(.font, value: calibratedFont(selected, weight: weight), range: nsRange)
            }
        }
        return result
    }

}

// Independent of font choice and palette generation. The renderer uses this
// same state for opacity, scale, and crossfading its premeasured font endpoints.
struct PlaybackEmphasisStyle {
    static let standard = PlaybackEmphasisStyle()
    let idleOpacity: Double
    let maximumAssistedIdleOpacity: Double
    let artistOpacityMultiplier: Double
    let activeScale: Double

    init(idleOpacity: Double = 0.60, maximumAssistedIdleOpacity: Double = 0.72,
         artistOpacityMultiplier: Double = 0.85, activeScale: Double = 1.20) {
        func finite(_ value: Double, or fallback: Double) -> Double { value.isFinite ? value : fallback }
        self.idleOpacity = min(0.95, max(0, finite(idleOpacity, or: 0.60)))
        self.maximumAssistedIdleOpacity = min(0.95, max(self.idleOpacity, finite(maximumAssistedIdleOpacity, or: 0.72)))
        self.artistOpacityMultiplier = min(1, max(0, finite(artistOpacityMultiplier, or: 0.85)))
        self.activeScale = min(2, max(1, finite(activeScale, or: 1.20)))
    }

    struct State {
        let scale: Double
        let opacity: Double
        let emphasis: Double
    }

    func state(isCurrent: Bool, isNext: Bool, transitionProgress: Double, readableIdleOpacity: Double) -> State {
        let p = transitionProgress.isFinite ? min(1, max(0, transitionProgress)) : 0
        let t = p * p * (3 - 2 * p)
        let emphasis = isCurrent && isNext ? 1 : isCurrent ? 1 - t : isNext ? t : 0
        let assisted = readableIdleOpacity.isFinite ? readableIdleOpacity : idleOpacity
        let idle = min(maximumAssistedIdleOpacity, max(idleOpacity, assisted))
        return State(scale: 1 + (activeScale - 1) * emphasis,
                     opacity: idle + (1 - idle) * emphasis, emphasis: emphasis)
    }
}
