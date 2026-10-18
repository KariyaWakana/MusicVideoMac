import Foundation

enum AlbumSettingsError: LocalizedError {
    case unsupportedVersion(Int)
    case invalidPath(String)
    case noAlbumDirectory
    case coverEncodingFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version):
            return L10n.format("Settings format %lld is not supported. The original file has not been overwritten.", Int64(version))
        case .invalidPath(let path): return L10n.format("Unsafe album-relative path: %@", path)
        case .noAlbumDirectory: return L10n.text("No album folder is available for saving.")
        case .coverEncodingFailed: return L10n.text("The cover could not be encoded. Settings have not been saved.")
        }
    }
}

/// A portable identity within the album, not a basename and not an absolute path.
enum AlbumSourcePath {
    static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else { return false }
        return path.components(separatedBy: "/").allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    static func relativePath(for filePath: String, in directory: URL) throws -> String {
        let root = directory.standardizedFileURL.path + "/"
        let file = URL(fileURLWithPath: filePath).standardizedFileURL.path
        guard file.hasPrefix(root) else { throw AlbumSettingsError.invalidPath(filePath) }
        let relative = String(file.dropFirst(root.count))
        guard isSafe(relative) else { throw AlbumSettingsError.invalidPath(relative) }
        return relative
    }

    static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping }
}

struct AlbumSettingsValidation {
    var settings: AlbumSettingsData
    var warnings: [String]
}

/// External JSON is untrusted input. Rendering and controls receive the same normalized values.
enum AlbumSettingsValidator {
    static let currentVersion = 2

    static func validate(_ input: AlbumSettingsData) throws -> AlbumSettingsValidation {
        if let version = input.schemaVersion, !(1...currentVersion).contains(version) {
            throw AlbumSettingsError.unsupportedVersion(version)
        }
        var value = input
        var warnings = [String]()
        func number(_ key: WritableKeyPath<AlbumSettingsData, Double?>, _ range: ClosedRange<Double>, _ name: String) {
            if let n = value[keyPath: key], !n.isFinite || !range.contains(n) {
                value[keyPath: key] = nil
                warnings.append(L10n.format("Ignored invalid %@.", L10n.text(name)))
            }
        }
        func choice(_ key: WritableKeyPath<AlbumSettingsData, String?>, _ choices: [String], _ name: String) {
            if let text = value[keyPath: key], !choices.contains(text) {
                value[keyPath: key] = nil
                warnings.append(L10n.format("Ignored invalid %@.", L10n.text(name)))
            }
        }
        number(\.coverScale, AlbumAppearance.coverScaleRange, "cover scale")
        for key in [\AlbumSettingsData.titleFontSize, \.subtitleFontSize, \.trackFontSize] {
            number(key, AlbumAppearance.fontSizeRange, "font size")
        }
        for key in [\AlbumSettingsData.bgR, \.bgG, \.bgB, \.textR, \.textG, \.textB] {
            number(key, AlbumAppearance.colorRange, "color component")
        }
        number(\.discTransitionDuration, AlbumAppearance.discTransitionRange, "disc transition duration")
        choice(\.layoutMode, AlbumAppearance.Layout.allCases.map(\.rawValue), "layout")
        choice(\.verticalAlignment, AlbumAppearance.VerticalAlignment.allCases.map(\.rawValue), "vertical alignment")
        choice(\.metadataPosition, AlbumAppearance.MetadataPosition.allCases.map(\.rawValue) + ["Split"], "metadata position")
        choice(\.discLabelPosition, AlbumAppearance.DiscLabelPosition.allCases.map(\.rawValue), "disc label position")
        choice(\.videoResolution, AlbumExportProfile.Resolution.allCases.map(\.rawValue), "resolution")
        choice(\.outputFormat, AlbumExportProfile.Container.allCases.map(\.rawValue), "output format")
        choice(\.audioQuality, AlbumExportProfile.AudioQuality.allCases.map(\.rawValue), "audio quality")
        choice(\.cjkVariant, ["Auto", "SC", "TC", "JP", "KR"], "CJK variant")
        if let n = value.videoFramerate, !AlbumExportProfile.frameRateRange.contains(n) {
            value.videoFramerate = nil; warnings.append(L10n.text("Ignored invalid frame rate."))
        }
        if let n = value.trackNumberStyle, AlbumAppearance.TrackNumbers(rawValue: n) == nil {
            value.trackNumberStyle = nil; warnings.append(L10n.text("Ignored invalid track numbering."))
        }
        if value.audioQuality == "Lossless", value.outputFormat != "mov" {
            value.outputFormat = "mov"; warnings.append(L10n.text("Lossless output uses MOV."))
        }
        if let path = value.coverFilename, !AlbumSourcePath.isSafe(path) {
            throw AlbumSettingsError.invalidPath(path)
        }
        for key in [\AlbumSettingsData.discBgColors, \.discTextColors] {
            if let colors = value[keyPath: key] {
                value[keyPath: key] = colors.filter { pair in
                    let valid = (Int(pair.key) ?? 0) > 0 && AlbumMetadata.validColor(pair.value) != nil
                    if !valid { warnings.append(L10n.format("Ignored invalid disc color for %@.", pair.key)) }
                    return valid
                }
            }
        }
        var chapterIDs = Set<UUID>()
        value.chapters = value.chapters?.compactMap { original in
            guard chapterIDs.insert(original.id).inserted else {
                warnings.append(L10n.text("Ignored duplicate chapter identity.")); return nil
            }
            var chapter = original
            if let rgb = chapter.backgroundColor, AlbumMetadata.validColor(rgb) == nil {
                chapter.backgroundColor = nil; warnings.append(L10n.text("Ignored invalid chapter background."))
            }
            if let rgb = chapter.textColor, AlbumMetadata.validColor(rgb) == nil {
                chapter.textColor = nil; warnings.append(L10n.text("Ignored invalid chapter text color."))
            }
            if let gap = chapter.gapBefore, !gap.isFinite || gap < 0 {
                chapter.gapBefore = nil; warnings.append(L10n.text("Ignored invalid chapter gap."))
            }
            return chapter
        }
        value.trackEdits = value.trackEdits?.compactMap { original in
            var edit = original
            if let path = edit.relativePath, !AlbumSourcePath.isSafe(path) {
                warnings.append(L10n.format("Ignored unsafe track path: %@.", edit.filename)); return nil
            }
            if let start = edit.audioStartTime, !start.isFinite || start < 0 {
                warnings.append(L10n.format("Ignored invalid track start: %@.", edit.filename)); return nil
            }
            if let duration = edit.duration, !duration.isFinite || duration <= 0 {
                warnings.append(L10n.format("Ignored invalid track duration: %@.", edit.filename)); return nil
            }
            if let disc = edit.discNumber, disc < 1 {
                edit.discNumber = nil; warnings.append(L10n.format("Ignored invalid disc number: %@.", edit.filename))
            }
            if let id = edit.chapterID, !chapterIDs.contains(id) {
                edit.chapterID = nil; warnings.append(L10n.format("Ignored missing chapter reference: %@.", edit.filename))
            }
            if var entry = edit.entryTransition, !entry.addedSilence.isFinite || entry.addedSilence < 0 {
                entry.addedSilence = 0; edit.entryTransition = entry
                warnings.append(L10n.format("Ignored invalid section silence: %@.", edit.filename))
            }
            return edit
        }
        return AlbumSettingsValidation(settings: value, warnings: warnings)
    }
}

struct AlbumTrackRestoration {
    let tracks: [Track]
    let warnings: [String]
}

enum AlbumTrackRestorer {
    static func restore(_ edits: [AlbumSettingsData.TrackEdit], scanned: [Track], directory: URL, chapters: [AlbumChapter]) -> AlbumTrackRestoration {
        let byFilename = Dictionary(grouping: scanned, by: { AlbumSourcePath.key(URL(fileURLWithPath: $0.filePath).lastPathComponent) })
        let byPath = Dictionary(grouping: scanned, by: { AlbumSourcePath.key((try? AlbumSourcePath.relativePath(for: $0.filePath, in: directory)) ?? $0.filePath) })
        var restored = [Track]()
        var consumed = Set<UUID>()
        var warnings = [String]()
        var ranges = [String: [(Double, Double)]]()
        let chapterIDs = Set(chapters.map(\.id))
        for edit in edits {
            var candidates: [Track]
            if let path = edit.relativePath {
                guard AlbumSourcePath.isSafe(path) else { warnings.append(L10n.format("Unsafe track path: %@.", edit.filename)); continue }
                candidates = byPath[AlbumSourcePath.key(path)] ?? []
            } else {
                candidates = byFilename[AlbumSourcePath.key(edit.filename)] ?? []
                // A disc is only a legacy disambiguation hint, never an override of v2 paths.
                if Set(candidates.map(\.filePath)).count > 1, let disc = edit.discNumber {
                    candidates = candidates.filter { ($0.discNumber ?? 1) == disc }
                }
            }
            guard Set(candidates.map(\.filePath)).count == 1 else {
                warnings.append(L10n.format("Missing or ambiguous audio source: %@. Original tracks kept.", edit.filename))
                continue
            }
            let requestedStart = edit.audioStartTime
            let containing = candidates.filter { track in
                let start = requestedStart ?? track.audioStartTime
                let duration = edit.duration ?? (track.audioStartTime + track.duration - start)
                return start.isFinite && duration.isFinite && duration > 0 &&
                    start >= track.audioStartTime - 0.00001 &&
                    start + duration <= track.audioStartTime + track.duration + 0.00001
            }
            let exact = containing.filter { abs($0.audioStartTime - (requestedStart ?? $0.audioStartTime)) < 0.00001 }
            let matches = exact.isEmpty ? containing : exact
            guard matches.count == 1, let source = matches.first else {
                warnings.append(L10n.format("Invalid or ambiguous audio range: %@. Original tracks kept.", edit.filename))
                continue
            }
            let start = requestedStart ?? source.audioStartTime
            let duration = edit.duration ?? (source.audioStartTime + source.duration - start)
            let previous = ranges[source.filePath, default: []]
            guard !previous.contains(where: { abs($0.0 - start) < 0.00001 && abs($0.1 - duration) < 0.00001 }) else {
                warnings.append(L10n.format("Ignored duplicate audio range: %@.", edit.filename)); continue
            }
            ranges[source.filePath, default: []].append((start, duration))
            var info = source.importInfo ?? TrackImportInfo()
            if edit.title != nil { info.origins["title"] = .savedConfiguration }
            if edit.artist != nil || edit.artistCleared == true { info.origins["artist"] = .savedConfiguration }
            if edit.discNumber != nil { info.origins["disc"] = .savedConfiguration }
            restored.append(Track(title: edit.title ?? source.title, artist: edit.artistCleared == true ? nil : (edit.artist ?? source.artist),
                filePath: source.filePath, discNumber: edit.discNumber ?? source.discNumber,
                audioStartTime: start, duration: duration, artwork: source.artwork,
                detectedBlank: source.detectedBlank, coverOnlyOverride: edit.coverOnlyOverride,
                chapterID: edit.chapterID.flatMap { chapterIDs.contains($0) ? $0 : nil },
                bandcampURL: source.bandcampURL, entryTransition: edit.entryTransition,
                trackNumber: source.trackNumber, importInfo: info))
            consumed.insert(source.id)
        }
        restored.append(contentsOf: scanned.filter { !consumed.contains($0.id) })
        return AlbumTrackRestoration(tracks: restored, warnings: warnings)
    }
}

/// Filesystem boundary only: no UI, global preferences, audio-tag writes or network.
/// The JSON is the commit point. Immutable covers make partial saves recoverable.
struct AlbumSettingsRepository {
    struct Loaded {
        let settings: AlbumSettingsData
        let coverURL: URL?
        let warnings: [String]
    }
    private let write: (Data, URL) throws -> Void

    init(write: @escaping (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.write = write
    }

    func load(from directory: URL) throws -> Loaded? {
        let url = directory.appendingPathComponent(".mv_settings.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let validated = try AlbumSettingsValidator.validate(JSONDecoder().decode(AlbumSettingsData.self, from: Data(contentsOf: url)))
        let cover = directory.appendingPathComponent(validated.settings.coverFilename ?? "cover.png")
        var warnings = validated.warnings
        let hasCover = FileManager.default.fileExists(atPath: cover.path)
        if validated.settings.coverFilename != nil && !hasCover { warnings.append(L10n.text("Saved cover is missing. Original artwork kept.")) }
        return Loaded(settings: validated.settings, coverURL: hasCover ? cover : nil, warnings: warnings)
    }

    @discardableResult
    func save(_ input: AlbumSettingsData, coverPNG: Data?, to directory: URL) throws -> Loaded {
        let manager = FileManager.default
        let settingsURL = directory.appendingPathComponent(".mv_settings.json")
        // Refuse to erase malformed or future-version settings just because loading failed.
        let old = try load(from: directory)
        var validated = try AlbumSettingsValidator.validate(input)
        validated.settings.schemaVersion = AlbumSettingsValidator.currentVersion
        validated.settings.coverFilename = old?.settings.coverFilename
        var newCover: URL?
        do {
            if let coverPNG {
                if let oldURL = old?.coverURL, (try? Data(contentsOf: oldURL)) == coverPNG {
                    validated.settings.coverFilename = old?.settings.coverFilename ?? "cover.png"
                } else {
                    let name = ".mv_cover-\(UUID().uuidString).png"
                    let url = directory.appendingPathComponent(name)
                    newCover = url
                    try write(coverPNG, url)
                    validated.settings.coverFilename = name
                }
            }
            if old != nil, (old?.settings.schemaVersion ?? 1) < AlbumSettingsValidator.currentVersion {
                let backup = directory.appendingPathComponent(".mv_settings.pre-v2.json")
                if !manager.fileExists(atPath: backup.path) { try write(Data(contentsOf: settingsURL), backup) }
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try write(encoder.encode(validated.settings), settingsURL)
        } catch {
            // Only remove the unique cover created by this attempt; never touch old assets.
            if let newCover { try? manager.removeItem(at: newCover) }
            throw error
        }
        let coverURL = validated.settings.coverFilename.map { directory.appendingPathComponent($0) }
        return Loaded(settings: validated.settings, coverURL: coverURL, warnings: validated.warnings)
    }
}
