import Foundation

private actor MusicBrainzRequestGate {
    private var nextRequest = ContinuousClock.now
    func wait() async throws {
        while true {
            try Task.checkCancellation()
            let now = ContinuousClock.now
            if now >= nextRequest {
                nextRequest = now.advanced(by: .milliseconds(1100))
                return
            }
            try await ContinuousClock().sleep(until: nextRequest)
        }
    }
}

/// Best-effort public-page metadata for files carrying Bandcamp provenance.
/// No audio downloads, login, JavaScript execution or undocumented API calls.
enum BandcampMetadata {
    private static let requestGate = MusicBrainzRequestGate()
    static func sourceURL(in text: String) -> URL? {
        captures(#"https?://[A-Za-z0-9-]+\.bandcamp\.com(?=[/\s<>\"']|$)(?:/[^\s<>\"']*)?"#, in: text)
            .compactMap { URL(string: $0[0]) }.compactMap(validatedURL).first
    }

    static func validatedURL(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host?.lowercased(), host.hasSuffix(".bandcamp.com"),
              host.split(separator: ".").count == 3,
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        parts.scheme = "https"
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    static func fetch(baseMeta: AlbumMetadata, load: MetadataFetcher.Loader) async -> AlbumMetadata? {
        let sources = Set(baseMeta.tracks.compactMap(\.bandcampURL).compactMap(validatedURL))
        // Mixed provenance may be a custom compilation; never guess its album.
        guard sources.count == 1, let source = sources.first,
              !MetadataFetcher.isMissing(baseMeta.title) else { return nil }

        if source.path.hasPrefix("/album/"), let html = await page(source, load: load),
           let result = parseAlbum(html, base: baseMeta) { return result }

        let catalog = URL(string: "https://\(source.host!)/music")!
        if let html = await page(catalog, load: load),
           let albumURL = catalogAlbumURL(html, baseURL: catalog, title: baseMeta.title),
           let albumHTML = await page(albumURL, load: load),
           let result = parseAlbum(albumHTML, base: baseMeta) { return result }

        // An old tag is a provenance hint even if the artist moved or the link died.
        // Public search is best effort; 403/CAPTCHA/rate limits are not bypassed.
        guard !Task.isCancelled, !MetadataFetcher.isMissing(baseMeta.artist) else { return nil }
        var search = URLComponents(string: "https://bandcamp.com/search")!
        search.queryItems = [URLQueryItem(name: "q", value: "\(baseMeta.artist) \(baseMeta.title)"),
                             URLQueryItem(name: "item_type", value: "a")]
        guard let searchURL = search.url, let html = await page(searchURL, load: load) else { return nil }
        var visited = Set<URL>()
        let candidates = captures(#"href\s*=\s*["'](https?://[^"']+/album/[^"']+)["']"#, in: html)
            .compactMap { URL(string: decodeEntities($0[1])) }.compactMap(validatedURL)
            .filter { visited.insert($0).inserted }.prefix(3)
        for url in candidates {
            guard !Task.isCancelled else { return nil }
            if let albumHTML = await page(url, load: load),
               let result = parseAlbum(albumHTML, base: baseMeta) { return result }
        }
        return nil
    }

    private static func page(_ url: URL, load: MetadataFetcher.Loader) async -> String? {
        guard !Task.isCancelled else { return nil }
        do { try await requestGate.wait() } catch { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(MetadataFetcher.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await load(request), !Task.isCancelled,
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count <= 2_000_000,
              let finalURL = http.url, finalURL.host == url.host else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func catalogAlbumURL(_ html: String, baseURL: URL, title: String) -> URL? {
        let anchors = captures(#"<a\b[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#, in: html)
        var found = Set<URL>()
        for anchor in anchors {
            guard let url = URL(string: decodeEntities(anchor[1]), relativeTo: baseURL)?.absoluteURL,
                  let safe = validatedURL(url), safe.host == baseURL.host, safe.path.hasPrefix("/album/"),
                  let heading = captures(#"<p\b[^>]*class\s*=\s*["']title["'][^>]*>(.*?)(?:<br\b|</p>)"#, in: anchor[2]).first else { continue }
            let name = decodeEntities(heading[1].replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
            var expected = AlbumMetadata()
            expected.title = title
            if MetadataFetcher.matchesLocal(title: name, artists: [], base: expected) { found.insert(safe) }
        }
        return found.count == 1 ? found.first : nil
    }

    static func parseAlbum(_ html: String, base: AlbumMetadata) -> AlbumMetadata? {
        for script in captures(#"<script\b[^>]*type\s*=\s*["']application/ld\+json["'][^>]*>(.*?)</script>"#, in: html) {
            guard let data = script[1].data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["@type"] as? String == "MusicAlbum",
                  let title = json["name"] as? String,
                  let artist = (json["byArtist"] as? [String: Any])?["name"] as? String,
                  MetadataFetcher.matchesLocal(title: title, artists: [artist], base: base) else { continue }
            // Track count validates the edition without changing local order,
            // chapters, disc numbers, hidden-track rules or timing.
            if !base.tracks.isEmpty, let count = json["numTracks"] as? Int, count != base.tracks.count { continue }
            var result = AlbumMetadata()
            result.title = title
            result.artist = artist // Never use publisher.name (which may be a label).
            if let date = json["datePublished"] as? String {
                result.year = captures(#"\b(?:19|20)\d{2}\b"#, in: date).first?[0] ?? ""
            }
            // Keywords also contain locations and label tags; do not call them genre.
            result.genre = json["genre"] as? String ?? ""
            for field in ["title", "artist", "year", "genre", "cover"] { result.fieldOrigins[field] = .bandcamp }
            if let image = json["image"] as? String, let url = URL(string: image),
               url.scheme == "https", url.host?.hasSuffix(".bcbits.com") == true {
                result.coverURL = url
            }
            return result
        }
        return nil
    }

    private static func captures(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
    }

    private static func decodeEntities(_ text: String) -> String {
        var result = text
        for match in captures(#"&#(x[0-9a-f]+|[0-9]+);"#, in: text) {
            let hex = match[1].lowercased().hasPrefix("x")
            if let code = UInt32(hex ? String(match[1].dropFirst()) : match[1], radix: hex ? 16 : 10),
               let scalar = UnicodeScalar(code) { result = result.replacingOccurrences(of: match[0], with: String(scalar)) }
        }
        for (entity, value) in [("&quot;", "\""), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum MetadataFetcher {
    static let userAgent = "MusicVideoMacApp/2.0 (https://github.com/KariyaWakana/MusicVideoMac)"
    typealias Loader = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private static let musicBrainzGate = MusicBrainzRequestGate()

    static func isMissing(_ value: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Only fill fields that were missing when requested AND remain unchanged.
    /// Preserve the current domain model: tracks, chapters and colors are never
    /// replaced with a freshly constructed network result.
    static func fillingMissing(_ current: AlbumMetadata, from online: AlbumMetadata,
                               requested: AlbumMetadata, protectedFields: Set<String> = []) -> AlbumMetadata {
        var result = current
        for (name, key): (String, WritableKeyPath<AlbumMetadata, String>) in [
            ("title", \.title), ("artist", \.artist), ("year", \.year), ("genre", \.genre)
        ] where !protectedFields.contains(name) {
            if isMissing(requested[keyPath: key]), current[keyPath: key] == requested[keyPath: key],
               !isMissing(online[keyPath: key]) {
                result[keyPath: key] = online[keyPath: key]
                result.fieldOrigins[name] = online.fieldOrigins[name] ?? .musicBrainz
            }
        }
        if requested.coverURL == nil, current.coverURL == nil {
            result.coverURL = online.coverURL
            if online.coverURL != nil { result.fieldOrigins["cover"] = online.fieldOrigins["cover"] ?? .musicBrainz }
        }
        return result
    }

    static func getLocalMetadata(for directory: URL?, embeddedTags: ExtractedTags?) async -> AlbumMetadata {
        var metadata = AlbumMetadata()
        var localCoverURL = embeddedTags?.artworkURL

        if let directory {
            let folderName = directory.lastPathComponent
            let parentFolderName = directory.deletingLastPathComponent().lastPathComponent

            func extractArtistAndAlbum(from name: String) -> Bool {
                let components = name.components(separatedBy: " - ")
                guard components.count >= 2 else { return false }
                metadata.artist = components[0].trimmingCharacters(in: .whitespaces)
                metadata.title = components[1...]
                    .joined(separator: " - ")
                    .trimmingCharacters(in: .whitespaces)
                return true
            }

            if !extractArtistAndAlbum(from: folderName),
               !extractArtistAndAlbum(from: parentFolderName) {
                metadata.title = folderName
            }

            for coverName in ["cover.jpg", "cover.png", "folder.jpg", "Artwork.jpg", "Artwork.png"] {
                let candidate = directory.appendingPathComponent(coverName)
                if FileManager.default.fileExists(atPath: candidate.path) {
                    localCoverURL = candidate
                    break
                }
            }
        }

        if let title = embeddedTags?.album ?? embeddedTags?.title, !title.isEmpty {
            metadata.title = title
        }
        if let artist = embeddedTags?.artist, !artist.isEmpty {
            metadata.artist = artist
        }
        if let year = embeddedTags?.year {
            metadata.year = year
        }
        if let genre = embeddedTags?.genre {
            metadata.genre = genre
        }

        metadata.coverURL = localCoverURL
        for (name, value) in [("title", metadata.title), ("artist", metadata.artist)] where !value.isEmpty { metadata.fieldOrigins[name] = .folderInference }
        for (name, value) in [("title", embeddedTags?.album ?? embeddedTags?.title), ("artist", embeddedTags?.artist),
                               ("year", embeddedTags?.year), ("genre", embeddedTags?.genre)] where value?.isEmpty == false {
            metadata.fieldOrigins[name] = .localTag
        }
        if localCoverURL != nil { metadata.fieldOrigins["cover"] = localCoverURL == embeddedTags?.artworkURL ? .localTag : .folderInference }
        return metadata
    }

    static func fetchOnlineMetadata(baseMeta: AlbumMetadata, searchTerm: String,
                                    fetchArtwork: Bool = true,
                                    load: Loader = { try await URLSession.shared.data(for: $0) }) async -> AlbumMetadata? {
        let query = makeMusicBrainzQuery(baseMeta: baseMeta, searchTerm: searchTerm)
        guard !query.isEmpty, !Task.isCancelled else { return nil }
        let musicBrainz = await fetchFromMusicBrainz(
            query: query,
            baseMeta: baseMeta,
            fetchArtwork: fetchArtwork, load: load
        )
        guard !Task.isCancelled else { return nil }
        let combined = musicBrainz.map { fillingMissing(baseMeta, from: $0, requested: baseMeta) } ?? baseMeta
        let needsMore = isMissing(combined.title) || isMissing(combined.artist) || isMissing(combined.year)
            || (fetchArtwork && combined.coverURL == nil)
        if needsMore, let bandcamp = await BandcampMetadata.fetch(baseMeta: combined, load: load) {
            guard !Task.isCancelled else { return nil }
            return fillingMissing(combined, from: bandcamp, requested: combined)
        }
        return musicBrainz
    }

    static func makeMusicBrainzQuery(baseMeta: AlbumMetadata, searchTerm: String) -> String {
        let searchTerm = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard searchTerm.isEmpty else {
            let safeSearch = escapedPhrase(searchTerm)
            return "release:\"\(safeSearch)\" OR artist:\"\(safeSearch)\""
        }

        let safeArtist = escapedPhrase(baseMeta.artist)
        let safeTitle = escapedPhrase(baseMeta.title)
        let musicBrainz: String
        if !safeArtist.isEmpty, !safeTitle.isEmpty {
            musicBrainz = "artist:\"\(safeArtist)\" AND release:\"\(safeTitle)\""
        } else if !safeTitle.isEmpty {
            musicBrainz = "release:\"\(safeTitle)\""
        } else {
            musicBrainz = safeArtist.isEmpty ? "" : "artist:\"\(safeArtist)\""
        }

        return musicBrainz
    }

    private static func fetchFromMusicBrainz(query: String, baseMeta: AlbumMetadata, fetchArtwork: Bool, load: Loader) async -> AlbumMetadata? {
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release/")
        components?.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "10")
        ]
        guard let url = components?.url else { return nil }

        let request = makeRequest(url)

        do {
            try await musicBrainzGate.wait()
            let (data, response) = try await load(request)
            try Task.checkCancellation()
            guard isSuccessful(response),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let release = (json["releases"] as? [[String: Any]])?.first(where: {
                      let credits = $0["artist-credit"] as? [[String: Any]] ?? []
                      let names = credits.flatMap { credit -> [String] in
                          [credit["name"] as? String ?? "", (credit["artist"] as? [String: Any])?["name"] as? String ?? ""]
                      }
                      return matchesLocal(title: $0["title"] as? String ?? "",
                                          artists: names + [artistCredit(credits)], base: baseMeta)
                  }),
                  let releaseID = release["id"] as? String else {
                return nil
            }

            var metadata = AlbumMetadata()
            metadata.title = isMissing(baseMeta.title)
                ? (release["title"] as? String ?? "")
                : baseMeta.title

            let onlineArtist = artistCredit(release["artist-credit"] as? [[String: Any]] ?? [])
            metadata.artist = isMissing(baseMeta.artist) ? onlineArtist : baseMeta.artist
            metadata.year = isMissing(baseMeta.year) ? (release["date"] as? String).map { String($0.prefix(4)) } ?? "" : baseMeta.year
            metadata.genre = baseMeta.genre
            for field in ["title", "artist", "year", "cover"] { metadata.fieldOrigins[field] = .musicBrainz }
            if let localCoverURL = baseMeta.coverURL {
                metadata.coverURL = localCoverURL
            } else if fetchArtwork {
                metadata.coverURL = await fetchCoverArtArchive(releaseID: releaseID, load: load)
            }
            try Task.checkCancellation()
            return metadata
        } catch is CancellationError {
            return nil
        } catch {
            print("MusicBrainz metadata lookup failed: \(error.localizedDescription)")
            return nil
        }
    }

    private static func fetchCoverArtArchive(releaseID: String, load: Loader) async -> URL? {
        guard UUID(uuidString: releaseID) != nil,
              let url = URL(string: "https://coverartarchive.org/release/\(releaseID)") else { return nil }
        let request = makeRequest(url)

        do {
            try Task.checkCancellation()
            let (data, response) = try await load(request)
            guard isSuccessful(response),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let images = json["images"] as? [[String: Any]],
                  let frontImage = images.first(where: { $0["front"] as? Bool == true }) ?? images.first,
                  let imageURL = frontImage["image"] as? String else {
                return nil
            }
            guard let url = URL(string: imageURL), url.scheme == "https", url.host != nil else { return nil }
            return url
        } catch {
            return nil
        }
    }

    private static func makeRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func escapedPhrase(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    static func artistCredit(_ credits: [[String: Any]]) -> String {
        credits.map { credit in
            (credit["name"] as? String ?? (credit["artist"] as? [String: Any])?["name"] as? String ?? "")
                + (credit["joinphrase"] as? String ?? "")
        }.joined()
    }

    static func matchesLocal(title: String, artists: [String], base: AlbumMetadata) -> Bool {
        func normalized(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
        }
        guard !isMissing(title) else { return false }
        return (isMissing(base.title) || normalized(title) == normalized(base.title)) &&
            (isMissing(base.artist) || artists.contains { normalized($0) == normalized(base.artist) })
    }

    private static func isSuccessful(_ response: URLResponse) -> Bool {
        guard let httpResponse = response as? HTTPURLResponse else { return true }
        return (200..<300).contains(httpResponse.statusCode)
    }
}
