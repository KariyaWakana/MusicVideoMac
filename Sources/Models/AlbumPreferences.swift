import Foundation
import CoreGraphics

/// Codable values are the persisted vocabulary, not localized UI labels.
struct AlbumAppearance: Codable, Equatable, Sendable {
    enum Layout: String, Codable, CaseIterable, Sendable { case left = "Left", center = "Center", right = "Right" }
    enum VerticalAlignment: String, Codable, CaseIterable, Sendable { case top = "Top", center = "Center", bottom = "Bottom", split = "Split" }
    enum MetadataPosition: String, Codable, CaseIterable, Sendable { case top = "Top", bottom = "Bottom" }
    enum DiscLabelPosition: String, Codable, CaseIterable, Sendable {
        case hidden = "Hidden", right = "Right of Title", left = "Left of Title", subtitle = "Subtitle", aboveTracks = "Above Tracks"
    }
    enum TrackNumbers: Int, Codable, CaseIterable, Sendable { case none, padded, decimal, roman }
    struct RGB: Codable, Equatable, Sendable {
        var red: Double
        var green: Double
        var blue: Double
    }

    static let coverScaleRange = 0.5...1.5
    static let fontSizeRange = 1.0...512.0
    static let colorRange = 0.0...1.0
    static let discTransitionRange = 0.0...10.0

    var layout: Layout = .left
    var verticalAlignment: VerticalAlignment = .center
    var metadataPosition: MetadataPosition = .top
    var isCompilation = false
    var trackNumbers: TrackNumbers = .none
    var coverScale = 1.0
    var fontFamily = "Lexend"
    var customFontName = ""
    var titleFontSize = 64.0
    var subtitleFontSize = 20.0
    var trackFontSize = 24.0
    var useCustomColors = false
    var separateDiscColors = false
    var background = RGB(red: 0.2, green: 0.2, blue: 0.2)
    var text = RGB(red: 1, green: 1, blue: 1)
    var discLabelPosition: DiscLabelPosition = .right
    var discTransitionDuration = 3.0
}

struct AlbumExportProfile: Codable, Equatable, Sendable {
    enum Resolution: String, Codable, CaseIterable, Sendable {
        case sd = "480p", hd = "1080p", ultraHD = "4K"
        var size: CGSize {
            switch self {
            case .sd: return CGSize(width: 854, height: 480)
            case .hd: return CGSize(width: 1920, height: 1080)
            case .ultraHD: return CGSize(width: 3840, height: 2160)
            }
        }
        var scale: CGFloat { size.height / 1080 }
    }
    enum Container: String, Codable, CaseIterable, Sendable { case mp4, mov }
    enum AudioQuality: String, Codable, CaseIterable, Sendable { case aac = "AAC", lossless = "Lossless" }
    static let frameRateRange = 1...120
    var resolution: Resolution = .hd
    var frameRate = 30
    var container: Container = .mp4
    var audioQuality: AudioQuality = .aac
}

/// A value model ready to be owned by a session. UserDefaults is currently a
/// compatibility boundary; factory values and normalization live only here.
struct AlbumPreferences: Codable, Equatable, Sendable {
    var appearance = AlbumAppearance()
    var export = AlbumExportProfile()
    static let factory = AlbumPreferences()

    static let exportKeys = ["videoResolution", "videoFramerate", "outputFormat", "audioQuality"]
    static let appearanceKeys = [
        "layoutMode", "verticalAlignment", "metadataPosition", "isCompilation",
        "trackNumberStyle", "coverScale", "fontFamily", "customFontName",
        "titleFontSize", "subtitleFontSize", "trackFontSize", "useCustomColors",
        "separateDiscColors", "customBgColorR", "customBgColorG", "customBgColorB",
        "customTextColorR", "customTextColorG", "customTextColorB",
        "discLabelPosition", "discTransitionDuration"
    ]
    static let keys = exportKeys + appearanceKeys

    init() {}

    init(defaults: UserDefaults, global: Bool = false) {
        self.init(values: Dictionary(uniqueKeysWithValues: Self.keys.compactMap { key in
            defaults.object(forKey: global ? AlbumPreferenceStore.globalKey(key) : key).map { (key, $0) }
        }))
    }

    /// Missing or invalid external values inherit factory values. A legacy Split
    /// metadata position migrates to vertical alignment without changing JSON keys.
    init(values: [String: Any]) {
        self.init()
        func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            (values[key] as? String).flatMap(T.init(rawValue:)) ?? fallback
        }
        func number(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
            guard let value = (values[key] as? NSNumber)?.doubleValue,
                  value.isFinite, range.contains(value) else { return fallback }
            return value
        }
        func flag(_ key: String, _ fallback: Bool) -> Bool { (values[key] as? NSNumber)?.boolValue ?? fallback }
        appearance.layout = choice("layoutMode", appearance.layout)
        appearance.verticalAlignment = choice("verticalAlignment", appearance.verticalAlignment)
        appearance.metadataPosition = choice("metadataPosition", appearance.metadataPosition)
        if values["metadataPosition"] as? String == "Split" {
            appearance.metadataPosition = .top; appearance.verticalAlignment = .split
        }
        appearance.isCompilation = flag("isCompilation", appearance.isCompilation)
        appearance.trackNumbers = (values["trackNumberStyle"] as? NSNumber)
            .flatMap { AlbumAppearance.TrackNumbers(rawValue: $0.intValue) } ?? appearance.trackNumbers
        appearance.coverScale = number("coverScale", appearance.coverScale, AlbumAppearance.coverScaleRange)
        appearance.fontFamily = values["fontFamily"] as? String ?? appearance.fontFamily
        appearance.customFontName = values["customFontName"] as? String ?? appearance.customFontName
        appearance.titleFontSize = number("titleFontSize", appearance.titleFontSize, AlbumAppearance.fontSizeRange)
        appearance.subtitleFontSize = number("subtitleFontSize", appearance.subtitleFontSize, AlbumAppearance.fontSizeRange)
        appearance.trackFontSize = number("trackFontSize", appearance.trackFontSize, AlbumAppearance.fontSizeRange)
        appearance.useCustomColors = flag("useCustomColors", appearance.useCustomColors)
        appearance.separateDiscColors = flag("separateDiscColors", appearance.separateDiscColors)
        appearance.background.red = number("customBgColorR", appearance.background.red, AlbumAppearance.colorRange)
        appearance.background.green = number("customBgColorG", appearance.background.green, AlbumAppearance.colorRange)
        appearance.background.blue = number("customBgColorB", appearance.background.blue, AlbumAppearance.colorRange)
        appearance.text.red = number("customTextColorR", appearance.text.red, AlbumAppearance.colorRange)
        appearance.text.green = number("customTextColorG", appearance.text.green, AlbumAppearance.colorRange)
        appearance.text.blue = number("customTextColorB", appearance.text.blue, AlbumAppearance.colorRange)
        appearance.discLabelPosition = choice("discLabelPosition", appearance.discLabelPosition)
        appearance.discTransitionDuration = number("discTransitionDuration", appearance.discTransitionDuration, AlbumAppearance.discTransitionRange)
        export.resolution = choice("videoResolution", export.resolution)
        export.frameRate = Int(number("videoFramerate", Double(export.frameRate), Double(AlbumExportProfile.frameRateRange.lowerBound)...Double(AlbumExportProfile.frameRateRange.upperBound)).rounded())
        export.container = choice("outputFormat", export.container)
        export.audioQuality = choice("audioQuality", export.audioQuality)
    }

    /// Legacy keys/raw values stay stable for UserDefaults and .mv_settings.json.
    var storageValues: [String: Any] {
        let a = appearance
        return [
            "videoResolution": export.resolution.rawValue, "videoFramerate": export.frameRate,
            "outputFormat": export.container.rawValue, "audioQuality": export.audioQuality.rawValue,
            "layoutMode": a.layout.rawValue, "verticalAlignment": a.verticalAlignment.rawValue,
            "metadataPosition": a.metadataPosition.rawValue, "isCompilation": a.isCompilation,
            "trackNumberStyle": a.trackNumbers.rawValue, "coverScale": a.coverScale,
            "fontFamily": a.fontFamily, "customFontName": a.customFontName,
            "titleFontSize": a.titleFontSize, "subtitleFontSize": a.subtitleFontSize, "trackFontSize": a.trackFontSize,
            "useCustomColors": a.useCustomColors, "separateDiscColors": a.separateDiscColors,
            "customBgColorR": a.background.red, "customBgColorG": a.background.green, "customBgColorB": a.background.blue,
            "customTextColorR": a.text.red, "customTextColorG": a.text.green, "customTextColorB": a.text.blue,
            "discLabelPosition": a.discLabelPosition.rawValue, "discTransitionDuration": a.discTransitionDuration
        ]
    }
}
