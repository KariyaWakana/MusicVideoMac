import AppKit

/// Only album keys cross this boundary, never an entire UserDefaults domain.
struct AlbumPreferenceSnapshot: Equatable {
    var values: [String: Any]

    @MainActor
    init(defaults: UserDefaults, global: Bool = false) {
        values = [:]
        for key in AlbumPreferenceStore.keys {
            values[key] = defaults.object(forKey: global ? AlbumPreferenceStore.globalKey(key) : key)
        }
    }

    @MainActor
    func apply(to defaults: UserDefaults) {
        for key in AlbumPreferenceStore.keys {
            if let value = values[key] { defaults.set(value, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        NSDictionary(dictionary: lhs.values).isEqual(to: rhs.values)
    }
}

struct AlbumEditSnapshot: Equatable {
    let meta: AlbumMetadata
    let cover: NSImage?
    let discBackgrounds: [String: [Double]]
    let discTexts: [String: [Double]]
    let preferences: AlbumPreferenceSnapshot

    init(session: AlbumSession, preferences: AlbumPreferenceSnapshot) {
        meta = session.meta; cover = session.coverImage
        discBackgrounds = session.discBgColors; discTexts = session.discTextColors
        self.preferences = preferences
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.meta == rhs.meta && lhs.cover === rhs.cover && lhs.discBackgrounds == rhs.discBackgrounds
            && lhs.discTexts == rhs.discTexts && lhs.preferences == rhs.preferences
    }
}

/// Shared mapping for staging, current-session restoration, and saving.
enum AlbumSettingsBridge {
    private static let strings: [(String, WritableKeyPath<AlbumSettingsData, String?>)] = [
        ("layoutMode", \.layoutMode), ("verticalAlignment", \.verticalAlignment), ("metadataPosition", \.metadataPosition),
        ("fontFamily", \.fontFamily), ("customFontName", \.customFontName), ("discLabelPosition", \.discLabelPosition),
        ("videoResolution", \.videoResolution), ("outputFormat", \.outputFormat), ("audioQuality", \.audioQuality)
    ]
    private static let doubles: [(String, WritableKeyPath<AlbumSettingsData, Double?>)] = [
        ("coverScale", \.coverScale), ("titleFontSize", \.titleFontSize), ("subtitleFontSize", \.subtitleFontSize),
        ("trackFontSize", \.trackFontSize), ("customBgColorR", \.bgR), ("customBgColorG", \.bgG), ("customBgColorB", \.bgB),
        ("customTextColorR", \.textR), ("customTextColorG", \.textG), ("customTextColorB", \.textB),
        ("discTransitionDuration", \.discTransitionDuration)
    ]
    private static let bools: [(String, WritableKeyPath<AlbumSettingsData, Bool?>)] = [
        ("isCompilation", \.isCompilation), ("useCustomColors", \.useCustomColors), ("separateDiscColors", \.separateDiscColors)
    ]
    private static let ints: [(String, WritableKeyPath<AlbumSettingsData, Int?>)] = [
        ("trackNumberStyle", \.trackNumberStyle), ("videoFramerate", \.videoFramerate)
    ]

    static func applying(_ settings: AlbumSettingsData, to input: AlbumPreferenceSnapshot) -> AlbumPreferenceSnapshot {
        var result = input
        for (key, path) in strings { if let value = settings[keyPath: path] { result.values[key] = value } }
        for (key, path) in doubles { if let value = settings[keyPath: path] { result.values[key] = value } }
        for (key, path) in bools { if let value = settings[keyPath: path] { result.values[key] = value } }
        for (key, path) in ints { if let value = settings[keyPath: path] { result.values[key] = value } }
        if settings.metadataPosition == "Split" {
            result.values["metadataPosition"] = "Top"; result.values["verticalAlignment"] = "Split"
        }
        return result
    }

    static func capture(session: AlbumSession, preferences: AlbumPreferenceSnapshot) throws -> AlbumSettingsData {
        guard let directory = session.directory else { throw AlbumSettingsError.noAlbumDirectory }
        var value = AlbumSettingsData()
        value.metaTitle = session.meta.title; value.metaArtist = session.meta.artist
        value.metaYear = session.meta.year; value.metaGenre = session.meta.genre; value.cjkVariant = session.meta.cjkVariant
        value.chapters = session.meta.chapters; value.discNames = session.meta.discNames
        value.separateChapterColors = session.meta.separateChapterColors
        value.discBgColors = session.discBgColors; value.discTextColors = session.discTextColors
        value.trackEdits = try session.meta.tracks.map { track in
            AlbumSettingsData.TrackEdit(filename: URL(fileURLWithPath: track.filePath).lastPathComponent,
                title: track.title, artist: track.artist, discNumber: track.discNumber, audioStartTime: track.audioStartTime,
                duration: track.duration, coverOnlyOverride: track.coverOnlyOverride, chapterID: track.chapterID,
                entryTransition: track.entryTransition, relativePath: try AlbumSourcePath.relativePath(for: track.filePath, in: directory),
                artistCleared: track.artist == nil ? true : nil)
        }
        for (key, path) in strings { value[keyPath: path] = preferences.values[key] as? String }
        for (key, path) in doubles { value[keyPath: path] = (preferences.values[key] as? NSNumber)?.doubleValue }
        for (key, path) in bools { value[keyPath: path] = (preferences.values[key] as? NSNumber)?.boolValue }
        for (key, path) in ints { value[keyPath: path] = (preferences.values[key] as? NSNumber)?.intValue }
        return value
    }

    static func apply(_ loaded: AlbumSettingsRepository.Loaded, to session: inout AlbumSession) {
        let settings = loaded.settings
        session.settingsWarnings = loaded.warnings
        if let url = loaded.coverURL {
            if let data = try? Data(contentsOf: url), let cover = NSImage(data: data) {
                session.coverImage = cover; session.meta.coverURL = url
            } else { session.settingsWarnings.append(L10n.text("Saved cover could not be decoded. Original artwork kept.")) }
        }
        for (field, value) in [("title", settings.metaTitle), ("artist", settings.metaArtist),
                               ("year", settings.metaYear), ("genre", settings.metaGenre)] where value != nil {
            session.savedMetadataFields.insert(field)
            session.meta.fieldOrigins[field] = .savedConfiguration
        }
        if let v = settings.metaTitle { session.meta.title = v }
        if let v = settings.metaArtist { session.meta.artist = v }
        if let v = settings.metaYear { session.meta.year = v }
        if let v = settings.metaGenre { session.meta.genre = v }
        if let v = settings.cjkVariant { session.meta.cjkVariant = v }
        session.meta.chapters = settings.chapters ?? []; session.meta.discNames = settings.discNames ?? [:]
        session.meta.separateChapterColors = settings.separateChapterColors
            ?? session.meta.chapters.contains { $0.backgroundColor != nil || $0.textColor != nil }
        session.discBgColors = settings.discBgColors ?? [:]; session.discTextColors = settings.discTextColors ?? [:]
        if let edits = settings.trackEdits, let directory = session.directory {
            let restored = AlbumTrackRestorer.restore(edits, scanned: session.meta.tracks, directory: directory, chapters: session.meta.chapters)
            session.meta.tracks = restored.tracks; session.settingsWarnings += restored.warnings
        }
    }
}
