import AppKit

typealias AlbumScanResult = (tracks: [Track], directory: URL?, albumTitle: String?, albumArtist: String?,
                             year: String?, genre: String?, embeddedArtwork: NSImage?)

struct AlbumOpenTarget {
    let url: URL?
    let access: AlbumResourceAccess?
    init(url: URL?) { self.url = url; access = url.flatMap { AlbumResourceAccess(url: $0) } }
}

struct PreparedAlbum {
    let target: AlbumOpenTarget
    var session: AlbumSession
    var preferences: AlbumPreferenceSnapshot
    var opticalSource: URL?
}

enum AlbumLoadError: LocalizedError {
    case noAudio, timedOut
    var errorDescription: String? {
        switch self {
        case .noAudio: return L10n.text("No audio files found. The current album has been kept.")
        case .timedOut: return L10n.text("Loading did not finish. Check the folder or optical drive, then try again. The current album has been kept.")
        }
    }
}

/// Prepare a complete candidate without touching the visible session or working preferences.
@MainActor
struct AlbumLoader {
    typealias Scanner = @Sendable (URL?, Bool) async -> AlbumScanResult?
    var scan: Scanner = { await AudioScanner.scanForAudio(at: $0, includeSubfolders: $1) }
    var localMetadata: (URL?, ExtractedTags) async -> AlbumMetadata = { await MetadataFetcher.getLocalMetadata(for: $0, embeddedTags: $1) }
    var loadOnline = true
    var isAudioCD: (URL) -> Bool = OpticalMedia.isAudioCD

    func prepare(target: AlbumOpenTarget, includeSubfolders: Bool, defaults: AlbumPreferenceSnapshot) async throws -> PreparedAlbum {
        defer { withExtendedLifetime(target.access) {} }
        // Child tasks need only immutable scan inputs, not the UI-owned access lease.
        let scan = self.scan
        let url = target.url
        let timeout: UInt64 = url == nil ? 8_000_000_000 : 300_000_000_000
        let result = await withTaskGroup(of: AlbumScanResult?.self) { group in
            group.addTask { await scan(url, includeSubfolders) }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        try Task.checkCancellation()
        guard let result else { throw AlbumLoadError.timedOut }
        guard !result.tracks.isEmpty else { throw AlbumLoadError.noAudio }
        var session = AlbumSession()
        session.sourceAccess = target.access; session.directory = result.directory
        session.meta.tracks = result.tracks
        session.meta.title = result.albumTitle ?? ""; session.meta.artist = result.albumArtist ?? ""
        session.meta.year = result.year ?? ""; session.meta.genre = result.genre ?? ""
        let imported = AudioImportMerger.summarize(result.tracks)
        session.meta.fieldOrigins = imported.origins
        session.meta.importWarnings = imported.warnings
        session.coverImage = result.embeddedArtwork
        if result.embeddedArtwork != nil { session.meta.fieldOrigins["cover"] = .localTag }
        var tags = ExtractedTags(); tags.title = result.albumTitle; tags.artist = result.albumArtist
        tags.year = result.year; tags.genre = result.genre
        let local = await localMetadata(result.directory, tags)
        try Task.checkCancellation()
        for (name, key): (String, WritableKeyPath<AlbumMetadata, String>) in [
            ("title", \.title), ("artist", \.artist), ("year", \.year), ("genre", \.genre)
        ] where session.meta[keyPath: key].isEmpty && !local[keyPath: key].isEmpty {
            session.meta[keyPath: key] = local[keyPath: key]
            session.meta.fieldOrigins[name] = local.fieldOrigins[name] ?? .folderInference
        }
        var settings = defaults
        if let directory = result.directory {
            do {
                if let loaded = try AlbumSettingsRepository().load(from: directory) {
                    AlbumSettingsBridge.apply(loaded, to: &session)
                    settings = AlbumSettingsBridge.applying(loaded.settings, to: settings)
                }
            } catch { session.settingsWarnings = [L10n.format("Could not load saved settings: %@", error.localizedDescription)] }
        }
        if session.coverImage == nil, let url = local.coverURL, url.isFileURL, let image = NSImage(contentsOf: url) {
            session.coverImage = image; session.meta.coverURL = url
            session.meta.fieldOrigins["cover"] = local.fieldOrigins["cover"] ?? .folderInference
        }
        session.settingsWarnings += imported.warnings
        session.localInferredMeta = session.meta
        session.localInferredCover = session.coverImage
        let optical = result.directory.flatMap { directory in
            isAudioCD(directory) ? directory : nil
        }
        let missing = [("title", session.meta.title), ("artist", session.meta.artist), ("year", session.meta.year)].contains {
            !session.savedMetadataFields.contains($0.0) && MetadataFetcher.isMissing($0.1)
        } || session.coverImage == nil
        if loadOnline, optical == nil, missing {
            let requested = session.meta
            if let online = await MetadataFetcher.fetchOnlineMetadata(baseMeta: requested, searchTerm: "", fetchArtwork: session.coverImage == nil) {
                try Task.checkCancellation()
                let merged = MetadataFetcher.fillingMissing(session.meta, from: online, requested: requested, protectedFields: session.savedMetadataFields)
                session.hasOnlineOverride = merged != session.meta; session.meta = merged
                if session.coverImage == nil, let url = online.coverURL,
                   let (data, response) = try? await URLSession.shared.data(from: url),
                   (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
                   let image = NSImage(data: data) {
                    session.coverImage = image; session.meta.coverURL = url; session.hasOnlineOverride = true
                }
            }
        }
        try Task.checkCancellation()
        session.statusMessage = session.settingsWarnings.isEmpty ? L10n.text("Album loaded. Local information preserved.")
            : L10n.text("Loaded album with settings warnings. Review them in Edit Album Information.")
        session.preferences = AlbumPreferences(values: settings.values)
        return PreparedAlbum(target: target, session: session, preferences: settings, opticalSource: optical)
    }
}
