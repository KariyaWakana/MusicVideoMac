import Foundation
import CoreGraphics

/// Immutable, whitelisted input to a render. Preference storage is only consulted
/// at the UI/compatibility boundary, never by a running encoder or a retry.
struct RenderConfiguration: Equatable, Sendable {
    typealias Resolution = AlbumExportProfile.Resolution
    typealias AudioQuality = AlbumExportProfile.AudioQuality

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
        var album = AlbumPreferences(defaults: defaults)
        album.export.resolution = Resolution(rawValue: resolution) ?? AlbumPreferences.factory.export.resolution
        self.init(album: album, performanceDefaults: defaults)
    }

    init(album input: AlbumPreferences, performanceDefaults defaults: UserDefaults) {
        let album = AlbumPreferences(values: input.storageValues)
        func number(_ key: String, fallback: Double, range: ClosedRange<Double>) -> Double {
            guard defaults.object(forKey: key) != nil else { return fallback }
            let value = defaults.double(forKey: key)
            return value.isFinite && range.contains(value) ? value : fallback
        }
        func flag(_ key: String, fallback: Bool) -> Bool {
            defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
        }
        frame = FrameViewConfig(appearance: album.appearance)
        resolution = album.export.resolution
        // Encoded segment timescales are integer frame rates.
        frameRate = Double(album.export.frameRate)
        constantFrameRate = flag("useConstantFrameRate", fallback: true)
        segmented = flag("useSegmentAssembly", fallback: false) && constantFrameRate
        hardwareAcceleration = flag("hardwareAcceleration", fallback: true)
        vfrBaselineFPS = min(frameRate, number("vfrBaselineFPS", fallback: 15, range: 1...120))
        // A disabled dither is represented as zero intensity, so the renderer
        // needs no separate branch and queued jobs keep their frozen value.
        ditherIntensity = flag("useVideoDither", fallback: true)
            ? number("videoDitherIntensity", fallback: 0.05, range: 0...1)
            : 0
        discTransitionDuration = album.appearance.discTransitionDuration
        audioQuality = album.export.audioQuality
    }
}
