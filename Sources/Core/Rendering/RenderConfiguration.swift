import Foundation
import CoreGraphics

/// Immutable, whitelisted input to a render. Preference storage is only consulted
/// at the UI/compatibility boundary, never by a running encoder or a retry.
struct RenderConfiguration: Equatable {
    enum Resolution: String { case sd = "480p", hd = "1080p", ultraHD = "4K"
        var size: CGSize {
            switch self {
            case .sd: return CGSize(width: 854, height: 480)
            case .hd: return CGSize(width: 1920, height: 1080)
            case .ultraHD: return CGSize(width: 3840, height: 2160)
            }
        }
        var scale: CGFloat { size.height / 1080 }
    }
    enum AudioQuality: String { case aac = "AAC", lossless = "Lossless" }

    let frame: FrameViewConfig
    let resolution: Resolution
    let frameRate: Double
    let constantFrameRate: Bool
    let segmented: Bool
    let hardwareAcceleration: Bool
    let vfrBaselineFPS: Double
    let ditherIntensity: Double
    let discTransitionDuration: Double
    let audioQuality: AudioQuality

    init(defaults: UserDefaults, resolution: String) {
        func number(_ key: String, fallback: Double, range: ClosedRange<Double>) -> Double {
            guard defaults.object(forKey: key) != nil else { return fallback }
            let value = defaults.double(forKey: key)
            return value.isFinite && range.contains(value) ? value : fallback
        }
        func flag(_ key: String, fallback: Bool) -> Bool {
            defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
        }
        var frame = FrameViewConfig(defaults: defaults)
        func valid(_ value: Double, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
            value.isFinite && range.contains(value) ? value : fallback
        }
        frame.coverScale = valid(frame.coverScale, 1, 0.5...1.5)
        frame.titleFontSize = valid(frame.titleFontSize, 64, 1...512)
        frame.subtitleFontSize = valid(frame.subtitleFontSize, 20, 1...512)
        frame.trackFontSize = valid(frame.trackFontSize, 24, 1...512)
        frame.bgR = valid(frame.bgR, 0.2, 0...1); frame.bgG = valid(frame.bgG, 0.2, 0...1); frame.bgB = valid(frame.bgB, 0.2, 0...1)
        frame.textR = valid(frame.textR, 1, 0...1); frame.textG = valid(frame.textG, 1, 0...1); frame.textB = valid(frame.textB, 1, 0...1)
        if !["Left", "Center", "Right"].contains(frame.layoutMode) { frame.layoutMode = "Left" }
        if !["Top", "Center", "Bottom", "Split"].contains(frame.verticalAlignment) { frame.verticalAlignment = "Center" }
        if !["Top", "Bottom", "Split"].contains(frame.metadataPosition) { frame.metadataPosition = "Top" }
        if !["Hidden", "Right of Title", "Left of Title", "Subtitle", "Above Tracks"].contains(frame.discLabelPosition) { frame.discLabelPosition = "Right of Title" }
        if !(0...3).contains(frame.trackNumberStyle) { frame.trackNumberStyle = 0 }
        self.frame = frame
        self.resolution = Resolution(rawValue: resolution) ?? .hd
        // Encoded segment timescales are integer frame rates.
        frameRate = number("videoFramerate", fallback: 30, range: 1...120).rounded()
        constantFrameRate = flag("useConstantFrameRate", fallback: true)
        segmented = flag("useSegmentAssembly", fallback: false) && constantFrameRate
        hardwareAcceleration = flag("hardwareAcceleration", fallback: true)
        vfrBaselineFPS = min(frameRate, number("vfrBaselineFPS", fallback: 15, range: 1...120))
        ditherIntensity = number("videoDitherIntensity", fallback: 0.05, range: 0...1)
        discTransitionDuration = number("discTransitionDuration", fallback: 3, range: 0...10)
        audioQuality = AudioQuality(rawValue: defaults.string(forKey: "audioQuality") ?? "") ?? .aac
    }
}
