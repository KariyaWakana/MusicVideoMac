import Foundation
import AVFoundation
import AppKit

class AudioScanner {
    // Deliberately conservative: only tagged candidates whose entire PCM range is zero.
    // Unsupported formats, truncation, cancellation and nonzero samples remain normal tracks.
    static func verifyBlankAudio(_ track: Track) -> Bool {
        guard Track.isBlankTitle(track.title), track.duration.isFinite, track.duration > 0,
              track.audioStartTime.isFinite, track.audioStartTime >= 0 else { return false }
        do {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: track.filePath), commonFormat: .pcmFormatFloat32, interleaved: false)
            let rate = file.processingFormat.sampleRate
            let start = (track.audioStartTime * rate).rounded()
            let length = (track.duration * rate).rounded()
            guard start >= 0, length > 0, start + length <= Double(file.length) else { return false }
            file.framePosition = AVAudioFramePosition(start)
            var remaining = AVAudioFramePosition(length)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16384) else { return false }
            while remaining > 0 {
                if Task.isCancelled { return false }
                try file.read(into: buffer, frameCount: AVAudioFrameCount(min(remaining, 16384)))
                guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { return false }
                for channel in 0..<Int(buffer.format.channelCount) {
                    for sample in 0..<Int(buffer.frameLength) where channels[channel][sample] != 0 { return false }
                }
                remaining -= AVAudioFramePosition(buffer.frameLength)
            }
            return true
        } catch { return false }
    }

    static func scanForAudio(at url: URL? = nil, includeSubfolders: Bool = false) async -> (tracks: [Track], directory: URL?, albumTitle: String?, albumArtist: String?, year: String?, genre: String?, embeddedArtwork: NSImage?) {
        guard !Task.isCancelled else { return ([], nil, nil, nil, nil, nil, nil) }

        let fileManager = FileManager.default
        let extensions = ["aiff", "aif", "wav", "flac", "mp3", "m4a", "alac", "aac", "ogg"]
        var foundFiles: [String] = []
        var finalDir: URL? = nil
        var cueFileURLs: [URL] = []

        if let specificURL = url {
            finalDir = specificURL
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: specificURL.path, isDirectory: &isDir) {
                if isDir.boolValue {
                    let options: FileManager.DirectoryEnumerationOptions = includeSubfolders
                        ? [.skipsHiddenFiles, .skipsPackageDescendants]
                        : [.skipsHiddenFiles, .skipsPackageDescendants, .skipsSubdirectoryDescendants]

                    if let enumerator = fileManager.enumerator(at: specificURL, includingPropertiesForKeys: [.isRegularFileKey], options: options) {
                        while let fileURL = enumerator.nextObject() as? URL {
                            if Task.isCancelled {
                                return ([], finalDir, nil, nil, nil, nil, nil)
                            }
                            let ext = fileURL.pathExtension.lowercased()
                            if ext == "cue" {
                                cueFileURLs.append(fileURL)
                            } else if extensions.contains(ext) {
                                foundFiles.append(fileURL.path)
                            }
                        }
                    }
                    foundFiles.sort()
                } else {
                    // It's a single file
                    let ext = specificURL.pathExtension.lowercased()
                    if extensions.contains(ext) {
                        foundFiles = [specificURL.path]
                        finalDir = specificURL.deletingLastPathComponent()
                    }
                }
            }
        } else {
            // Auto-detect /Volumes
            let volumesPath = "/Volumes"
            if let volumes = try? fileManager.contentsOfDirectory(atPath: volumesPath) {
                var dirsToScan = ["/Volumes/Audio CD"]
                for vol in volumes {
                    let path = "/Volumes/\(vol)"
                    if vol != "Macintosh HD" && vol != "Audio CD" {
                        dirsToScan.append(path)
                    }
                }

                for dir in dirsToScan {
                    if Task.isCancelled {
                        return ([], nil, nil, nil, nil, nil, nil)
                    }
                    var isDir: ObjCBool = false
                    guard OpticalMedia.isAudioCD(URL(fileURLWithPath: dir)) else { continue }
                    if fileManager.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue {
                        if let files = try? fileManager.contentsOfDirectory(atPath: dir) {
                            let audio = files.filter { ext in
                                extensions.contains { $0 == (ext as NSString).pathExtension.lowercased() }
                            }
                            if !audio.isEmpty {
                                foundFiles = audio.map { "\(dir)/\($0)" }.sorted()
                                finalDir = URL(fileURLWithPath: dir)
                                print("Auto-detected audio files in: \(dir)")
                                break
                            }
                        }
                    }
                }
            }
        }

        if !foundFiles.isEmpty {
            var extractedArtwork: NSImage? = nil
            var extractedAlbum: String? = nil
            var extractedAlbumArtist: String? = nil
            var extractedYear: String? = nil
            var extractedGenre: String? = nil

            typealias TrackResult = (track: Track, album: String?, albumArtist: String?, year: String?, genre: String?)
            let scanRootPath = finalDir?.path ?? ""

            var tracks = await withTaskGroup(of: TrackResult?.self) { group in
                for path in foundFiles {
                    if (path as NSString).lastPathComponent.hasPrefix(".") { continue }
                    group.addTask {
                        guard !Task.isCancelled else { return nil }
                        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
                        var duration: Double = 0
                        var embeddedTitle: String? = nil
                        var embeddedArtist: String? = nil
                        var embeddedAlbum: String? = nil
                        var embeddedAlbumArtist: String? = nil
                        var embeddedYear: String? = nil
                        var embeddedGenre: String? = nil
                        var embeddedDiscNumber: Int? = nil
                        var embeddedTrackNumber: Int? = nil
                        var bandcampURL: URL? = nil
                        var localArtwork: NSImage? = nil

                        if #available(macOS 13.0, *) {
                            if let cmDuration = try? await asset.load(.duration) {
                                duration = CMTimeGetSeconds(cmDuration)
                            }
                            if let formats = try? await asset.load(.availableMetadataFormats) {
                                for format in formats {
                                    if let items = try? await asset.loadMetadata(for: format) {
                                        for item in items {
                                            if let val = try? await item.load(.value) {
                                                if bandcampURL == nil, let text = val as? String {
                                                    bandcampURL = BandcampMetadata.sourceURL(in: text)
                                                }
                                                if let key = item.key as? String, ["TRCK", "TRACK", "TRACKNUMBER"].contains(key.uppercased()) {
                                                    embeddedTrackNumber = embeddedTrackNumber ?? AudioImportMerger.positiveNumber(val)
                                                }
                                                if item.identifier == .iTunesMetadataTrackNumber { embeddedTrackNumber = embeddedTrackNumber ?? AudioImportMerger.mp4Number(val) }
                                                if item.identifier == .iTunesMetadataDiscNumber { embeddedDiscNumber = embeddedDiscNumber ?? AudioImportMerger.mp4Number(val) }
                                                if item.identifier == .iTunesMetadataAlbumArtist { embeddedAlbumArtist = embeddedAlbumArtist ?? (val as? String) }
                                                if let commonKey = item.commonKey {
                                                    if commonKey == .commonKeyTitle && embeddedTitle == nil { embeddedTitle = val as? String }
                                                    else if commonKey == .commonKeyArtist && embeddedArtist == nil { embeddedArtist = val as? String }
                                                    else if commonKey == .commonKeyAlbumName && embeddedAlbum == nil { embeddedAlbum = val as? String }
                                                    else if commonKey == .commonKeyCreationDate && embeddedYear == nil { embeddedYear = val as? String }
                                                    else if commonKey == .commonKeyType && embeddedGenre == nil { embeddedGenre = val as? String }
                                                    else if commonKey == .commonKeyArtwork && localArtwork == nil, let data = val as? Data { localArtwork = NSImage(data: data) }
                                                } else if let stringKey = item.key as? String {
                                                    let uKey = stringKey.uppercased()
                                                    if uKey == "TITLE" && embeddedTitle == nil { embeddedTitle = val as? String }
                                                    else if uKey == "ARTIST" && embeddedArtist == nil { embeddedArtist = val as? String }
                                                    else if uKey == "ALBUM" && embeddedAlbum == nil { embeddedAlbum = val as? String }
                                                    else if uKey == "ALBUMARTIST" && embeddedAlbumArtist == nil { embeddedAlbumArtist = val as? String }
                                                    else if (uKey == "DATE" || uKey == "YEAR") && embeddedYear == nil { embeddedYear = val as? String }
                                                    else if uKey == "GENRE" && embeddedGenre == nil { embeddedGenre = val as? String }
                                                    else if (uKey == "TPOS" || uKey == "DISC" || uKey == "DISK" || uKey == "DISCNUMBER") && embeddedDiscNumber == nil {
                                                        if let num = val as? NSNumber { embeddedDiscNumber = num.intValue }
                                                        else if let str = val as? String { embeddedDiscNumber = Int(str.components(separatedBy: "/").first ?? str) }
                                                    }
                                                    else if (uKey == "COVERART" || uKey == "METADATA_BLOCK_PICTURE") && localArtwork == nil, let data = val as? Data { localArtwork = NSImage(data: data) }
                                                } else if let identifier = item.identifier {
                                                    // These are local MP4 tag identifiers, not iTunes network data.
                                                    if identifier == .iTunesMetadataAlbumArtist && embeddedAlbumArtist == nil {
                                                        embeddedAlbumArtist = val as? String
                                                    } else if identifier == .iTunesMetadataReleaseDate && embeddedYear == nil {
                                                        embeddedYear = (val as? String).map { String($0.prefix(4)) }
                                                    } else if identifier == .iTunesMetadataUserGenre && embeddedGenre == nil {
                                                        embeddedGenre = val as? String
                                                    } else if identifier == .iTunesMetadataDiscNumber && embeddedDiscNumber == nil {
                                                        embeddedDiscNumber = AudioImportMerger.mp4Number(val)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // Fallback to folder name matching (e.g. "Disk 1", "CD 2") if metadata is missing
                            if embeddedDiscNumber == nil {
                                let relPath = (path as NSString).replacingOccurrences(of: scanRootPath + "/", with: "")
                                let pathComponents = relPath.components(separatedBy: "/")
                                if pathComponents.count > 1 {
                                    let parentFolder = pathComponents[0]
                                    if let regex = try? NSRegularExpression(pattern: "(?i)(?:cd|disc|disk)\\s*(\\d+)") {
                                        if let match = regex.firstMatch(in: parentFolder, range: NSRange(parentFolder.startIndex..., in: parentFolder)),
                                           let range = Range(match.range(at: 1), in: parentFolder) {
                                            embeddedDiscNumber = Int(parentFolder[range])
                                        }
                                    }
                                }
                            }

                        } else {
                            duration = CMTimeGetSeconds(asset.duration)
                            for item in asset.metadata {
                                if let key = item.key as? String, ["TRCK", "TRACK", "TRACKNUMBER"].contains(key.uppercased()) {
                                    embeddedTrackNumber = AudioImportMerger.positiveNumber(item.value as Any)
                                }
                                if bandcampURL == nil, let text = item.stringValue {
                                    bandcampURL = BandcampMetadata.sourceURL(in: text)
                                }
                                if let commonKey = item.commonKey {
                                    if commonKey == .commonKeyTitle && embeddedTitle == nil { embeddedTitle = item.stringValue }
                                    else if commonKey == .commonKeyArtist && embeddedArtist == nil { embeddedArtist = item.stringValue }
                                    else if commonKey == .commonKeyAlbumName && embeddedAlbum == nil { embeddedAlbum = item.stringValue }
                                    else if commonKey == .commonKeyCreationDate && embeddedYear == nil { embeddedYear = item.stringValue }
                                    else if commonKey == .commonKeyType && embeddedGenre == nil { embeddedGenre = item.stringValue }
                                    else if commonKey == .commonKeyArtwork && localArtwork == nil, let data = item.dataValue { localArtwork = NSImage(data: data) }
                                } else if let stringKey = item.key as? String {
                                    let uKey = stringKey.uppercased()
                                    if uKey == "TITLE" && embeddedTitle == nil { embeddedTitle = item.stringValue }
                                    else if uKey == "ARTIST" && embeddedArtist == nil { embeddedArtist = item.stringValue }
                                    else if uKey == "ALBUM" && embeddedAlbum == nil { embeddedAlbum = item.stringValue }
                                    else if uKey == "ALBUMARTIST" && embeddedAlbumArtist == nil { embeddedAlbumArtist = item.stringValue }
                                    else if (uKey == "DATE" || uKey == "YEAR") && embeddedYear == nil { embeddedYear = item.stringValue }
                                    else if uKey == "GENRE" && embeddedGenre == nil { embeddedGenre = item.stringValue }
                                    else if (uKey == "TPOS" || uKey == "DISC" || uKey == "DISK" || uKey == "DISCNUMBER") && embeddedDiscNumber == nil {
                                        if let num = item.numberValue { embeddedDiscNumber = num.intValue }
                                        else if let str = item.stringValue { embeddedDiscNumber = Int(str.components(separatedBy: "/").first ?? str) }
                                    }
                                    else if (uKey == "COVERART" || uKey == "METADATA_BLOCK_PICTURE") && localArtwork == nil, let data = item.dataValue { localArtwork = NSImage(data: data) }
                                } else if let identifier = item.identifier {
                                    if identifier == .iTunesMetadataAlbumArtist && embeddedAlbumArtist == nil {
                                        embeddedAlbumArtist = item.stringValue
                                    } else if identifier == .iTunesMetadataReleaseDate && embeddedYear == nil {
                                        embeddedYear = item.stringValue.map { String($0.prefix(4)) }
                                    } else if identifier == .iTunesMetadataUserGenre && embeddedGenre == nil {
                                        embeddedGenre = item.stringValue
                                    } else if identifier == .iTunesMetadataDiscNumber && embeddedDiscNumber == nil {
                                        if let data = item.dataValue, data.count >= 6 {
                                            let disc = Int(data[5])
                                            if disc > 0 { embeddedDiscNumber = disc }
                                        } else if let num = item.numberValue {
                                            embeddedDiscNumber = num.intValue
                                        }
                                    }
                                }
                            }

                            // Fallback to folder name matching for older macOS versions too
                            if embeddedDiscNumber == nil {
                                let relPath = (path as NSString).replacingOccurrences(of: scanRootPath + "/", with: "")
                                let pathComponents = relPath.components(separatedBy: "/")
                                if pathComponents.count > 1 {
                                    let parentFolder = pathComponents[0]
                                    if let regex = try? NSRegularExpression(pattern: "(?i)(?:cd|disc|disk)\\s*(\\d+)") {
                                        if let match = regex.firstMatch(in: parentFolder, range: NSRange(parentFolder.startIndex..., in: parentFolder)),
                                           let range = Range(match.range(at: 1), in: parentFolder) {
                                            embeddedDiscNumber = Int(parentFolder[range])
                                        }
                                    }
                                }
                            }
                        }

                        let rawTitle = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                        let clean = AudioScanner.cleanTrackTitle(rawTitle)
                        let finalTitle = (embeddedTitle != nil && !embeddedTitle!.isEmpty) ? embeddedTitle! : clean.title
                        let finalArtist = (embeddedArtist != nil && !embeddedArtist!.isEmpty) ? embeddedArtist! : clean.artist

                        var discWarning: String?
                        let taggedDisc = embeddedDiscNumber
                        // Folder structure takes precedence over ID3 tags for disc numbers
                        let parentFolder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
                        if let regex = try? NSRegularExpression(pattern: "(?i)(?:cd|disc|disk)\\s*(\\d+)"),
                           let match = regex.firstMatch(in: parentFolder, range: NSRange(location: 0, length: parentFolder.utf16.count)) {
                            let numStr = (parentFolder as NSString).substring(with: match.range(at: 1))
                            embeddedDiscNumber = Int(numStr)
                            if let taggedDisc, taggedDisc != embeddedDiscNumber { discWarning = L10n.format("Folder disc number overrides local tag for %@.", URL(fileURLWithPath: path).lastPathComponent) }
                        }

                        var track = Track(title: finalTitle, artist: finalArtist, filePath: path, discNumber: embeddedDiscNumber, duration: duration.isFinite ? max(0, duration) : 0, artwork: localArtwork)
                        guard track.duration > 0 else { return nil }
                        track.trackNumber = embeddedTrackNumber
                        var info = TrackImportInfo()
                        info.origins["title"] = embeddedTitle?.isEmpty == false ? .localTag : .filenameInference
                        info.origins["artist"] = embeddedArtist?.isEmpty == false ? .localTag : .filenameInference
                        for (key, value) in [("title", embeddedAlbum), ("artist", embeddedAlbumArtist), ("year", embeddedYear), ("genre", embeddedGenre)] {
                            if let value, !value.isEmpty { info.albumFields[key] = value; info.origins["album.\(key)"] = .localTag }
                        }
                        if let discWarning { info.warnings.append(discWarning) }
                        track.importInfo = info
                        track.bandcampURL = bandcampURL
                        track.detectedBlank = verifyBlankAudio(track)
                        return (track, embeddedAlbum, embeddedAlbumArtist, embeddedYear, embeddedGenre)
                    }
                }
                var results: [Track] = []
                for await result in group {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    if let res = result {
                        results.append(res.track)
                    }
                }
                return AudioImportMerger.ordered(results)
            }
            var warnings: [String] = []
            var accepted: [(tracks: [Track], keys: Set<String>)] = []
            var claimed = Set<String>()
            for cue in cueFileURLs.sorted(by: { $0.path < $1.path }) {
                guard !Task.isCancelled else { return ([], finalDir, nil, nil, nil, nil, nil) }
                guard let data = try? Data(contentsOf: cue), let content = CueSheetParser.decode(data) else {
                    warnings.append(L10n.format("Could not decode CUE %@. Original audio files kept.", cue.lastPathComponent))
                    continue
                }
                var parsed = CueSheetParser.parse(content, at: cue, sources: tracks)
                warnings += parsed.warnings
                guard !parsed.tracks.isEmpty else { continue }
                let keys = Set(parsed.tracks.map { AudioImportMerger.sourceKey(URL(fileURLWithPath: $0.filePath)) })
                guard claimed.isDisjoint(with: keys) else {
                    warnings.append(L10n.format("Overlapping CUE %@ ignored; earlier CUE in filename order kept.", cue.lastPathComponent))
                    continue
                }
                for index in parsed.tracks.indices {
                    parsed.tracks[index].detectedBlank = verifyBlankAudio(parsed.tracks[index])
                    if parsed.tracks[index].importInfo?.isPregap == true && !parsed.tracks[index].detectedBlank { parsed.tracks[index].title = "Pregap" }
                }
                accepted.append((parsed.tracks, keys)); claimed.formUnion(keys)
            }
            var inserted = Set<Int>(), combined: [Track] = []
            for track in tracks {
                let key = AudioImportMerger.sourceKey(URL(fileURLWithPath: track.filePath))
                if let index = accepted.firstIndex(where: { $0.keys.contains(key) }) {
                    if inserted.insert(index).inserted { combined += accepted[index].tracks }
                } else { combined.append(track) }
            }
            tracks = combined
            if !warnings.isEmpty, !tracks.isEmpty {
                if tracks[0].importInfo == nil { tracks[0].importInfo = TrackImportInfo() }
                tracks[0].importInfo?.warnings += warnings
            }
            let summary = AudioImportMerger.summarize(tracks)
            extractedAlbum = summary.fields["title"]; extractedAlbumArtist = summary.fields["artist"]
            extractedYear = summary.fields["year"]; extractedGenre = summary.fields["genre"]; extractedArtwork = summary.artwork
            return (tracks, finalDir, extractedAlbum, extractedAlbumArtist, extractedYear, extractedGenre, extractedArtwork)
        }

        return ([], finalDir, nil, nil, nil, nil, nil)
    }

    static func cleanTrackTitle(_ rawTitle: String) -> (title: String, artist: String?) {
        var title = rawTitle
        var artist: String? = nil

        // Remove leading track numbers like "01 - ", "01 ", "1.", "01."
        if let regex = try? NSRegularExpression(pattern: "^\\d+[\\s\\.\\-]*") {
            title = regex.stringByReplacingMatches(in: title, range: NSRange(location: 0, length: title.utf16.count), withTemplate: "")
        }

        // Extract artist if "Artist - Title" format exists
        let components = title.components(separatedBy: " - ")
        if components.count >= 2 {
            // A filename is only an inference. Never discard intermediate title parts.
            let potentialArtist = components.first!.trimmingCharacters(in: .whitespacesAndNewlines)
            if potentialArtist.rangeOfCharacter(from: .letters) != nil {
                artist = potentialArtist
                title = components.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned.isEmpty ? rawTitle.trimmingCharacters(in: .whitespacesAndNewlines) : cleaned, artist)
    }

    static func parseCueFile(at cueURL: URL) async -> (tracks: [Track], albumTitle: String?, albumArtist: String?) {
        guard !Task.isCancelled, let data = try? Data(contentsOf: cueURL), let content = CueSheetParser.decode(data) else { return ([], nil, nil) }
        var sources: [Track] = []
        for url in CueSheetParser.referencedFiles(content, directory: cueURL.deletingLastPathComponent()) {
            guard !Task.isCancelled else { return ([], nil, nil) }
            let scanned = await scanForAudio(at: url)
            sources += scanned.tracks
        }
        var parsed = CueSheetParser.parse(content, at: cueURL, sources: sources)
        for index in parsed.tracks.indices {
            parsed.tracks[index].detectedBlank = verifyBlankAudio(parsed.tracks[index])
            if parsed.tracks[index].importInfo?.isPregap == true && !parsed.tracks[index].detectedBlank { parsed.tracks[index].title = "Pregap" }
        }
        return (parsed.tracks, parsed.albumTitle, parsed.albumArtist)
    }

    // Parses a timestamped text (e.g., "00:00 Movement 1\n05:30 Movement 2") and generates Track objects
    static func parseVirtualTracks(from text: String, originalTrack: Track) -> [Track] {
        guard originalTrack.audioStartTime.isFinite, originalTrack.audioStartTime >= 0,
              originalTrack.duration.isFinite, originalTrack.duration > 0 else { return [] }
        let lines = text.components(separatedBy: .newlines)

        struct ParsedTime {
            var time: Double
            var title: String
            var disc: Int?
        }

        // Regex to match MM:SS or HH:MM:SS
        guard let regex = try? NSRegularExpression(pattern: "^(?:(\\d{1,2}):)?(\\d{1,2}):(\\d{2})\\s+(.+)$") else { return [] }
        var parsedTimes: [ParsedTime] = []
        var currentDisc = originalTrack.discNumber

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            // Check for Disc header
            if let discRegex = try? NSRegularExpression(pattern: "(?i)^(?:cd|disc|disk)\\s*(\\d+)"),
               let match = discRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: trimmed.utf16.count)) {
                let numStr = (trimmed as NSString).substring(with: match.range(at: 1))
                currentDisc = Int(numStr)
                continue
            }

            if let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: trimmed.utf16.count)) {
                let nsString = trimmed as NSString

                var hours = 0.0
                var minutes = 0.0
                var seconds = 0.0

                let range1 = match.range(at: 1)
                let range2 = match.range(at: 2)
                let range3 = match.range(at: 3)
                let titleRange = match.range(at: 4)

                if range1.location != NSNotFound {
                    hours = Double(nsString.substring(with: range1)) ?? 0.0
                    minutes = Double(nsString.substring(with: range2)) ?? 0.0
                } else {
                    minutes = Double(nsString.substring(with: range2)) ?? 0.0
                }
                seconds = Double(nsString.substring(with: range3)) ?? 0.0
                guard seconds < 60, range1.location == NSNotFound || minutes < 60 else { return [] }

                let title = nsString.substring(with: titleRange).trimmingCharacters(in: .whitespaces)
                let totalSeconds = (hours * 3600) + (minutes * 60) + seconds

                var pt = ParsedTime(time: totalSeconds, title: title)
                pt.disc = currentDisc
                parsedTimes.append(pt)
            }
        }

        // Sort just in case user inputted them out of order
        parsedTimes.sort { $0.time < $1.time }
        guard parsedTimes.first?.time == 0,
              parsedTimes.allSatisfy({ $0.time >= 0 && $0.time < originalTrack.duration }),
              Set(parsedTimes.map(\.time)).count == parsedTimes.count else { return [] }

        var virtualTracks: [Track] = []
        for (i, pt) in parsedTimes.enumerated() {
            var duration: Double = 0
            if i < parsedTimes.count - 1 {
                duration = parsedTimes[i + 1].time - pt.time
            } else {
                duration = originalTrack.duration - pt.time
            }

            virtualTracks.append(Track(
                title: pt.title,
                artist: originalTrack.artist, // Inherit artist
                filePath: originalTrack.filePath, // Use the same audio file
                discNumber: pt.disc, // Inherited or parsed disc
                audioStartTime: originalTrack.audioStartTime + pt.time,
                duration: max(0, duration),
                artwork: originalTrack.artwork,
                detectedBlank: originalTrack.detectedBlank,
                coverOnlyOverride: originalTrack.coverOnlyOverride,
                chapterID: originalTrack.chapterID,
                entryTransition: i == 0 ? originalTrack.entryTransition : nil
            ))
            virtualTracks[i].bandcampURL = originalTrack.bandcampURL
            virtualTracks[i].importInfo = originalTrack.importInfo ?? TrackImportInfo()
            virtualTracks[i].importInfo?.origins["title"] = .user
        }

        return virtualTracks
    }
}
