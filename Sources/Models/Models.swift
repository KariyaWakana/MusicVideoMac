import Foundation
import AppKit

enum MetadataOrigin: String, Equatable {
    case localTag, cueSheet, localConsensus, folderInference, filenameInference
    case savedConfiguration, musicBrainz, bandcamp, user
    var displayName: String {
        switch self {
        case .localTag: return L10n.text("Local tag")
        case .cueSheet: return L10n.text("CUE sheet")
        case .localConsensus: return L10n.text("Local track consensus")
        case .folderInference: return L10n.text("Folder inference")
        case .filenameInference: return L10n.text("Filename inference")
        case .savedConfiguration: return L10n.text("Saved local configuration")
        case .musicBrainz: return "MusicBrainz"
        case .bandcamp: return "Bandcamp"
        case .user: return L10n.text("Manual edit")
        }
    }
}

struct TrackImportInfo: Equatable {
    var origins: [String: MetadataOrigin] = [:]
    var albumFields: [String: String] = [:]
    var warnings: [String] = []
    var isPregap = false
}

struct Track: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var artist: String?
    let filePath: String
    var discNumber: Int?
    var audioStartTime: Double = 0.0
    var duration: Double
    var artwork: NSImage? = nil
    var detectedBlank: Bool = false
    // nil follows verified import detection; explicit choices survive rescans.
    var coverOnlyOverride: Bool? = nil
    var chapterID: UUID? = nil
    // Provenance from a local tag, not a guess based on the filename/codec.
    var bandcampURL: URL? = nil
    var entryTransition: TrackEntryTransition? = nil
    var trackNumber: Int? = nil
    var importInfo: TrackImportInfo? = nil
    var isCoverOnly: Bool { coverOnlyOverride ?? detectedBlank }

    static func isBlankTitle(_ title: String) -> Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "[blank]"
    }
}

// Entry presentation belongs to a physical playback position, not a shared chapter.
struct TrackEntryTransition: Codable, Equatable {
    enum Style: String, Codable, CaseIterable {
        case standard
        case fadeThroughBlank
    }
    var style: Style = .standard
    var addedSilence: Double = 0
}

struct TrackRevealFrame: Equatable {
    let outgoing: Int
    let incoming: Int
    let elapsed: Double
    let duration: Double
    var fadeOut: Double? = nil
    var fadeIn: Double? = nil
    var fadeDuration: Double { min(1, max(0, duration) / 2) }
    var fadeOutDuration: Double { min(fadeDuration, max(0, fadeOut ?? fadeDuration)) }
    var fadeInDuration: Double { min(fadeDuration, max(0, fadeIn ?? fadeDuration)) }
    var progress: Double { duration > 0 ? min(1, max(0, elapsed / duration)) : 1 }
    var displayIndex: Int { progress < 0.5 ? outgoing : incoming }
    var colorProgress: Double {
        guard fadeInDuration > 0 else { return progress >= 1 ? 1 : 0 }
        let t = min(1, max(0, (elapsed - duration + fadeInDuration) / fadeInDuration))
        return t * t * (3 - 2 * t)
    }
    var opacity: Double {
        guard duration > 0 else { return 1 }
        let fraction = progress < 0.5
            ? (fadeOutDuration > 0 ? elapsed / fadeOutDuration : 1)
            : (fadeInDuration > 0 ? (duration - elapsed) / fadeInDuration : 1)
        let value = min(1, max(0, fraction))
        return 1 - value * value * (3 - 2 * value)
    }
}

// Logical works are independent of physical discs: one work may span discs.
struct AlbumChapter: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var subtitle: String? = nil
    // Silence inserted BEFORE this chapter, not an audio crossfade.
    var gapBefore: Double? = nil
    var backgroundColor: [Double]? = nil
    var textColor: [Double]? = nil
}

struct AlbumMetadata: Equatable {
    // Keep missing values empty in the domain model. Presentation code may show a
    // placeholder, but loading logic must be able to distinguish missing metadata
    // from a real value.
    var title: String = ""
    var artist: String = ""
    var year: String = ""
    var genre: String = ""
    var coverURL: URL? = nil
    var localCoverPath: String? = nil
    var cjkVariant: String = "Auto"
    var discTitle: String? = nil
    // Album-scoped display names, keyed by the original disc number. They do
    // not create chapters or alter palette/timeline boundaries.
    var discNames: [String: String] = [:]
    var fieldOrigins: [String: MetadataOrigin] = [:]
    var importWarnings: [String] = []

    /// Missing individual credits inherit the album artist for playback/display,
    /// without fabricating a tag or writing that fallback into saved track edits.
    func effectiveArtist(for track: Track) -> String {
        let individual = track.artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !individual.isEmpty { return individual }
        let albumArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return albumArtist.caseInsensitiveCompare("Various Artists") == .orderedSame ? "" : albumArtist
    }

    func visibleTrackArtist(for track: Track, compilation: Bool) -> String {
        let credit = effectiveArtist(for: track)
        return compilation || credit != artist.trimmingCharacters(in: .whitespacesAndNewlines) ? credit : ""
    }
    func discHeading(for disc: Int) -> (title: String, note: String)? {
        let discs = Set(tracks.map { $0.discNumber ?? 1 })
        guard discs.contains(disc) else { return nil }
        let name = discNames[String(disc)]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !name.isEmpty { return ("Disc \(disc)", name) }
        let legacy = discTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !legacy.isEmpty { return (legacy, "") }
        return discs.count > 1 ? ("Disc \(disc)", "") : nil
    }
    func discLabel(for disc: Int) -> String {
        guard let heading = discHeading(for: disc) else { return "" }
        return heading.note.isEmpty ? heading.title : heading.title + " · " + heading.note
    }
    var tracks: [Track] = []
    var chapters: [AlbumChapter] = []
    // Album-local preference: disabling preserves the saved chapter palettes.
    var separateChapterColors: Bool = false
    var hasChapterGrouping: Bool { tracks.indices.contains { chapter(at: $0) != nil } }

    func chapter(at index: Int) -> AlbumChapter? {
        guard tracks.indices.contains(index), let id = tracks[index].chapterID else { return nil }
        return chapters.first { $0.id == id }
    }

    func sameVisualContext(_ a: Int, _ b: Int) -> Bool {
        guard tracks.indices.contains(a), tracks.indices.contains(b) else { return false }
        return (tracks[a].discNumber ?? 1) == (tracks[b].discNumber ?? 1) && chapter(at: a)?.id == chapter(at: b)?.id
    }

    enum Boundary { case track, chapter, disc }
    func boundary(after index: Int) -> Boundary? {
        guard tracks.indices.contains(index), tracks.indices.contains(index + 1) else { return nil }
        if (tracks[index].discNumber ?? 1) != (tracks[index + 1].discNumber ?? 1) { return .disc }
        return chapter(at: index)?.id != chapter(at: index + 1)?.id ? .chapter : .track
    }

    static let chapterGapSliderRange: ClosedRange<Double> = 0...60
    static func safeChapterGap(_ value: Double) -> Double {
        value.isFinite ? max(0, value) : 0
    }

    static func safeGap(_ value: Double) -> Double { value.isFinite ? min(10, max(0, value)) : 0 }
    static func validColor(_ components: [Double]?) -> [Double]? {
        guard let components, components.count == 3,
              components.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return nil }
        return components
    }

    func gap(after index: Int, discGap: Double) -> Double {
        guard let boundary = boundary(after: index), !tracks[index].isCoverOnly, !tracks[index + 1].isCoverOnly else { return 0 }
        if boundary != .disc, let entry = tracks[index + 1].entryTransition {
            return Self.safeChapterGap(entry.addedSilence)
        }
        switch boundary {
        case .disc: return Self.safeGap(discGap)
        case .chapter: return Self.safeChapterGap(chapter(at: index + 1)?.gapBefore ?? 0)
        case .track: return 0
        }
    }

    func entryTransition(at index: Int) -> TrackEntryTransition {
        guard tracks.indices.contains(index) else { return TrackEntryTransition() }
        if let entry = tracks[index].entryTransition { return entry }
        let legacyGap = index > 0 && boundary(after: index - 1) == .chapter
            ? chapter(at: index)?.gapBefore ?? 0 : 0
        return TrackEntryTransition(addedSilence: Self.safeChapterGap(legacyGap))
    }

    // Physical adjacency matters here. Chapter membership must not split the wait.
    func precedingBlankInterval(before index: Int) -> Range<Int> {
        guard tracks.indices.contains(index) else { return index..<index }
        var start = index
        let disc = tracks[index].discNumber ?? 1
        while start > 0, tracks[start - 1].isCoverOnly,
              (tracks[start - 1].discNumber ?? 1) == disc { start -= 1 }
        return start..<index
    }

    func revealTarget(forBlank index: Int) -> Int? {
        guard tracks.indices.contains(index), tracks[index].isCoverOnly else { return nil }
        let disc = tracks[index].discNumber ?? 1
        var next = index + 1
        while next < tracks.count, tracks[next].isCoverOnly,
              (tracks[next].discNumber ?? 1) == disc { next += 1 }
        guard next < tracks.count, (tracks[next].discNumber ?? 1) == disc,
              entryTransition(at: next).style == .fadeThroughBlank else { return nil }
        return next
    }

    func sharesBlankInterval(_ first: Int, _ second: Int) -> Bool {
        guard tracks.indices.contains(first), tracks.indices.contains(second),
              tracks[first].isCoverOnly, tracks[second].isCoverOnly else { return false }
        if sameVisualContext(first, second) { return true }
        return revealTarget(forBlank: first).map { $0 == revealTarget(forBlank: second) } ?? false
    }

    func blankRevealFrame(at index: Int, next: Int? = nil, progress: Double = 0) -> TrackRevealFrame? {
        let blankIndex = tracks.indices.contains(index) && tracks[index].isCoverOnly ? index : next
        guard let blankIndex, let target = revealTarget(forBlank: blankIndex) else { return nil }
        let run = precedingBlankInterval(before: target)
        let source = run.lowerBound > 0 && (tracks[run.lowerBound - 1].discNumber ?? 1) == (tracks[target].discNumber ?? 1)
            ? run.lowerBound - 1 : target
        // The existing audio owns the clock; fades fit inside its first/last track.
        // Map each edge to the same reveal curve used by inserted silence.
        let duration = run.reduce(0.0) { $0 + tracks[$1].duration }
        let fadeOut = min(1, max(0, tracks[run.lowerBound].duration) / 2)
        let fadeIn = min(1, max(0, tracks[run.upperBound - 1].duration) / 2)
        let elapsed: Double
        if index == source && next == run.lowerBound { elapsed = progress * fadeOut }
        else if index == run.upperBound - 1 && next == target { elapsed = duration - fadeIn + progress * fadeIn }
        else { elapsed = duration / 2 }
        return TrackRevealFrame(outgoing: source, incoming: target, elapsed: elapsed, duration: duration, fadeOut: fadeOut, fadeIn: fadeIn)
    }

    // Ordered contiguous sections; never sort/recombine repeated work names or
    // move hidden songs ahead of a later work. Blank audio is omitted visually.
    var visualSections: [[Int]] {
        var result = [[Int]]()
        for i in tracks.indices where !tracks[i].isCoverOnly {
            if let previous = result.last?.last, sameVisualContext(previous, i),
               (previous..<i).allSatisfy({ sameVisualContext($0, i) }),
               isHiddenTrack(at: previous) == isHiddenTrack(at: i),
               tracks[i].entryTransition?.style != .fadeThroughBlank {
                result[result.count - 1].append(i)
            } else { result.append([i]) }
        }
        return result
    }

    mutating func assignChapter(from trackID: UUID, to chapterID: UUID?) {
        guard let start = tracks.firstIndex(where: { $0.id == trackID }),
              chapterID == nil || chapters.contains(where: { $0.id == chapterID }) else { return }
        let oldID = tracks[start].chapterID
        let disc = tracks[start].discNumber ?? 1
        var end = start + 1
        while end < tracks.count, (tracks[end].discNumber ?? 1) == disc, tracks[end].chapterID == oldID { end += 1 }
        for i in start..<end { tracks[i].chapterID = chapterID }
    }

    mutating func removeChapter(_ id: UUID) {
        chapters.removeAll { $0.id == id }
        for i in tracks.indices where tracks[i].chapterID == id { tracks[i].chapterID = nil }
    }

    func isHiddenTrack(at index: Int) -> Bool {
        guard tracks.indices.contains(index), !tracks[index].isCoverOnly else { return false }
        let preceding = Array(tracks.indices.prefix(index).reversed().prefix { sameVisualContext($0, index) }.map { tracks[$0] })
        guard let blank = preceding.firstIndex(where: { $0.isCoverOnly }) else { return false }
        // An opening silent track alone is not evidence of a hidden-song section.
        return preceding.dropFirst(blank + 1).contains { !$0.isCoverOnly }
    }

    // A deliberately revealed section remains selectable even when its chapter
    // differs from the preceding blank tracks. This is presentation, not an
    // inference that every chapter using this effect is a hidden song.
    func isRevealSection(at index: Int) -> Bool {
        guard tracks.indices.contains(index), !tracks[index].isCoverOnly else { return false }
        var current = index
        while true {
            if let entry = tracks[current].entryTransition { return entry.style == .fadeThroughBlank }
            guard current > 0, sameVisualContext(current - 1, current),
                  !tracks[current - 1].isCoverOnly else { return false }
            current -= 1
        }
    }

    func startsHiddenSection(at index: Int) -> Bool {
        isHiddenTrack(at: index) && (index == 0 || !sameVisualContext(index - 1, index) || !isHiddenTrack(at: index - 1))
    }

    func blankRun(at index: Int) -> Range<Int> {
        guard tracks.indices.contains(index), tracks[index].isCoverOnly else { return index..<index }
        var end = index
        while end < tracks.count, sharesBlankInterval(end, index) { end += 1 }
        return index..<end
    }

    func blankSummary(at index: Int) -> String {
        let run = blankRun(at: index)
        let seconds = Int(run.reduce(0.0) { $0 + tracks[$1].duration }.rounded())
        return L10n.format("Blank interval · %d tracks · %d:%02d · Track list hidden", Int32(run.count), Int32(seconds / 60), Int32(seconds % 60))
    }

    // Rendering Overrides
    var overrideBgColor: [Double]? = nil
    var overrideTextColor: [Double]? = nil
    var overrideDiscLabelPosition: String? = nil

    // Per-Disc Color Mappings for multi-disc continuous rendering
    var discBgColors: [String: [Double]]? = nil
    var discTextColors: [String: [Double]]? = nil
}

struct AlbumSettingsData: Codable {
    // nil is the legacy format. Versioning is independent of the app version.
    var schemaVersion: Int? = nil
    var coverFilename: String? = nil
    var discNames: [String: String]? = nil
    var metaTitle: String?
    var metaArtist: String?
    var metaYear: String?
    var metaGenre: String?

    struct TrackEdit: Codable {
        var filename: String
        var title: String?
        var artist: String?
        var discNumber: Int?
        var audioStartTime: Double?
        var duration: Double?
        var coverOnlyOverride: Bool?
        var chapterID: UUID? = nil
        var entryTransition: TrackEntryTransition? = nil
        var relativePath: String? = nil
        // nil retains legacy "missing means inherit local tag" semantics.
        var artistCleared: Bool? = nil
    }
    var trackEdits: [TrackEdit]?
    var chapters: [AlbumChapter]? = nil
    var separateChapterColors: Bool? = nil

    // Layout Settings
    var layoutMode: String?
    var verticalAlignment: String?
    var metadataPosition: String?
    var isCompilation: Bool?
    var trackNumberStyle: Int?
    var coverScale: Double?
    var fontFamily: String?
    var customFontName: String?
    var cjkVariant: String?
    var titleFontSize: Double?
    var subtitleFontSize: Double?
    var trackFontSize: Double?

    // Per-Disc Color Storage (String keys like "1", "2" mapping to [R, G, B])
    var discBgColors: [String: [Double]]?
    var discTextColors: [String: [Double]]?
    var discLabelPosition: String? // "Hidden", "Right of Title", "Left of Title", "Subtitle", "Above Tracks"
    var separateDiscColors: Bool?
    var discTransitionDuration: Double?

    var useCustomColors: Bool?

    // Custom Colors
    var bgR: Double?
    var bgG: Double?
    var bgB: Double?
    var textR: Double?
    var textG: Double?
    var textB: Double?

    // Album-specific export profile. Performance and hardware preferences remain
    // application-wide and are intentionally not stored in the album folder.
    var videoResolution: String?
    var videoFramerate: Int?
    var outputFormat: String?
    var audioQuality: String?
}

enum AlbumPreferenceScope: Equatable {
    case current
    case defaults

    func storageKey(_ key: String) -> String {
        self == .defaults ? AlbumPreferenceStore.globalKey(key) : key
    }
}

@MainActor
enum AlbumPreferenceStore {
    nonisolated private static let globalPrefix = "albumDefault."
    private static let migrationKey = "albumDefaultsMigrationVersion"

    static let keys = [
        "videoResolution", "videoFramerate", "outputFormat", "audioQuality",
        "layoutMode", "verticalAlignment", "metadataPosition", "isCompilation",
        "trackNumberStyle", "coverScale", "fontFamily", "customFontName",
        "titleFontSize", "subtitleFontSize", "trackFontSize", "useCustomColors",
        "separateDiscColors", "customBgColorR", "customBgColorG", "customBgColorB",
        "customTextColorR", "customTextColorG", "customTextColorB",
        "discLabelPosition", "discTransitionDuration"
    ]

    static let appearanceKeys = Array(keys.dropFirst(4))

    nonisolated static func globalKey(_ key: String) -> String {
        globalPrefix + key
    }

    static func prepareGlobalDefaults(in defaults: UserDefaults = .standard) {
        guard defaults.integer(forKey: migrationKey) < 1 else { return }

        for key in keys {
            let destinationKey = globalKey(key)
            guard defaults.object(forKey: destinationKey) == nil else { continue }

            // Existing explicit presets outrank the legacy working value.
            let value = defaults.object(forKey: "preset_\(key)")
                ?? defaults.object(forKey: key)
                ?? factoryValue(for: key)
            defaults.set(value, forKey: destinationKey)
        }
        defaults.set(1, forKey: migrationKey)
    }

    static func resetCurrentFromGlobalDefaults(in defaults: UserDefaults = .standard) {
        prepareGlobalDefaults(in: defaults)
        for key in keys {
            defaults.set(
                defaults.object(forKey: globalKey(key)) ?? factoryValue(for: key),
                forKey: key
            )
        }
    }

    static func saveCurrentAppearanceAsGlobalDefaults(in defaults: UserDefaults = .standard) {
        for key in appearanceKeys {
            defaults.set(defaults.object(forKey: key) ?? factoryValue(for: key), forKey: globalKey(key))
        }
    }

    static func restoreCurrentFactoryDefaults(in defaults: UserDefaults = .standard) {
        for key in keys {
            defaults.set(factoryValue(for: key), forKey: key)
        }
    }

    static func restoreGlobalFactoryDefaults(in defaults: UserDefaults = .standard) {
        for key in keys {
            defaults.set(factoryValue(for: key), forKey: globalKey(key))
        }
    }

    private static func factoryValue(for key: String) -> Any {
        switch key {
        case "videoResolution": return "1080p"
        case "videoFramerate": return 30
        case "outputFormat": return "mp4"
        case "audioQuality": return "AAC"
        case "layoutMode": return "Left"
        case "verticalAlignment": return "Center"
        case "metadataPosition": return "Top"
        case "isCompilation": return false
        case "trackNumberStyle": return 0
        case "coverScale": return 1.0
        case "fontFamily": return "Lexend"
        case "customFontName": return ""
        case "titleFontSize": return 64.0
        case "subtitleFontSize": return 20.0
        case "trackFontSize": return 24.0
        case "useCustomColors", "separateDiscColors": return false
        case "customBgColorR", "customBgColorG", "customBgColorB": return 0.2
        case "customTextColorR", "customTextColorG", "customTextColorB": return 1.0
        case "discLabelPosition": return "Right of Title"
        case "discTransitionDuration": return 3.0
        default: preconditionFailure("Unknown album preference key: \(key)")
        }
    }
}
