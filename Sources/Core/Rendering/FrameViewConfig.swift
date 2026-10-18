import Foundation

struct FrameViewConfig: Equatable, Sendable {
    var layoutMode: String
    var verticalAlignment: String
    var metadataPosition: String
    var isCompilation: Bool
    var trackNumberStyle: Int
    var coverScale: Double
    var fontFamily: String
    var customFontName: String
    var titleFontSize: Double
    var subtitleFontSize: Double
    var trackFontSize: Double
    var useCustomColors: Bool
    var bgR: Double
    var bgG: Double
    var bgB: Double
    var textR: Double
    var textG: Double
    var textB: Double
    var discLabelPosition: String
    
    init(layoutMode: String, verticalAlignment: String, metadataPosition: String, isCompilation: Bool, trackNumberStyle: Int, coverScale: Double, fontFamily: String, customFontName: String, titleFontSize: Double, subtitleFontSize: Double, trackFontSize: Double, useCustomColors: Bool, bgR: Double, bgG: Double, bgB: Double, textR: Double, textG: Double, textB: Double, discLabelPosition: String) {
        self.layoutMode = layoutMode
        self.verticalAlignment = verticalAlignment
        self.metadataPosition = metadataPosition
        self.isCompilation = isCompilation
        self.trackNumberStyle = trackNumberStyle
        self.coverScale = coverScale
        self.fontFamily = fontFamily
        self.customFontName = customFontName
        self.titleFontSize = titleFontSize
        self.subtitleFontSize = subtitleFontSize
        self.trackFontSize = trackFontSize
        self.useCustomColors = useCustomColors
        self.bgR = bgR
        self.bgG = bgG
        self.bgB = bgB
        self.textR = textR
        self.textG = textG
        self.textB = textB
        self.discLabelPosition = discLabelPosition
    }
    
    init(appearance: AlbumAppearance) {
        layoutMode = appearance.layout.rawValue
        verticalAlignment = appearance.verticalAlignment.rawValue
        metadataPosition = appearance.metadataPosition.rawValue
        isCompilation = appearance.isCompilation
        trackNumberStyle = appearance.trackNumbers.rawValue
        coverScale = appearance.coverScale
        fontFamily = appearance.fontFamily
        customFontName = appearance.customFontName
        titleFontSize = appearance.titleFontSize
        subtitleFontSize = appearance.subtitleFontSize
        trackFontSize = appearance.trackFontSize
        useCustomColors = appearance.useCustomColors
        bgR = appearance.background.red
        bgG = appearance.background.green
        bgB = appearance.background.blue
        textR = appearance.text.red
        textG = appearance.text.green
        textB = appearance.text.blue
        discLabelPosition = appearance.discLabelPosition.rawValue
    }

    init(defaults: UserDefaults = .standard) {
        self.init(appearance: AlbumPreferences(defaults: defaults).appearance)
    }
}
