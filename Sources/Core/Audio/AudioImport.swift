import Foundation
import AppKit

/// Deterministic ordering/consensus, independent of task completion order.
enum AudioImportMerger {
    /// MP4 trkn/disk payload: reserved UInt16, current UInt16, total UInt16
    /// (big endian), with an optional final reserved UInt16. Never parse total
    /// as current, nor interpret arbitrary binary metadata as an integer.
    static func mp4Number(_ value: Any) -> Int? {
        if let number = positiveNumber(value) { return number }
        guard let data = value as? Data, data.count == 6 || data.count == 8 else { return nil }
        let bytes = Array(data)
        guard bytes[0] == 0, bytes[1] == 0 else { return nil }
        let current = Int(bytes[2]) * 256 + Int(bytes[3])
        return current > 0 ? current : nil
    }

    static func positiveNumber(_ value: Any) -> Int? {
        let number: Int?
        if let value = value as? NSNumber { number = value.intValue }
        else if let value = value as? String { number = Int(value.split(separator: "/").first?.trimmingCharacters(in: .whitespaces) ?? "") }
        else { number = nil }
        return number.flatMap { $0 > 0 ? $0 : nil }
    }

    static func sourceKey(_ url: URL) -> String {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        let path = resolved.path.precomposedStringWithCanonicalMapping
        let sensitive = try? resolved.deletingLastPathComponent().resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
        return sensitive == false ? path.lowercased() : path
    }
    static func ordered(_ tracks: [Track]) -> [Track] {
        tracks.sorted {
            let a = $0.discNumber ?? 1, b = $1.discNumber ?? 1
            if a != b { return a < b }
            let x = $0.trackNumber ?? filenameNumber($0.filePath) ?? Int.max
            let y = $1.trackNumber ?? filenameNumber($1.filePath) ?? Int.max
            if x != y { return x < y }
            let order = $0.filePath.compare($1.filePath, options: [.numeric, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            return order == .orderedSame ? $0.filePath < $1.filePath : order == .orderedAscending
        }
    }

    private static func filenameNumber(_ path: String) -> Int? {
        let name = URL(fileURLWithPath: path).lastPathComponent
        let digits = name.prefix { $0.isNumber }
        return Int(digits)
    }

    static func summarize(_ tracks: [Track]) -> (fields: [String: String], origins: [String: MetadataOrigin], warnings: [String], artwork: NSImage?) {
        var fields: [String: String] = [:], origins: [String: MetadataOrigin] = [:]
        var warnings = tracks.flatMap { $0.importInfo?.warnings ?? [] }
        for field in ["title", "artist", "year", "genre"] {
            let candidates = tracks.compactMap { track -> (String, MetadataOrigin)? in
                guard let value = track.importInfo?.albumFields[field]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
                return (value, track.importInfo?.origins["album.\(field)"] ?? .localTag)
            }
            let counts = candidates.reduce(into: [String: Int]()) { $0[$1.0, default: 0] += 1 }
            // Majority first; ties preserve deterministic track order, never network timing.
            if let highest = counts.values.max(), let selected = candidates.first(where: { counts[$0.0] == highest }) {
                fields[field] = selected.0; origins[field] = selected.1
                if counts.count > 1 {
                    let values = counts.keys.sorted().joined(separator: " | ")
                    warnings.append(L10n.format("Conflicting local %@: %@. Selected: %@. Review album information.", L10n.fieldName(field), values, selected.0))
                }
            }
        }
        if fields["artist"] == nil {
            let artists = tracks.compactMap { track -> String? in
                guard track.importInfo?.origins["artist"] == .localTag || track.importInfo?.origins["artist"] == .cueSheet,
                      let artist = track.artist?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty else { return nil }
                return artist
            }
            let unique = Set(artists)
            if unique.count == 1 { fields["artist"] = artists.first; origins["artist"] = .localConsensus }
            else if unique.count > 1 { fields["artist"] = "Various Artists"; origins["artist"] = .localConsensus }
        }
        var seen = Set<String>()
        warnings = warnings.filter { seen.insert($0).inserted }
        return (fields, origins, warnings, tracks.first(where: { $0.artwork != nil })?.artwork)
    }
}

struct CueImportResult {
    var tracks: [Track] = []
    var albumTitle: String?
    var albumArtist: String?
    var warnings: [String] = []
}

/// A CUE is accepted as a complete unit. Invalid ranges leave ordinary audio
/// imports intact rather than silently suppressing or truncating their sources.
enum CueSheetParser {
    private struct RawTrack {
        var file: String
        var number: Int
        var title: String?
        var artist: String?
        var start: Double?
    }

    static func referencedFiles(_ content: String, directory: URL) -> [URL] {
        var seen = Set<String>()
        return content.components(separatedBy: .newlines).compactMap { line in
            let parts = command(line)
            guard parts.name == "FILE", let name = fileName(parts.value), !name.isEmpty,
                  !name.hasPrefix("/") else { return nil }
            let url = directory.appendingPathComponent(name).standardizedFileURL
            guard url.path.hasPrefix(directory.standardizedFileURL.path + "/") else { return nil }
            return seen.insert(url.path).inserted ? url : nil
        }
    }

    static func decode(_ data: Data) -> String? {
        // Japanese legacy CUEs commonly use Shift-JIS; never silently decode as
        // lossy UTF-8 and thereby point at a different filename.
        for encoding: String.Encoding in [.utf8, .utf16, .shiftJIS, .japaneseEUC] {
            if let value = String(data: data, encoding: encoding), value.contains("FILE") || value.lowercased().contains("file") { return value }
        }
        return nil
    }

    static func parse(_ content: String, at cueURL: URL, sources: [Track]) -> CueImportResult {
        var result = CueImportResult()
        var file = "", raw: [RawTrack] = [], current: RawTrack?
        var unsupported = false, invalid = false
        func flush() { if let current { raw.append(current) }; current = nil }
        for line in content.components(separatedBy: .newlines) {
            let parts = command(line)
            switch parts.name {
            case "FILE":
                flush(); file = fileName(parts.value) ?? ""
                if file.isEmpty || file.hasPrefix("/") { invalid = true }
            case "TRACK":
                flush()
                let fields = parts.value.split(whereSeparator: { $0.isWhitespace })
                guard fields.count >= 2, let number = Int(fields[0]), number > 0 else { invalid = true; continue }
                if fields[1].uppercased() == "AUDIO" { current = RawTrack(file: file, number: number) }
                else { unsupported = true }
            case "TITLE":
                if current != nil { current?.title = text(parts.value) }
                else if raw.isEmpty { result.albumTitle = text(parts.value) }
            case "PERFORMER":
                if current != nil { current?.artist = text(parts.value) }
                else if raw.isEmpty { result.albumArtist = text(parts.value) }
            case "INDEX":
                let fields = parts.value.split(whereSeparator: { $0.isWhitespace })
                if fields.first == "01" {
                    guard fields.count == 2, let value = timestamp(String(fields[1])), current?.start == nil else { invalid = true; continue }
                    current?.start = value
                }
            default: break
            }
        }
        flush()
        let known = Dictionary(sources.map { (AudioImportMerger.sourceKey(URL(fileURLWithPath: $0.filePath)), $0) }, uniquingKeysWith: { first, _ in first })
        var usedRanges: [String: [Range<Double>]] = [:]
        for (index, entry) in raw.enumerated() {
            let url = cueURL.deletingLastPathComponent().appendingPathComponent(entry.file).standardizedFileURL.resolvingSymlinksInPath()
            guard let source = known[AudioImportMerger.sourceKey(url)], let start = entry.start, start.isFinite,
                  start >= source.audioStartTime, source.duration.isFinite, source.duration > 0 else { invalid = true; break }
            let next = index + 1 < raw.count ? raw[index + 1] : nil
            // CUE INDEX times restart in each FILE; never subtract the next FILE's zero.
            let end = next?.file == entry.file ? next?.start : source.audioStartTime + source.duration
            guard let end, end.isFinite, end > start, end <= source.audioStartTime + source.duration + 0.001 else { invalid = true; break }
            let key = AudioImportMerger.sourceKey(url)
            let range = start..<end
            if usedRanges[key, default: []].contains(where: { $0.overlaps(range) }) { invalid = true; break }
            if usedRanges[key] == nil, start > source.audioStartTime {
                var pregap = Track(title: "[blank]", artist: source.artist, filePath: source.filePath,
                                   discNumber: source.discNumber, audioStartTime: source.audioStartTime,
                                   duration: start - source.audioStartTime, artwork: source.artwork)
                var info = source.importInfo ?? TrackImportInfo()
                info.isPregap = true
                info.warnings.append(L10n.format("Leading audio before CUE INDEX 01 kept as a pregap in %@.", url.lastPathComponent))
                pregap.importInfo = info; pregap.bandcampURL = source.bandcampURL
                result.tracks.append(pregap)
            }
            usedRanges[key, default: []].append(range)
            var track = source
            // Fresh identities for virtual tracks, rather than copying the source UUID.
            track = Track(title: entry.title ?? "Track \(entry.number)", artist: entry.artist ?? result.albumArtist ?? source.artist,
                          filePath: source.filePath, discNumber: source.discNumber, audioStartTime: start,
                          duration: min(end, source.audioStartTime + source.duration) - start, artwork: source.artwork)
            track.bandcampURL = source.bandcampURL; track.trackNumber = entry.number
            var info = source.importInfo ?? TrackImportInfo()
            info.origins["title"] = .cueSheet
            if entry.artist != nil || result.albumArtist != nil { info.origins["artist"] = .cueSheet }
            if let title = result.albumTitle { info.albumFields["title"] = title; info.origins["album.title"] = .cueSheet }
            if let artist = result.albumArtist { info.albumFields["artist"] = artist; info.origins["album.artist"] = .cueSheet }
            track.importInfo = info
            result.tracks.append(track)
        }
        if invalid || unsupported || raw.isEmpty {
            result.tracks = []
            result.warnings = [L10n.format("CUE %@ has unsupported tracks, missing files or invalid INDEX ranges. Original audio files kept.", cueURL.lastPathComponent)]
        }
        return result
    }

    private static func command(_ line: String) -> (name: String, value: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let fields = trimmed.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
        return (fields.first.map { $0.uppercased() } ?? "", fields.count > 1 ? String(fields[1]) : "")
    }

    private static func text(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\""), let end = trimmed.dropFirst().firstIndex(of: "\"") { return String(trimmed[trimmed.index(after: trimmed.startIndex)..<end]) }
        return trimmed
    }

    private static func fileName(_ value: String) -> String? {
        if value.hasPrefix("\"") { return text(value) }
        let fields = value.split(whereSeparator: { $0.isWhitespace })
        return fields.count >= 2 ? fields.dropLast().joined(separator: " ") : nil
    }

    private static func timestamp(_ value: String) -> Double? {
        let parts = value.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3, parts[0] >= 0, (0..<60).contains(parts[1]), (0..<75).contains(parts[2]) else { return nil }
        return Double(parts[0]) * 60 + Double(parts[1]) + Double(parts[2]) / 75
    }
}
