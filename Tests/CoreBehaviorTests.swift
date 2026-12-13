import AppKit
import AVFoundation
import VideoToolbox
import XCTest
import SwiftUI
@testable import Music_Video_Generator

final class CoreBehaviorTests: XCTestCase {
    @MainActor
    func testWindowCloseProxyPreservesDelegateAndNeverConsumesMouseEvents() throws {
        final class OriginalDelegate: NSObject, NSWindowDelegate {
            var allowClose = false
            func windowShouldClose(_ sender: NSWindow) -> Bool { allowClose }
        }
        let coordinator = ApplicationWindowCoordinator()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let original = OriginalDelegate(); window.delegate = original
        let guardView = AlbumWindowCloseGuard.GuardView(coordinator: coordinator)
        window.contentView = guardView
        XCTAssertFalse(window.delegate === original)
        XCTAssertNil(guardView.hitTest(.zero))
        XCTAssertEqual(window.delegate?.windowShouldClose?(window), false)
        original.allowClose = true
        XCTAssertEqual(window.delegate?.windowShouldClose?(window), true)
        XCTAssertTrue(window.delegate?.responds(to: #selector(NSWindowDelegate.windowShouldClose(_:))) == true)
        guardView.detach()
        XCTAssertTrue(window.delegate === original)
        window.close()
    }

    private static let snapshots = FileManager.default.temporaryDirectory
        .appendingPathComponent("MusicVideoSnapshots-\(UUID())", isDirectory: true)

    override class func setUp() {
        super.setUp()
        do {
            try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: false)
            print("Core snapshots: \(snapshots.path)")
        } catch {
            XCTFail("Cannot create snapshot directory: \(error)")
        }
    }

    private let preferenceSuite = "CoreBehaviorTests-\(UUID())"
    private lazy var testDefaults = UserDefaults(suiteName: preferenceSuite)!
    override func tearDown() {
        testDefaults.removePersistentDomain(forName: preferenceSuite)
        super.tearDown()
    }

    @MainActor
    func testNamedDiscHeadingHasSmallBaselineNoteAndStandaloneKeepsOriginalNumber() throws {
        var (meta, config) = creditFixture()
        meta.tracks[0].discNumber = 1
        for i in 1..<meta.tracks.count { meta.tracks[i].discNumber = 3 }
        meta.discNames = ["1": "Sextet", "3": "Prism", "9": "Stale"]
        config.discLabelPosition = "Above Tracks"
        let model = AppViewModel(defaults: testDefaults); model.meta = meta
        let onlyThird = model.renderMetadata(for: 3)
        let heading = try XCTUnwrap(FrameTextLayout(meta: onlyThird, config: config).discHeadings[3])
        XCTAssertEqual(heading.title.lines.map(\.text).joined(), "Disc 3")
        XCTAssertEqual(heading.subtitle.lines.map(\.text).joined().trimmingCharacters(in: .whitespaces), "Prism")
        XCTAssertEqual(onlyThird.discLabel(for: 3), "Disc 3 · Prism")
        XCTAssertTrue(heading.inline)
        XCTAssertLessThan(try XCTUnwrap(heading.subtitle.lines.first).ascent, try XCTUnwrap(heading.title.lines.first).ascent)
        XCTAssertGreaterThanOrEqual(heading.baseline, heading.title.lines[0].ascent)
        XCTAssertNil(onlyThird.discHeading(for: 9))
        XCTAssertFalse(onlyThird.hasChapterGrouping)
        XCTAssertEqual(onlyThird.tracks.map(\.duration), Array(meta.tracks.dropFirst()).map(\.duration))
        // Direct import of a named single disc should also show its original number.
        var standalone = onlyThird; standalone.discTitle = nil
        XCTAssertEqual(standalone.discHeading(for: 3)?.title, "Disc 3")
        XCTAssertEqual(standalone.discHeading(for: 3)?.note, "Prism")
        standalone.discNames = ["3": "   "]
        XCTAssertNil(standalone.discHeading(for: 3))
        config.discLabelPosition = "Hidden"
        XCTAssertTrue(FrameTextLayout(meta: onlyThird, config: config).discHeadings.isEmpty)
    }

    @MainActor
    func testNamedDiscHeadingWrapsAndStaysIndependentOfChapter() throws {
        var (meta, config) = creditFixture()
        let chapter = AlbumChapter(title: "Work", subtitle: "Composer")
        meta.chapters = [chapter]; meta.tracks[0].chapterID = chapter.id
        meta.discNames = ["1": String(repeating: "Long disc name ", count: 12)]
        config.discLabelPosition = "Above Tracks"
        let plan = FrameTextLayout(meta: meta, config: config)
        let heading = try XCTUnwrap(plan.discHeadings[1])
        XCTAssertFalse(heading.inline)
        XCTAssertEqual(heading.title.lines.map(\.text).joined(), "Disc 1")
        XCTAssertEqual(heading.subtitle.lines.map(\.text).joined(), meta.discNames["1"]?.trimmingCharacters(in: .whitespaces))
        XCTAssertEqual(heading.height, heading.title.height + heading.subtitle.height + 4, accuracy: 0.001)
        XCTAssertNotNil(plan.chapterHeadings[chapter.id])
        XCTAssertEqual(plan.pages.flatMap(\.indices), Array(meta.tracks.indices))
    }

    @MainActor
    func testDiscNamesSettingsRoundTripAndStaleBindingCannotEditNewAlbum() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = AppViewModel(defaults: testDefaults); model.activeAlbumDirectory = dir
        model.meta.tracks = [Track(title: "Song", filePath: dir.appendingPathComponent("song.aiff").path, discNumber: 2, duration: 1)]
        let binding = model.discNameBinding(disc: 2, anchorTrackID: model.meta.tracks[0].id)
        binding.wrappedValue = "Quintet"
        model.saveAlbumSettings()
        let saved = try JSONDecoder().decode(AlbumSettingsData.self, from: Data(contentsOf: dir.appendingPathComponent(".mv_settings.json")))
        XCTAssertEqual(saved.discNames, ["2": "Quintet"])
        model.meta.discNames = [:]
        XCTAssertNotNil(model.loadAlbumSettings())
        XCTAssertEqual(model.meta.discNames, ["2": "Quintet"])
        model.resetAll()
        XCTAssertTrue(model.meta.discNames.isEmpty)
        model.meta.tracks = [Track(title: "New", filePath: "/new", discNumber: 2, duration: 1)]
        binding.wrappedValue = "Old album edit"
        XCTAssertTrue(model.meta.discNames.isEmpty)
        XCTAssertNil(try JSONDecoder().decode(AlbumSettingsData.self, from: Data("{}".utf8)).discNames)
    }

    @MainActor
    func testNamedDiscPreviewFrames() throws {
        var (meta, config) = creditFixture(layout: "Right", count: 9)
        meta.title = "Freedom Call"; meta.artist = "Dave Holland"; meta.year = "2026"; meta.genre = ""
        meta.discNames = ["1": "Sextet", "2": "Quintet", "3": "Prism"]
        let names = ["Step To It", "Fast Track", "Ebb and Flow", "Pathways", "Easy Did It", "Souls Harbor", "A New Day", "Choir", "Evolution"]
        for i in meta.tracks.indices { meta.tracks[i].discNumber = i / 3 + 1; meta.tracks[i].title = names[i]; meta.tracks[i].artist = "Dave Holland" }
        config.discLabelPosition = "Above Tracks"; config.verticalAlignment = "Bottom"
        config.titleFontSize = 60; config.subtitleFontSize = 20; config.trackFontSize = 24
        config.bgR = 0.9246; config.bgG = 0.9246; config.bgB = 0.9246
        config.textR = 0.1894; config.textG = 0.2698; config.textB = 0.6234
        for index in [0, 3, 6] {
            let view = FrameView(meta: meta, coverImage: nil, currentTrackIndex: index, bgColor: .white, scale: 1, config: config)
            let renderer = ImageRenderer(content: view.frame(width: 1920, height: 1080)); renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                .write(to: Self.snapshots.appendingPathComponent("mv-named-disc-\(index / 3 + 1).png"))
        }
    }

    private func metadataResponse(_ request: URLRequest, json: [String: Any], status: Int = 200) throws -> (Data, URLResponse) {
        (try JSONSerialization.data(withJSONObject: json),
         HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func testOnlineMergeOnlyFillsMissingAndPreservesDomainAndInterveningEdits() {
        var requested = AlbumMetadata()
        requested.title = "Local title"
        requested.tracks = [Track(title: "Local track", filePath: "/test", discNumber: 2, duration: 10, coverOnlyOverride: true)]
        requested.chapters = [AlbumChapter(title: "Work", backgroundColor: [0.1, 0.2, 0.3])]
        var current = requested
        current.artist = "Edited while searching"
        current.tracks[0].title = "Also edited"
        var online = AlbumMetadata()
        online.title = "Other title"; online.artist = "Remote artist"; online.year = "2007"; online.genre = "Rock"
        let merged = MetadataFetcher.fillingMissing(current, from: online, requested: requested, protectedFields: ["genre"])
        XCTAssertEqual(merged.title, "Local title")
        XCTAssertEqual(merged.artist, current.artist)
        XCTAssertEqual(merged.year, "2007")
        XCTAssertEqual(merged.genre, "")
        XCTAssertEqual(merged.tracks, current.tracks)
        XCTAssertEqual(merged.chapters, current.chapters)
    }

    private actor RequestLog {
        private(set) var hosts: [String] = []

        func record(_ request: URLRequest) {
            hosts.append(request.url?.host ?? "")
        }
    }

    func testMusicBrainzOnlyAndNoFallbackOnNoMatchOrFailure() async throws {
        var base = AlbumMetadata(); base.title = "Album"; base.artist = "Artist"
        for status in [200, 503] {
            let requests = RequestLog()
            let result = await MetadataFetcher.fetchOnlineMetadata(baseMeta: base, searchTerm: "") { request in
                await requests.record(request)
                XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), MetadataFetcher.userAgent)
                return try self.metadataResponse(request, json: ["releases": []], status: status)
            }
            XCTAssertNil(result)
            let hosts = await requests.hosts
            XCTAssertEqual(hosts, ["musicbrainz.org"])
        }
    }

    func testMusicBrainzSkipsWrongResultAndKeepsLocalValuesAndArtwork() async throws {
        var base = AlbumMetadata(); base.title = "Album"; base.artist = "Artist"; base.year = "1996"; base.genre = "Local"
        base.coverURL = URL(fileURLWithPath: "/local/cover.jpg")
        let requests = RequestLog()
        let result = await MetadataFetcher.fetchOnlineMetadata(baseMeta: base, searchTerm: "Album") { request in
            await requests.record(request)
            return try self.metadataResponse(request, json: ["releases": [
                ["id": UUID().uuidString, "title": "Wrong", "date": "2020", "artist-credit": [["name": "Artist"]]],
                ["id": UUID().uuidString, "title": "Album", "date": "2024", "artist-credit": [["name": "Artist"]]]
            ]])
        }
        let hosts = await requests.hosts
        XCTAssertEqual(hosts.count, 1)
        XCTAssertEqual(result?.year, "1996")
        XCTAssertEqual(result?.genre, "Local")
        XCTAssertEqual(result?.coverURL, base.coverURL)
    }

    func testMusicBrainzCreditIncludesAllArtistsAndQueryEscapesQuotes() {
        XCTAssertEqual(MetadataFetcher.artistCredit([["name": "A", "joinphrase": " & "], ["artist": ["name": "B"]]]), "A & B")
        var base = AlbumMetadata(); base.title = "A \"B\""; base.artist = " C "
        XCTAssertEqual(MetadataFetcher.makeMusicBrainzQuery(baseMeta: base, searchTerm: ""), "artist:\"C\" AND release:\"A \\\"B\\\"\"")
        XCTAssertEqual(MetadataFetcher.makeMusicBrainzQuery(baseMeta: AlbumMetadata(), searchTerm: "  "), "")
    }

    func testMusicBrainzCompletionDoesNotContactBandcampUnnecessarily() async throws {
        var base = AlbumMetadata(); base.title = "Album"; base.artist = "Artist"
        base.coverURL = URL(fileURLWithPath: "/local/cover.jpg")
        base.tracks = [Track(title: "1", filePath: "/1", duration: 1, bandcampURL: URL(string: "https://artist.bandcamp.com"))]
        let requests = RequestLog()
        let result = await MetadataFetcher.fetchOnlineMetadata(baseMeta: base, searchTerm: "") { request in
            await requests.record(request)
            return try self.metadataResponse(request, json: ["releases": [["id": UUID().uuidString, "title": "Album", "date": "2007-01-15", "artist-credit": [["name": "Artist"]]]]])
        }
        XCTAssertEqual(result?.year, "2007")
        let hosts = await requests.hosts
        XCTAssertEqual(hosts, ["musicbrainz.org"])
    }

    @MainActor
    func testSavedBlankMetadataRemainsBlankAndProtectionResetsWithAlbum() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppViewModel(defaults: testDefaults)
        model.activeAlbumDirectory = directory
        model.meta.title = "Album"; model.meta.artist = "Artist"
        model.meta.tracks = [Track(title: "Track", filePath: "/test", duration: 1)]
        model.coverImage = NSImage(size: NSSize(width: 1, height: 1))
        var settings = AlbumSettingsData(); settings.metaYear = ""
        try JSONEncoder().encode(settings).write(to: directory.appendingPathComponent(".mv_settings.json"))
        XCTAssertNotNil(model.loadAlbumSettings())
        XCTAssertFalse(model.needsOnlineMetadata)
        await model.searchOnline(query: "Album") { request in
            try self.metadataResponse(request, json: ["releases": [["id": UUID().uuidString, "title": "Album", "date": "2007", "artist-credit": [["name": "Artist"]]]]])
        }
        XCTAssertEqual(model.meta.year, "")
        model.resetAll()
        model.meta.title = "Album"; model.meta.artist = "Artist"
        model.coverImage = NSImage(size: NSSize(width: 1, height: 1))
        XCTAssertTrue(model.needsOnlineMetadata)
    }

    @MainActor
    func testOnlineCoverDiscoveryDoesNotReplaceImageSelectedMidRequest() async throws {
        let model = AppViewModel(defaults: testDefaults)
        model.meta.title = "Album"; model.meta.artist = "Artist"
        model.meta.tracks = [Track(title: "Track", filePath: "/test", duration: 1)]
        let chosenImage = NSImage(size: NSSize(width: 2, height: 2))
        let requests = RequestLog()
        await model.searchOnline(query: "Album") { request in
            await requests.record(request)
            if request.url!.host == "musicbrainz.org" {
                return try self.metadataResponse(request, json: ["releases": [["id": UUID().uuidString, "title": "Album", "artist-credit": [["name": "Artist"]]]]])
            }
            await MainActor.run { model.coverImage = chosenImage }
            return try self.metadataResponse(request, json: ["images": [["front": true, "image": "https://images.example/cover.jpg"]]])
        }
        XCTAssertTrue(model.coverImage === chosenImage)
        let hosts = await requests.hosts
        XCTAssertEqual(hosts, ["musicbrainz.org", "coverartarchive.org"])
        XCTAssertNil(model.meta.coverURL)
    }

    @MainActor
    func testOnlineResponseCannotPolluteNewAlbumOrOverwriteUserEdit() async throws {
        let model = AppViewModel(defaults: testDefaults)
        model.meta.title = "Album"
        model.meta.tracks = [Track(title: "Track", filePath: "/test", duration: 1)]
        model.coverImage = NSImage(size: NSSize(width: 1, height: 1))
        await model.searchOnline(query: "Album") { request in
            await MainActor.run { model.meta.artist = "User edit" }
            return try self.metadataResponse(request, json: ["releases": [["id": UUID().uuidString, "title": "Album", "artist-credit": [["name": "Remote"]]]]])
        }
        XCTAssertEqual(model.meta.artist, "User edit")
        await model.searchOnline(query: "Album") { request in
            await MainActor.run { model.resetAll(); model.meta.title = "New Album"; model.statusMessage = "New state" }
            return try self.metadataResponse(request, json: ["releases": []])
        }
        XCTAssertEqual(model.meta.title, "New Album")
        XCTAssertEqual(model.statusMessage, "New state")
        XCTAssertFalse(model.isProcessing)
    }

    func testBandcampProvenanceValidationAndCatalogTitleMatching() throws {
        let source = try XCTUnwrap(BandcampMetadata.sourceURL(in: "Visit http://ratfgrecords.bandcamp.com"))
        XCTAssertEqual(source.absoluteString, "https://ratfgrecords.bandcamp.com")
        XCTAssertNil(BandcampMetadata.sourceURL(in: "https://ratfgrecords.bandcamp.com.evil.test"))
        XCTAssertNil(BandcampMetadata.validatedURL(URL(string: "https://user@label.bandcamp.com/album/a")!))
        let html = """
        <a href="/album/other"><p class="title">Other</p></a>
        <a href="/album/emo"><p class="title">The 3 day emo project<br><span>temporary artist</span></p></a>
        """
        XCTAssertEqual(BandcampMetadata.catalogAlbumURL(html, baseURL: source, title: "The 3 day emo project")?.path, "/album/emo")
        XCTAssertNil(BandcampMetadata.catalogAlbumURL(html, baseURL: source, title: "Not this album"))
    }

    private var bandcampFixture: String {
        """
        <script type="application/ld+json">{"@type":"MusicAlbum","name":"Album","byArtist":{"name":"Artist"},"publisher":{"name":"Wrong Label"},"datePublished":"18 Dec 2025 00:00:00 GMT","image":"https://f4.bcbits.com/img/cover.jpg","keywords":["Rock","Melbourne"],"numTracks":1}</script>
        """
    }

    func testBandcampUsesArtistNotLabelAndRejectsDifferentEdition() throws {
        var base = AlbumMetadata(); base.title = "Album"; base.artist = "Artist"
        let parsed = try XCTUnwrap(BandcampMetadata.parseAlbum(bandcampFixture, base: base))
        XCTAssertEqual(parsed.artist, "Artist")
        XCTAssertEqual(parsed.year, "2025")
        XCTAssertTrue(parsed.genre.isEmpty, "Keywords including cities must not become a genre")
        base.artist = "Wrong Label"
        XCTAssertNil(BandcampMetadata.parseAlbum(bandcampFixture, base: base))
        base.artist = "Artist"
        base.tracks = [Track(title: "1", filePath: "/1", duration: 1), Track(title: "2", filePath: "/2", duration: 1)]
        XCTAssertNil(BandcampMetadata.parseAlbum(bandcampFixture, base: base))
    }

    func testDeadBandcampLinkFindsVerifiedAlbumAtNewHost() async throws {
        var base = AlbumMetadata(); base.title = "Album"; base.artist = "Artist"
        base.tracks = [Track(title: "1", filePath: "/1", duration: 1, bandcampURL: URL(string: "https://old.bandcamp.com"))]
        let requests = RequestLog()
        let result = await MetadataFetcher.fetchOnlineMetadata(baseMeta: base, searchTerm: "") { request in
            let url = request.url!
            await requests.record(request)
            if url.host == "musicbrainz.org" { return try self.metadataResponse(request, json: ["releases": []]) }
            let body: String
            let status: Int
            if url.host == "old.bandcamp.com" { body = "Gone"; status = 404 }
            else if url.host == "bandcamp.com" { body = "<a href='https://new.bandcamp.com/album/moved'>Album</a>"; status = 200 }
            else { body = self.bandcampFixture; status = 200 }
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        let hosts = await requests.hosts
        XCTAssertEqual(hosts, ["musicbrainz.org", "old.bandcamp.com", "bandcamp.com", "new.bandcamp.com"])
        XCTAssertEqual(result?.year, "2025")
        XCTAssertEqual(result?.tracks, base.tracks)
    }

    func testBandcampBlockedSearchRetainsLocalInformation() async throws {
        var base = AlbumMetadata(); base.title = "Album"; base.artist = "Artist"
        base.tracks = [Track(title: "1", filePath: "/1", duration: 1, bandcampURL: URL(string: "https://old.bandcamp.com"))]
        let result = await MetadataFetcher.fetchOnlineMetadata(baseMeta: base, searchTerm: "") { request in
            try self.metadataResponse(request, json: [:], status: 403)
        }
        XCTAssertNil(result)
    }

    func testOptionalLocalBandcampDownloadFixtures() async throws {
        guard let root = ProcessInfo.processInfo.environment["MV_BANDCAMP_FIXTURES_ROOT"] else {
            throw XCTSkip("Set MV_BANDCAMP_FIXTURES_ROOT to opt in to real-file and public-page checks")
        }
        for (folder, host, count) in [("temporary artist - The 3 day emo project", "ratfgrecords.bandcamp.com", 4),
                                      ("HEADCASES - Castaway but blessed", "headcases.bandcamp.com", 12)] {
            let scan = await AudioScanner.scanForAudio(at: URL(fileURLWithPath: root).appendingPathComponent(folder))
            XCTAssertEqual(scan.tracks.count, count)
            XCTAssertTrue(scan.tracks.allSatisfy { $0.bandcampURL?.host == host })
            var base = AlbumMetadata(); base.title = scan.albumTitle ?? ""; base.artist = scan.albumArtist ?? ""; base.tracks = scan.tracks
            XCTAssertFalse(base.title.isEmpty)
            let result = await BandcampMetadata.fetch(baseMeta: base, load: { try await URLSession.shared.data(for: $0) })
            XCTAssertEqual(result?.title, base.title)
            XCTAssertEqual(result?.artist, base.artist)
            XCTAssertEqual(result?.year, scan.year)
            XCTAssertNotNil(result?.coverURL)
        }
    }

    func testTypographyFallbackAndEmphasisInputsStayFinite() {
        for weight in [400.0, 700.0, .nan] {
            let font = RenderTypography.font(family: "Missing-Font-\(UUID())", size: .nan, weight: weight)
            XCTAssertTrue(font.pointSize.isFinite)
            XCTAssertGreaterThan(font.pointSize, 0)
            if weight == 700 { XCTAssertTrue(CTFontGetSymbolicTraits(font).contains(.traitBold)) }
        }
        let style = PlaybackEmphasisStyle(idleOpacity: .nan, maximumAssistedIdleOpacity: 3,
                                           artistOpacityMultiplier: -1, activeScale: .infinity)
        for progress in [-5.0, 0, 0.5, 1, 5, .nan, .infinity] {
            let state = style.state(isCurrent: true, isNext: false, transitionProgress: progress, readableIdleOpacity: .nan)
            XCTAssertTrue(state.opacity.isFinite && state.scale.isFinite && state.emphasis.isFinite)
            XCTAssertTrue((0...1).contains(state.opacity))
            XCTAssertTrue((0...1).contains(state.emphasis))
        }
        let unchanged = style.state(isCurrent: true, isNext: true, transitionProgress: 0.5, readableIdleOpacity: 1)
        XCTAssertEqual(unchanged.opacity, 1)
        XCTAssertEqual(unchanged.emphasis, 1)
        XCTAssertLessThan(style.maximumAssistedIdleOpacity, 1)
    }

    func testCJKNativeWeightEndpointsHaveDistinctInkWithoutOutlines() throws {
        var ink = [Double]()
        var widths = [Double]()
        for weight in [400.0, 700.0] {
            let font = RenderTypography.font(family: "Lexend", size: 50, weight: weight)
            let text = RenderTypography.attributed("雫痕精神世界", font: font, weight: weight, language: "zh-Hans")
            XCTAssertNil(text.attribute(.strokeWidth, at: 0, effectiveRange: nil))
            let context = try XCTUnwrap(CGContext(data: nil, width: 500, height: 100, bitsPerComponent: 8,
                bytesPerRow: 2000, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(srgbRed: 0.2, green: 0.2, blue: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 500, height: 100))
            let color = CGColor(srgbRed: 0.95, green: 0.25, blue: 0.1, alpha: 1)
            context.setFillColor(color); context.setStrokeColor(color); context.setAlpha(0.7)
            context.textPosition = CGPoint(x: 15, y: 30)
            let line = CTLineCreateWithAttributedString(text)
            widths.append(CTLineGetTypographicBounds(line, nil, nil, nil))
            CTLineDraw(line, context)
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(context.makeImage()))
            var redInk = 0.0
            for y in 0..<100 {
                for x in 0..<500 {
                    let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    XCTAssertGreaterThanOrEqual(color.redComponent, 0.19, "Black stroke must never appear")
                    redInk += max(0, color.redComponent - 0.2)
                }
            }
            ink.append(redInk)
        }
        let measured = FrameTextBlock("雫痕精神世界", width: 450,
            regular: RenderTypography.font(family: "Lexend", size: 50, weight: 400),
            bold: RenderTypography.font(family: "Lexend", size: 50, weight: 700), language: "zh-Hans")
        XCTAssertEqual(measured.lines.count, 1)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(measured.lines.first).width, max(widths[0], widths[1]) - 0.001,
                                    "Native weight endpoints may have different advances; reserve the larger one")
        XCTAssertGreaterThan(ink[1], ink[0] * 1.10, "Real CJK emphasis must be materially heavier than the normal endpoint")
    }

    // Asking NSFont for an uninstalled, downloadable face can block waiting
    // for macOS font services on an unattended Mac. Only probe local faces.
    private static let hasToppan = Set(CTFontManagerCopyAvailablePostScriptNames() as! [String])
        .isSuperset(of: ["ToppanBunkyuGothicPr6N-Regular", "ToppanBunkyuGothicPr6N-DB"])

    func testFontProfilesUseRealWeightsForStaticAndVariableFamilies() throws {
        let regular = RenderTypography.font(family: "Helvetica", size: 28, weight: 400)
        let bold = RenderTypography.font(family: "Helvetica", size: 28, weight: 700)
        XCTAssertFalse(CTFontGetSymbolicTraits(regular).contains(.traitBold))
        XCTAssertTrue(CTFontGetSymbolicTraits(bold).contains(.traitBold))
        XCTAssertEqual(RenderTypography.font(family: "HiraginoSans-W3", size: 28, weight: 700).fontName, "HiraginoSans-W7")
        if Self.hasToppan {
            XCTAssertEqual(RenderTypography.font(family: "ToppanBunkyuGothic-Regular", size: 28, weight: 700).fontName,
                           "ToppanBunkyuGothicPr6N-DB")
        } else {
            print("Optional Toppan Bunkyu Gothic faces unavailable. Omitting their weight and snapshot checks.")
        }
        for family in ["Lexend", "PingFang SC"] {
            guard NSFont(name: family, size: 28) != nil else { continue }
            let normal = RenderTypography.font(family: family, size: 28, weight: 400)
            let variations = CTFontCopyVariation(normal) as? [NSNumber: NSNumber]
            let axes = try XCTUnwrap(CTFontCopyVariationAxes(normal) as? [NSDictionary])
            let weightAxis = try XCTUnwrap(axes.first {
                ($0[kCTFontVariationAxisIdentifierKey] as? NSNumber)?.intValue == RenderTypography.weightAxis
            })
            // Core Text may omit an explicit variation when Regular is already
            // the axis default. Verify that default rather than requiring 400
            // to be redundantly stored in the variation dictionary.
            let actualWeight = variations?[NSNumber(value: RenderTypography.weightAxis)]
                ?? (weightAxis[kCTFontVariationAxisDefaultValueKey] as? NSNumber)
            XCTAssertEqual(actualWeight?.doubleValue, 400, family)
            let heavy = RenderTypography.font(family: family, size: 28, weight: 700)
            XCTAssertNotEqual(normal, heavy)
        }
    }

    func testIdleTitlesAndSmallCreditsKeepNormalNativeWeights() throws {
        // The same policy must apply to direct font selection and to the actual
        // CJK runs resolved inside a Latin font, at title and artist sizes.
        for size: CGFloat in [28, 28 * 0.8] {
            XCTAssertEqual(RenderTypography.font(family: "System", size: size, weight: 400),
                           NSFont.systemFont(ofSize: size, weight: .regular))
            XCTAssertEqual(RenderTypography.font(family: "HiraginoSans-W3", size: size, weight: 400).fontName,
                           "HiraginoSans-W4")
            let latin = RenderTypography.font(family: "Lexend", size: size, weight: 400)
            for (language, prefix) in [("zh-Hans", "PingFangSC"), ("zh-Hant", "PingFangTC"), ("ja", "HiraginoSans-W4")] {
                let attributed = RenderTypography.attributed("雫・痕 Guest 下川直哉", font: latin, weight: 400, language: language)
                let cjk = try XCTUnwrap(attributed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
                XCTAssertTrue(cjk.fontName.hasPrefix(prefix), cjk.fontName)
                if prefix.hasPrefix("PingFang") {
                    if let axes = CTFontCopyVariation(cjk) as? [NSNumber: NSNumber],
                       let weight = axes[NSNumber(value: RenderTypography.weightAxis)] {
                        XCTAssertEqual(weight.doubleValue, 400, accuracy: 0.1)
                    } else {
                        XCTAssertEqual(cjk.fontName, prefix + "-Regular")
                    }
                }
                XCTAssertNil(attributed.attribute(.strokeWidth, at: 0, effectiveRange: nil))
            }
        }
        // Weight tuning must not quietly remove the requested opacity contrast.
        XCTAssertEqual(PlaybackEmphasisStyle.standard.idleOpacity, 0.60)
        XCTAssertEqual(PlaybackEmphasisStyle.standard.maximumAssistedIdleOpacity, 0.72)
        XCTAssertEqual(PlaybackEmphasisStyle.standard.artistOpacityMultiplier, 0.85)
    }

    func testCJKFallbackWeightsPreserveLanguageLatinAndEmoji() throws {
        let string = "雫 -Sizuku- 痕 👩🏽‍🎤 カ\u{3099}"
        let font = RenderTypography.font(family: "Lexend", size: 28, weight: 700)
        for (language, prefix) in [("zh-Hans", "PingFangSC"), ("zh-Hant", "PingFangTC"), ("ja", "HiraginoSans-W7")] {
            let text = RenderTypography.attributed(string, font: font, weight: 700, language: language)
            XCTAssertEqual(text.string, string)
            let han = try XCTUnwrap(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            XCTAssertTrue(han.fontName.hasPrefix(prefix), han.fontName)
            XCTAssertNil(text.attribute(.strokeWidth, at: 0, effectiveRange: nil))
            let latinIndex = (string as NSString).range(of: "Sizuku").location
            XCTAssertTrue((text.attribute(.font, at: latinIndex, effectiveRange: nil) as? NSFont)?.fontName.hasPrefix("Lexend") == true)
            XCTAssertNil(text.attribute(.strokeWidth, at: latinIndex, effectiveRange: nil))
            let emojiIndex = (string as NSString).range(of: "👩🏽‍🎤").location
            XCTAssertNil(text.attribute(.strokeWidth, at: emojiIndex, effectiveRange: nil))
            let block = FrameTextBlock(string, width: 140,
                regular: RenderTypography.font(family: "Lexend", size: 28, weight: 400), bold: font, language: language)
            XCTAssertEqual(block.lines.map(\.text).joined(), string)
            XCTAssertFalse(block.overflows)
        }
    }

    @MainActor
    func testPlaybackOpacityHierarchySurvivesLowContrastAndTransition() {
        var (meta, config) = creditFixture()
        meta.tracks = Array(meta.tracks.prefix(3))
        for (background, text) in [([0.24, 0.23, 0.56], [0.95, 0.23, 0.09]), ([0.07, 0.07, 0.07], [0.95, 0.23, 0.09]), ([0, 0, 0], [1, 1, 1])] {
            config.bgR = background[0]; config.bgG = background[1]; config.bgB = background[2]
            config.textR = text[0]; config.textG = text[1]; config.textB = text[2]
            let stable = FrameView(meta: meta, coverImage: nil, currentTrackIndex: 0, bgColor: .black, scale: 1, config: config)
            let idle = stable.trackStyle(for: 1).opacity
            XCTAssertGreaterThanOrEqual(idle, 0.6)
            XCTAssertLessThanOrEqual(idle, 0.72)
            XCTAssertEqual(stable.trackStyle(for: 0).opacity, 1)
            var outgoing = 1.0
            var incoming = idle
            for t in stride(from: 0.0, through: 1.0, by: 0.1) {
                let frame = FrameView(meta: meta, coverImage: nil, currentTrackIndex: 0, nextTrackIndex: 1,
                    transitionProgress: t, bgColor: .black, scale: 1, config: config)
                XCTAssertLessThanOrEqual(frame.trackStyle(for: 0).opacity, outgoing + 0.0001)
                XCTAssertGreaterThanOrEqual(frame.trackStyle(for: 1).opacity, incoming - 0.0001)
                XCTAssertEqual(frame.trackStyle(for: 2).opacity, idle)
                outgoing = frame.trackStyle(for: 0).opacity; incoming = frame.trackStyle(for: 1).opacity
            }
            XCTAssertEqual(outgoing, idle, accuracy: 0.0001)
            XCTAssertEqual(incoming, 1, accuracy: 0.0001)
        }
    }

    @MainActor
    func testTypographyReviewImagesAtBothWeightEndpointsAndTransition() throws {
        var (meta, config) = creditFixture(count: 5)
        meta.title = "雫・痕 オリジナルサウンドトラック"
        meta.artist = "LEAF"; meta.year = "1996"; meta.genre = "Soundtrack"
        let chapter = AlbumChapter(title: "雫 -Sizuku-")
        meta.chapters = [chapter]
        meta.tracks = ["オープニング", "授業中", "精神世界", "狂気", "瑠璃子"].map {
            Track(title: $0, artist: "下川直哉", filePath: "", duration: 1, chapterID: chapter.id)
        }
        config.layoutMode = "Right"; config.verticalAlignment = "Bottom"
        config.trackFontSize = 28; config.titleFontSize = 48; config.subtitleFontSize = 20
        config.bgR = 61.0/255; config.bgG = 59.0/255; config.bgB = 143.0/255
        config.textR = 243.0/255; config.textG = 59.0/255; config.textB = 23.0/255
        var examples = [("Lexend", "SC", "lexend-sc"), ("Lexend", "JP", "lexend-jp"), ("Helvetica", "JP", "helvetica")]
        if Self.hasToppan { examples.append(("ToppanBunkyuGothic-Regular", "JP", "toppan")) }
        for (family, language, label) in examples {
            config.fontFamily = family; meta.cjkVariant = language
            let plan = FrameTextLayout(meta: meta, config: config)
            XCTAssertFalse(plan.trackOverflow)
            for progress in [0.0, 0.5, 1.0] {
                let frame = FrameView(meta: meta, coverImage: nil, currentTrackIndex: 0, nextTrackIndex: 1,
                    transitionProgress: progress, bgColor: .black, scale: 1, config: config, textLayout: plan)
                let renderer = ImageRenderer(content: frame.frame(width: 1920, height: 1080))
                renderer.scale = 1
                let image = try XCTUnwrap(renderer.cgImage)
                try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                    .write(to: Self.snapshots.appendingPathComponent("mv-typography-\(label)-\(progress).png"))
            }
        }
    }

    func testChapterAndDiscBoundariesNeverDuplicateExistingBlankAudio() async throws {
        let (directory, original) = try makeHiddenTrackFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        var meta = original
        let a = AlbumChapter(title: "雫")
        let b = AlbumChapter(title: "痕", gapBefore: 3)
        meta.chapters = [a, b]
        for i in meta.tracks.indices { meta.tracks[i].chapterID = i < 3 ? a.id : b.id }
        meta.tracks[3].discNumber = 2
        XCTAssertFalse(meta.isHiddenTrack(at: 3))
        for segmented in [true, false] {
            let suite = "ChapterBlank-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(15, forKey: "videoFramerate")
            defaults.set(true, forKey: "useConstantFrameRate")
            defaults.set(segmented, forKey: "useSegmentAssembly")
            defaults.set(2, forKey: "discTransitionDuration")
            defaults.set("AAC", forKey: "audioQuality")
            let output = directory.appendingPathComponent("blank-chapters-\(segmented).mp4")
            let success = await withCheckedContinuation { continuation in
                NativeVideoAssembler.assemble(meta: meta, coverImage: nil, resolution: "480p", outputURL: output,
                    defaultsSuite: suite, progress: { _, _ in }, completion: { continuation.resume(returning: $0) })
            }
            XCTAssertTrue(success)
            guard success else { continue }
            let asset = AVURLAsset(url: output)
            let duration = try await asset.load(.duration)
            XCTAssertEqual(duration.seconds, 8, accuracy: 0.07)
            let decoded = try AVAudioFile(forReading: output, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: decoded.processingFormat, frameCapacity: 512))
            for (seconds, silent) in [(3.1, true), (5.9, true), (6.04, false)] {
                decoded.framePosition = AVAudioFramePosition(seconds * decoded.processingFormat.sampleRate)
                try decoded.read(into: buffer, frameCount: 512)
                let peak = (0..<Int(buffer.frameLength)).map { abs(buffer.floatChannelData![0][$0]) }.max() ?? 0
                if silent { XCTAssertLessThan(peak, 0.005) } else { XCTAssertGreaterThan(peak, 0.05) }
            }
        }
    }

    func testRevealUsesAll22BlankTracksAcrossChapterBoundaries() throws {
        let chapter = AlbumChapter(title: "Secret Track")
        var meta = AlbumMetadata()
        meta.chapters = [chapter]
        meta.tracks = [Track(title: "Main", filePath: "", discNumber: 1, duration: 10)]
        meta.tracks += (0..<22).map { i in
            Track(title: "[Blank]", filePath: "", discNumber: 1, duration: i == 0 ? 193 : 5,
                  detectedBlank: true, chapterID: i > 10 ? chapter.id : nil)
        }
        meta.tracks.append(Track(title: "Secret", filePath: "", discNumber: 1, duration: 10,
            chapterID: chapter.id, entryTransition: TrackEntryTransition(style: .fadeThroughBlank, addedSilence: 30)))
        meta.tracks.append(Track(title: "Continued", filePath: "", discNumber: 2, duration: 10, chapterID: chapter.id))
        XCTAssertEqual(meta.precedingBlankInterval(before: 23), 1..<23)
        XCTAssertEqual(meta.blankRun(at: 1), 1..<23)
        XCTAssertEqual(meta.blankRevealFrame(at: 12)?.duration, 298)
        XCTAssertEqual(meta.blankRevealFrame(at: 0, next: 1, progress: 0)?.opacity, 1)
        XCTAssertEqual(meta.blankRevealFrame(at: 0, next: 1, progress: 1)?.opacity, 0)
        XCTAssertEqual(meta.blankRevealFrame(at: 22, next: 23, progress: 1)?.opacity, 1)
        XCTAssertEqual(meta.blankRevealFrame(at: 22, next: 23, progress: 1)?.displayIndex, 23)
        for i in 0..<23 { XCTAssertEqual(meta.gap(after: i, discGap: 0), 0) }
        XCTAssertEqual(meta.entryTransition(at: 24).style, .standard)
        XCTAssertEqual(meta.gap(after: 23, discGap: 0), 0)
        XCTAssertTrue(meta.precedingBlankInterval(before: 24).isEmpty)
        XCTAssertEqual(meta.tracks[12].chapterID, chapter.id, "Resolving the interval must not change chapter membership")
        let entry = try XCTUnwrap(meta.tracks[23].entryTransition)
        XCTAssertEqual(try JSONDecoder().decode(TrackEntryTransition.self, from: JSONEncoder().encode(entry)), entry)
        let split = AudioScanner.parseVirtualTracks(from: "00:00 First\n00:05 Second", originalTrack: meta.tracks[23])
        XCTAssertEqual(split.first?.entryTransition, entry)
        XCTAssertNil(split.last?.entryTransition)
    }

    @MainActor
    func testRevealCurveAndEditorPreview() async throws {
        var meta = AlbumMetadata()
        let chapter = AlbumChapter(title: "Secret Track")
        meta.chapters = [chapter]
        meta.title = "Reveal preview"; meta.artist = "Artist"
        meta.tracks = [Track(title: "Main", filePath: "", duration: 10),
                       Track(title: "Secret", filePath: "", duration: 10, chapterID: chapter.id,
                             entryTransition: TrackEntryTransition(style: .fadeThroughBlank, addedSilence: 30))]
        for (seconds, opacity) in [(0.0, 1.0), (0.5, 0.5), (1, 0), (15, 0), (29, 0), (29.5, 0.5), (30, 1)] {
            let reveal = TrackRevealFrame(outgoing: 0, incoming: 1, elapsed: seconds, duration: 30)
            let frame = FrameView(meta: meta, coverImage: nil, currentTrackIndex: 0,
                bgColor: .black, scale: 1, config: FrameViewConfig(defaults: testDefaults), revealFrame: reveal)
            XCTAssertEqual(frame.contentOpacity, opacity, accuracy: 0.00001)
            XCTAssertEqual(frame.currentTrackIndex, seconds < 15 ? 0 : 1)
        }
        let editor = ChapterSettingsEditor(chapter: chapter, entry: meta.entryTransition(at: 1),
            context: meta, anchorTrackID: meta.tracks[1].id,
            coverImage: nil, inheritedBackground: .black, inheritedText: .white,
            canDelete: true, onSave: { _ in }, onDelete: {})
        let host = NSHostingView(rootView: editor.environment(\.locale, Locale(identifier: "zh-Hans")))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 700),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.frame = NSRect(x: 0, y: 0, width: 550, height: 700)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        host.displayIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let output = Self.snapshots.appendingPathComponent("mv-reveal-editor.png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: output)
        print("Reveal editor screenshot: \(output.path)")
    }

    @MainActor
    func testBlankIntervalControlsShowRealPreview() async throws {
        var meta = AlbumMetadata()
        let chapter = AlbumChapter(title: "Secret Track")
        let entry = TrackEntryTransition(style: .fadeThroughBlank)
        meta.title = "Album"; meta.artist = "Artist"; meta.chapters = [chapter]
        meta.tracks = [Track(title: "Main song", filePath: "", duration: 10)]
        meta.tracks += (0..<22).map { i in
            Track(title: "[Blank]", filePath: "", duration: i == 0 ? 193 : 5, detectedBlank: true)
        }
        meta.tracks.append(Track(title: "Secret song", filePath: "", duration: 10, chapterID: chapter.id, entryTransition: entry))
        let controls = Form {
            EntryTransitionControls(entry: .constant(entry), meta: meta,
                anchorTrackID: meta.tracks.last!.id, coverImage: nil, showPreview: true)
        }.formStyle(.grouped).environment(\.locale, Locale(identifier: "zh-Hans"))
        let host = NSHostingView(rootView: controls)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 900),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.frame = NSRect(x: 0, y: 0, width: 550, height: 900)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(150))
        host.displayIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let output = Self.snapshots.appendingPathComponent("mv-reveal-blank-controls.png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: output)
        print("Blank interval controls screenshot: \(output.path)")
    }

    func testChapterGapHasNoUpperLimitAndSurvivesSettingsRoundTrip() throws {
        let chapter = AlbumChapter(title: "Secret Track", gapBefore: 30)
        var meta = AlbumMetadata()
        meta.chapters = [chapter]
        meta.tracks = [Track(title: "Main", filePath: "", discNumber: 1, duration: 1),
                       Track(title: "Secret", filePath: "", discNumber: 1, duration: 1, chapterID: chapter.id)]
        for seconds in [30.0, 90.0, 3600.0] {
            meta.chapters[0].gapBefore = seconds
            meta.chapters = try JSONDecoder().decode([AlbumChapter].self, from: JSONEncoder().encode(meta.chapters))
            XCTAssertEqual(meta.gap(after: 0, discGap: 3), seconds)
        }
        XCTAssertEqual(AlbumMetadata.safeChapterGap(60), 60)
        XCTAssertEqual(AlbumMetadata.safeChapterGap(90), 90)
        XCTAssertEqual(AlbumMetadata.safeChapterGap(-1), 0)
        XCTAssertEqual(AlbumMetadata.safeChapterGap(.nan), 0)
        XCTAssertEqual(AlbumMetadata.safeChapterGap(.infinity), 0)
        XCTAssertEqual(AlbumMetadata.safeGap(30), 10, "Disc gap limit is unchanged")
        meta.tracks[0].coverOnlyOverride = true
        XCTAssertEqual(meta.gap(after: 0, discGap: 3), 0, "Existing blank audio is not duplicated")
    }

    func testChapterAndDiscGapsKeepAudioClockInBothExportPaths() async throws {
        let (directory, audioMeta) = try makeHiddenTrackFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = AlbumChapter(title: "Concerto")
        let b = AlbumChapter(title: "Sonata", gapBefore: 90.137)
        let c = AlbumChapter(title: "Symphony", gapBefore: 0.777)
        var meta = AlbumMetadata()
        meta.title = "Timeline regression"
        meta.chapters = [a, b, c]
        let durations = [0.913, 1.117, 0.973, 1.213, 0.887]
        meta.tracks = durations.enumerated().map { i, duration in
            Track(title: "Movement \(i)", filePath: audioMeta.tracks[0].filePath, discNumber: i < 3 ? 1 : 2,
                duration: duration, chapterID: i < 2 ? a.id : (i == 2 ? b.id : c.id))
        }
        meta.tracks[2].entryTransition = TrackEntryTransition(style: .fadeThroughBlank, addedSilence: 90.137)
        for segmented in [true, false] {
            for discGap in [0.0, 0.233] {
                let suite = "ChapterTimeline-\(UUID().uuidString)"
                let defaults = UserDefaults(suiteName: suite)!
                defer { defaults.removePersistentDomain(forName: suite) }
                defaults.set(30, forKey: "videoFramerate")
                defaults.set(true, forKey: "useConstantFrameRate")
                defaults.set(segmented, forKey: "useSegmentAssembly")
                defaults.set(discGap, forKey: "discTransitionDuration")
                defaults.set("AAC", forKey: "audioQuality")
                defaults.set(true, forKey: "useCustomColors")
                let output = directory.appendingPathComponent("chapter-\(segmented)-\(discGap).mp4")
                let success = await withCheckedContinuation { continuation in
                    NativeVideoAssembler.assemble(meta: meta, coverImage: nil, resolution: "480p", outputURL: output,
                        defaultsSuite: suite, progress: { _, _ in }, completion: { continuation.resume(returning: $0) })
                }
                XCTAssertTrue(success)
                guard success else { continue }
                let asset = AVURLAsset(url: output)
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                let video = try XCTUnwrap(videoTracks.first)
                let audio = try XCTUnwrap(audioTracks.first)
                let expected = durations.reduce(0, +) + 90.137 + discGap
                let videoDuration = try await video.load(.timeRange).duration.seconds
                let audioDuration = try await audio.load(.timeRange).duration.seconds
                XCTAssertEqual(audioDuration, expected, accuracy: 0.055)
                XCTAssertEqual(videoDuration, expected, accuracy: 1.0 / 30 + 0.002)
                let decoded = try AVAudioFile(forReading: output, commonFormat: .pcmFormatFloat32, interleaved: false)
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: decoded.processingFormat, frameCapacity: 256))
                func peak(at seconds: Double) throws -> Float {
                    decoded.framePosition = AVAudioFramePosition(seconds * decoded.processingFormat.sampleRate)
                    try decoded.read(into: buffer, frameCount: 256)
                    return (0..<Int(buffer.frameLength)).map { abs(buffer.floatChannelData![0][$0]) }.max() ?? 0
                }
                var clock = 0.0
                for i in meta.tracks.indices {
                    XCTAssertGreaterThan(try peak(at: clock + 0.04), 0.05, "Track onset shifted: \(segmented), \(discGap), \(i)")
                    clock += durations[i]
                    XCTAssertGreaterThan(try peak(at: clock - 0.04), 0.05, "Track tail was cut")
                    let gap = meta.gap(after: i, discGap: discGap)
                    if gap > 0 {
                        XCTAssertLessThan(try peak(at: clock + gap / 2), 0.005, "Animation must use silence, not consume either track")
                    }
                    clock += gap
                }
                // Non-frame-aligned gaps must still produce a monotonic video
                // timeline without hidden preroll samples from repeated blocks.
                let reader = try AVAssetReader(asset: asset)
                let samples = AVAssetReaderTrackOutput(track: video,
                    outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
                reader.add(samples)
                XCTAssertTrue(reader.startReading())
                var previous = CMTime.negativeInfinity
                while let sample = samples.copyNextSampleBuffer() {
                    let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                    XCTAssertGreaterThan(CMTimeCompare(pts, previous), 0)
                    previous = pts
                    if let attributes = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]] {
                        XCTAssertFalse(attributes.contains { ($0[kCMSampleAttachmentKey_DoNotDisplay] as? Bool) == true })
                    }
                }
                XCTAssertEqual(reader.status, .completed)
            }
        }
    }

    func testChapterHierarchyScopesBlankAndHiddenSectionsWithoutReordering() {
        let a = AlbumChapter(title: "雫")
        let b = AlbumChapter(title: "痕", gapBefore: 2)
        var meta = AlbumMetadata()
        meta.chapters = [a, b]
        meta.tracks = (0..<7).map { Track(title: "Track \($0)", filePath: "", discNumber: 1, duration: 1, chapterID: $0 < 4 ? a.id : b.id) }
        meta.tracks[1].coverOnlyOverride = true
        meta.tracks[3].coverOnlyOverride = true
        XCTAssertTrue(meta.isHiddenTrack(at: 2))
        XCTAssertFalse(meta.isHiddenTrack(at: 4), "A previous work's blank interval cannot hide the next work")
        XCTAssertEqual(meta.visualSections, [[0], [2], [4, 5, 6]])
        XCTAssertEqual(meta.gap(after: 3, discGap: 3), 0, "Never duplicate an existing blank interval")
        meta.tracks[5].discNumber = 2
        meta.tracks[6].discNumber = 2
        XCTAssertEqual(meta.boundary(after: 4), .disc)
        XCTAssertEqual(meta.gap(after: 4, discGap: 0.5), 0.5)
        meta.tracks[5].chapterID = a.id
        XCTAssertEqual(meta.gap(after: 4, discGap: 0), 0, "Disc and chapter gaps must not stack; zero means zero")
        XCTAssertEqual(meta.gap(after: 5, discGap: 3), 2)
        meta.tracks[4].discNumber = nil
        XCTAssertEqual(meta.boundary(after: 3), .chapter, "Missing disc is disc 1")
        XCTAssertEqual(meta.gap(after: -1, discGap: 3), 0)
        XCTAssertEqual(meta.gap(after: 6, discGap: 3), 0)
        XCTAssertEqual(AlbumMetadata.safeGap(.nan), 0)
        XCTAssertEqual(AlbumMetadata.safeGap(-3), 0)
    }

    func testChapterAssignmentAndVirtualSplitsPreserveIdentityAcrossDiscs() {
        let work = AlbumChapter(title: "Symphony", subtitle: "Composer")
        let other = AlbumChapter(title: "Symphony") // Same name, different identity.
        var meta = AlbumMetadata()
        meta.chapters = [work, other]
        meta.tracks = (0..<6).map { Track(title: "Movement \($0)", filePath: "audio.wav", discNumber: $0 < 3 ? 1 : 2, duration: 10) }
        meta.assignChapter(from: meta.tracks[0].id, to: work.id)
        XCTAssertEqual(meta.tracks.map(\.chapterID), [work.id, work.id, work.id, nil, nil, nil])
        meta.assignChapter(from: meta.tracks[3].id, to: work.id)
        meta.assignChapter(from: meta.tracks[4].id, to: other.id)
        XCTAssertEqual(meta.visualSections, [[0, 1, 2], [3], [4, 5]])
        let split = AudioScanner.parseVirtualTracks(from: "00:00 I. Allegro\n00:05 II. Andante", originalTrack: meta.tracks[0])
        XCTAssertEqual(split.count, 2)
        XCTAssertTrue(split.allSatisfy { $0.chapterID == work.id })
        XCTAssertEqual(split.reduce(0) { $0 + $1.duration }, 10)
        meta.removeChapter(work.id)
        XCTAssertTrue(meta.tracks.prefix(4).allSatisfy { $0.chapterID == nil })
        XCTAssertEqual(meta.tracks[4].chapterID, other.id)
    }

    @MainActor
    func testChapterSettingsRoundTripAndReset() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppViewModel(defaults: testDefaults)
        model.activeAlbumDirectory = directory
        let chapter = AlbumChapter(title: "Piano Sonata", subtitle: "Composer · Op. 1", gapBefore: 0.5,
            backgroundColor: [0.1, 0.2, 0.3], textColor: [1, 1, 1])
        model.meta.chapters = [chapter]
        model.meta.separateChapterColors = true
        model.meta.tracks = [Track(title: "I. Allegro", filePath: directory.appendingPathComponent("one.wav").path,
            discNumber: 1, duration: 1, chapterID: chapter.id,
            entryTransition: TrackEntryTransition(style: .fadeThroughBlank, addedSilence: 90))]
        model.saveAlbumSettings()
        model.meta.chapters = []
        model.meta.tracks[0].chapterID = nil
        model.meta.tracks[0].entryTransition = nil
        XCTAssertNotNil(model.loadAlbumSettings())
        XCTAssertEqual(model.meta.chapters, [chapter])
        XCTAssertTrue(model.meta.separateChapterColors)
        XCTAssertEqual(model.meta.tracks[0].chapterID, chapter.id)
        XCTAssertEqual(model.meta.tracks[0].entryTransition, TrackEntryTransition(style: .fadeThroughBlank, addedSilence: 90))
        model.meta.separateChapterColors = false
        model.saveAlbumSettings()
        model.meta.separateChapterColors = true
        XCTAssertNotNil(model.loadAlbumSettings())
        XCTAssertFalse(model.meta.separateChapterColors, "An explicitly disabled mode must not be inferred on again")
        XCTAssertEqual(model.meta.chapters, [chapter], "Disabling must preserve colors")
        let legacy = try JSONDecoder().decode(AlbumSettingsData.self, from: Data("{\"metaTitle\":\"Old\"}".utf8))
        XCTAssertNil(legacy.chapters)
        model.resetAll()
        XCTAssertTrue(model.meta.chapters.isEmpty)
        XCTAssertTrue(model.meta.tracks.isEmpty)
        XCTAssertFalse(model.meta.separateChapterColors)
    }

    @MainActor
    func testChapterColorsOverrideAlbumColorsAndDiscPalettesStayInactive() throws {
        let suite = "ChapterSwitch-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "useCustomColors")
        defaults.set(true, forKey: "separateDiscColors")
        defaults.set(0.15, forKey: "customBgColorR")
        defaults.set(0.25, forKey: "customBgColorG")
        defaults.set(0.35, forKey: "customBgColorB")
        let model = AppViewModel(defaults: defaults)
        let work = AlbumChapter(title: "Work", backgroundColor: [0.8, 0.3, 0.2])
        model.meta.chapters = [work]
        model.meta.tracks = [Track(title: "I", filePath: "", discNumber: 1, duration: 1, chapterID: work.id),
                             Track(title: "II", filePath: "", discNumber: 2, duration: 1, chapterID: work.id)]
        model.discBgColors = ["1": [0, 1, 0], "2": [0, 0, 1]]
        for enabled in [false, true, false, true] {
            model.meta.separateChapterColors = enabled
            for disc: Int? in [nil, 1, 2] {
                let snapshot = model.renderMetadata(for: disc)
                XCTAssertNil(snapshot.discBgColors)
                XCTAssertNil(snapshot.overrideBgColor)
                let frame = FrameView(meta: snapshot, coverImage: nil, currentTrackIndex: 0, bgColor: .black,
                                      scale: 1, config: FrameViewConfig(defaults: defaults))
                let rgb = try XCTUnwrap(ColorExtractor.RGB(NSColor(frame.effectiveBgColor).cgColor))
                let expected = enabled ? [0.8, 0.3, 0.2] : [0.15, 0.25, 0.35]
                for (actual, target) in zip(rgb.components, expected) { XCTAssertEqual(actual, target, accuracy: 0.0001) }
            }
        }
        let queued = model.renderMetadata()
        model.meta.separateChapterColors = false
        XCTAssertTrue(queued.separateChapterColors, "Queued metadata is a snapshot")
        defaults.set(false, forKey: "useCustomColors")
        let automatic = FrameView(meta: queued, coverImage: nil, currentTrackIndex: 0, bgColor: .black,
                                  scale: 1, config: FrameViewConfig(defaults: defaults))
        let automaticRGB = try XCTUnwrap(ColorExtractor.RGB(NSColor(automatic.effectiveBgColor).cgColor))
        for (actual, target) in zip(automaticRGB.components, ColorExtractor.fallback.background.components) {
            XCTAssertEqual(actual, target, accuracy: 0.0001)
        }
        XCTAssertEqual(model.meta.chapters, [work])
    }

    @MainActor
    func testChapterColorsInheritPerComponentAndMatchSingleDiscPreview() throws {
        let suite = "ChapterColors-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "useCustomColors")
        defaults.set(true, forKey: "separateDiscColors")
        defaults.set(0.15, forKey: "customBgColorR")
        defaults.set(0.16, forKey: "customBgColorG")
        defaults.set(0.17, forKey: "customBgColorB")
        defaults.set(0.95, forKey: "customTextColorR")
        defaults.set(0.85, forKey: "customTextColorG")
        defaults.set(0.75, forKey: "customTextColorB")
        let model = AppViewModel(defaults: defaults)
        let chapter = AlbumChapter(title: "Work", backgroundColor: [0.2, 0.3, 0.4])
        model.meta.chapters = [chapter]
        model.meta.separateChapterColors = true
        model.meta.tracks = [Track(title: "I", filePath: "", discNumber: 1, duration: 1, chapterID: chapter.id),
                             Track(title: "II", filePath: "", discNumber: 2, duration: 1, chapterID: chapter.id)]
        model.discBgColors = ["1": [0, 0, 0], "2": [0.7, 0.2, 0.1]]
        model.discTextColors = ["1": [1, 1, 1], "2": [0.9, 0.8, 0.7]]
        let config = FrameViewConfig(defaults: defaults)
        let all = FrameView(meta: model.renderMetadata(), coverImage: nil, currentTrackIndex: 1, bgColor: .black, scale: 1, config: config)
        let single = FrameView(meta: model.renderMetadata(for: 2), coverImage: nil, currentTrackIndex: 0, bgColor: .black, scale: 1, config: config)
        for text in [true, false] {
            let a = try XCTUnwrap(ColorExtractor.RGB(NSColor(all.colorForTrack(1, text: text)).cgColor))
            let b = try XCTUnwrap(ColorExtractor.RGB(NSColor(single.colorForTrack(0, text: text)).cgColor))
            for (x, y) in zip(a.components, b.components) { XCTAssertEqual(x, y, accuracy: 0.0001) }
            let expected = text ? [0.95, 0.85, 0.75] : [0.2, 0.3, 0.4]
            for (x, y) in zip(a.components, expected) { XCTAssertEqual(x, y, accuracy: 0.0001) }
        }
        model.meta.chapters[0].backgroundColor = nil
        let inherited = FrameView(meta: model.renderMetadata(for: 2), coverImage: nil, currentTrackIndex: 0, bgColor: .black, scale: 1, config: config)
        let rgb = try XCTUnwrap(ColorExtractor.RGB(NSColor(inherited.effectiveBgColor).cgColor))
        XCTAssertEqual(rgb.r, 0.15, accuracy: 0.0001)
        // Chapter mode also applies to ungrouped tracks on another disc.
        model.meta.tracks[1].chapterID = nil
        let subset = model.renderMetadata(for: 2)
        XCTAssertNil(subset.overrideBgColor)
        model.meta.removeChapter(chapter.id)
        XCTAssertEqual(model.renderMetadata(for: 2).overrideBgColor, [0.7, 0.2, 0.1])
    }

    @MainActor
    func testSecretChapterRetainsButSuppressesDiscPalettesAndSingleDiscGuard() throws {
        let suite = "SecretDiscColors-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "useCustomColors")
        defaults.set(true, forKey: "separateDiscColors")
        defaults.set(0.25, forKey: "customBgColorR")
        let model = AppViewModel(defaults: defaults)
        let secret = AlbumChapter(title: "Secret Track")
        model.meta.chapters = [secret]
        model.meta.separateChapterColors = true
        model.meta.tracks = [Track(title: "Main", filePath: "", discNumber: 1, duration: 1),
                             Track(title: "Secret", filePath: "", discNumber: 1, duration: 1, chapterID: secret.id),
                             Track(title: "Remix", filePath: "", discNumber: 2, duration: 1)]
        model.discBgColors = ["1": [1, 0, 0], "2": [0, 0, 1]]
        let config = FrameViewConfig(defaults: defaults)
        func red(_ meta: AlbumMetadata, _ index: Int) throws -> Double {
            let frame = FrameView(meta: meta, coverImage: nil, currentTrackIndex: index, bgColor: .black, scale: 1, config: config)
            return try XCTUnwrap(ColorExtractor.RGB(NSColor(frame.colorForTrack(index, text: false)).cgColor)).r
        }
        let all = model.renderMetadata()
        XCTAssertEqual(try red(all, 0), 0.25, accuracy: 0.0001)
        XCTAssertEqual(try red(all, 1), 0.25, accuracy: 0.0001)
        XCTAssertEqual(try red(all, 2), 0.25, accuracy: 0.0001)
        XCTAssertEqual(try red(model.renderMetadata(for: 2), 0), 0.25, accuracy: 0.0001)
        model.meta.chapters[0].backgroundColor = [0.5, 0.5, 0.5]
        XCTAssertEqual(try red(model.renderMetadata(), 1), 0.5, accuracy: 0.0001)
        // A true single-disc album ignores leftover disc colors, unlike an export subset.
        model.meta.tracks.removeLast()
        XCTAssertEqual(try red(model.renderMetadata(), 0), 0.25, accuracy: 0.0001)
        XCTAssertEqual(try red(model.renderMetadata(), 1), 0.5, accuracy: 0.0001)
    }

    @MainActor
    func testChapterCreditsPreferInlineAndFallBackWithoutLosingText() throws {
        for mode in ["Left", "Right", "Center"] {
            var (meta, config) = creditFixture(layout: mode, count: 3)
            config.trackFontSize = 24
            for (title, subtitle, inline) in [
                ("雫 -Sizuku-", "下川直哉", true),
                ("Sonata", "Composer · Op. 1", true),
                ("Sonata", String(repeating: "Composer 👩🏽‍🎤、", count: 8), false),
                ("Sonata\nPart I", "Composer", false),
                ("Sonata", "Composer\nOrchestra", false),
                ("Sonata", "   ", false),
                ("", "Composer", false)
            ] {
                let chapter = AlbumChapter(title: title, subtitle: subtitle)
                meta.chapters = [chapter]
                for i in meta.tracks.indices { meta.tracks[i].chapterID = chapter.id }
                let plan = FrameTextLayout(meta: meta, config: config)
                let heading = try XCTUnwrap(plan.chapterHeadings[chapter.id])
                XCTAssertEqual(heading.inline, inline, "\(mode): \(title) / \(subtitle)")
                let expected = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
                XCTAssertEqual(heading.subtitle.lines.map(\.text).joined(),
                               (inline ? " - " : "") + expected.replacingOccurrences(of: "\n", with: ""))
                XCTAssertFalse(heading.title.overflows || heading.subtitle.overflows)
                if inline {
                    XCTAssertLessThanOrEqual(heading.title.lines[0].width + heading.subtitle.lines[0].width, plan.trackWidth)
                    XCTAssertGreaterThanOrEqual(heading.height, heading.title.height)
                    XCTAssertGreaterThanOrEqual(heading.height, heading.subtitle.height)
                } else if expected.isEmpty {
                    XCTAssertEqual(heading.height, heading.title.height)
                } else if title.isEmpty {
                    XCTAssertEqual(heading.height, heading.subtitle.height)
                } else {
                    XCTAssertEqual(heading.height, heading.title.height + 4 + heading.subtitle.height)
                }
                XCTAssertEqual(plan.pages.flatMap(\.indices), Array(meta.tracks.indices))
            }
        }
    }

    @MainActor
    func testChapterInlineThresholdUsesAvailableColumnWidth() throws {
        var (meta, config) = creditFixture(count: 1)
        config.trackFontSize = 24
        let chapter = AlbumChapter(title: "Sonata", subtitle: "Composer · Op. 1")
        meta.chapters = [chapter]; meta.tracks[0].chapterID = chapter.id
        let wide = try XCTUnwrap(FrameTextLayout(meta: meta, config: config).chapterHeadings[chapter.id])
        XCTAssertTrue(wide.inline)
        let required = wide.title.lines[0].width + wide.subtitle.lines[0].width
        for margin in [-1.0, 1.0] {
            config.coverScale = (1680 - required - margin) / 800
            let heading = try XCTUnwrap(FrameTextLayout(meta: meta, config: config).chapterHeadings[chapter.id])
            XCTAssertEqual(heading.inline, margin > 0)
        }
    }

    @MainActor
    func testChapterCreditDrawingMatchesMeasuredBaselineAndHeight() throws {
        var (meta, config) = creditFixture(count: 1)
        config.trackFontSize = 24
        // Use words without descenders for the pixel-level baseline check;
        // matching baselines does not imply matching the bottom of a 'p'.
        for subtitle in ["Artist", String(repeating: "Orchestra、", count: 12)] {
            let chapter = AlbumChapter(title: "Sonata", subtitle: subtitle)
            meta.chapters = [chapter]; meta.tracks[0].chapterID = chapter.id
            let heading = try XCTUnwrap(FrameTextLayout(meta: meta, config: config).chapterHeadings[chapter.id])
            for scale in [0.5, 1.0, 2.0] {
                let view = PlannedSectionHeading(heading: heading, titleColor: .red, subtitleColor: .green, scale: scale)
                    .background(.black)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1
                let image = try XCTUnwrap(renderer.cgImage)
                XCTAssertEqual(CGFloat(image.height), ceil(heading.height * scale), accuracy: 1)
                let bitmap = NSBitmapImageRep(cgImage: image)
                var redRight = -1, greenLeft = bitmap.pixelsWide
                var redBottom = -1, greenBottom = -1
                for y in 0..<bitmap.pixelsHigh {
                    for x in 0..<bitmap.pixelsWide {
                        guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        if c.redComponent > 0.3 && c.greenComponent < 0.1 {
                            redRight = max(redRight, x); redBottom = max(redBottom, y)
                        }
                        if c.greenComponent > 0.3 && c.redComponent < 0.1 {
                            greenLeft = min(greenLeft, x); greenBottom = max(greenBottom, y)
                        }
                    }
                }
                XCTAssertGreaterThan(redRight, 0); XCTAssertGreaterThan(greenBottom, 0)
                if heading.inline {
                    XCTAssertGreaterThan(greenLeft, redRight)
                    XCTAssertLessThan(CGFloat(greenLeft - redRight), 24 * scale + 2)
                    XCTAssertLessThanOrEqual(abs(greenBottom - redBottom), Int(2 * scale) + 1)
                } else {
                    XCTAssertGreaterThan(greenBottom, redBottom)
                }
                if scale == 2 {
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                        .write(to: Self.snapshots.appendingPathComponent("mv-chapter-credit-\(heading.inline ? "inline" : "wrapped").png"))
                }
            }
        }
    }

    @MainActor
    func testChapterPagesAndClassicalFramesRespectAllHeadings() throws {
        var (meta, config) = creditFixture(count: 17)
        meta.title = "Selected Works"
        meta.artist = "Orchestra"
        let first = AlbumChapter(title: "Piano Concerto No. 1", subtitle: "Composer · Op. 15")
        let second = AlbumChapter(title: "Symphony No. 2", subtitle: "Composer · Op. 36", backgroundColor: [0.12, 0.07, 0.15])
        meta.chapters = [first, second]
        meta.tracks = (0..<17).map { Track(title: "Movement \($0 + 1)", filePath: "", discNumber: $0 < 15 ? 1 : 2,
            duration: 1, chapterID: $0 < 13 ? first.id : second.id) }
        meta.tracks[13].coverOnlyOverride = true
        config.verticalAlignment = "Split"
        config.metadataPosition = "Top"
        config.discLabelPosition = "Above Tracks"
        config.titleFontSize = 40
        config.trackFontSize = 24
        config.subtitleFontSize = 20
        for mode in ["Left", "Right", "Center"] {
            config.layoutMode = mode
            let plan = FrameTextLayout(meta: meta, config: config)
            XCTAssertEqual(plan.pages.flatMap(\.indices), meta.tracks.indices.filter { !meta.tracks[$0].isCoverOnly })
            for page in plan.pages {
                XCTAssertEqual(Set(page.indices.map { meta.tracks[$0].chapterID }).count, 1)
                XCTAssertEqual(Set(page.indices.map { meta.tracks[$0].discNumber }).count, 1)
            }
            XCTAssertFalse(plan.trackOverflow)
            for index in [12, 14, 16] {
                let frame = FrameView(meta: meta, coverImage: nil, currentTrackIndex: index, bgColor: .black, scale: 0.5, config: config)
                let renderer = ImageRenderer(content: frame.frame(width: 960, height: 540))
                renderer.scale = 1
                let image = try XCTUnwrap(renderer.cgImage)
                try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                    .write(to: Self.snapshots.appendingPathComponent("mv-chapter-\(mode)-\(index).png"))
            }
        }
        let editor = ChapterSettingsEditor(chapter: first, coverImage: nil, inheritedBackground: .black,
            inheritedText: .white, canDelete: true, onSave: { _ in }, onDelete: {})
        let host = NSHostingView(rootView: editor.environment(\.locale, Locale(identifier: "zh-Hans")))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 590),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 550, height: 590)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: Self.snapshots.appendingPathComponent("mv-chapter-editor.png"))
    }

    private func paletteImage(width: Int = 128, height: Int = 128, pixel: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> NSImage {
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height { for x in 0..<width {
            let p = pixel(x, y); bytes.append(contentsOf: [p.0, p.1, p.2, p.3])
        } }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return NSImage(cgImage: image, size: NSSize(width: width, height: height))
    }

    func testPaletteMathMatchesPublishedReferenceValues() {
        let red = ColorExtractor.Lab(.init(1, 0, 0))
        XCTAssertEqual(red.l, 0.62795536, accuracy: 0.000001)
        XCTAssertEqual(red.a, 0.22486306, accuracy: 0.000001)
        XCTAssertEqual(red.b, 0.12584630, accuracy: 0.000001)
        XCTAssertEqual(ColorExtractor.contrast(.black, .white), 21, accuracy: 0.00001)
        XCTAssertEqual(ColorExtractor.contrast(.init(0, 0, 1), .white), 8.59247, accuracy: 0.0001)
        for color in [ColorExtractor.RGB.black, .white, .init(1, 0, 0), .init(0, 0, 1), .init(0.2, 0.6, 0.8)] {
            let restored = ColorExtractor.Lab(color).color()
            for (x, y) in zip(color.components, restored.components) { XCTAssertEqual(x, y, accuracy: 0.00001) }
        }
    }

    func testStratifiedSamplingKeepsGrainColorsAndIsRepeatable() {
        let image = paletteImage(width: 513, height: 517) { x, y in
            (x + y) % 2 == 0 ? (0, 0, 255, 255) : (255, 255, 255, 255)
        }
        let first = ColorExtractor.palette(from: image)
        XCTAssertEqual(first, ColorExtractor.palette(from: image))
        XCTAssertEqual(first.count, 2, "Sampling must not turn blue/white dots into interpolated pale blue")
        XCTAssertEqual(first.reduce(0) { $0 + $1.population }, 1, accuracy: 0.000001)
        for swatch in first { XCTAssertEqual(swatch.population, 0.5, accuracy: 0.02) }
        let blue = first.first { $0.color.b > 0.95 && $0.color.r < 0.05 }
        XCTAssertNotNil(blue)
    }

    @MainActor
    func testWhiteBackgroundDoesNotDiscardBlueGradientAndTransparentPixels() {
        let image = paletteImage { x, y in
            if x < 80 { return (255, 255, 255, 255) }
            return (UInt8(y / 4), UInt8(y), UInt8(150 + y / 2), 255)
        }
        let palette = ColorExtractor.palette(from: image)
        XCTAssertGreaterThan(palette.first!.population, 0.6)
        let blues = palette.filter { $0.color.b > $0.color.r + 0.2 }
        XCTAssertGreaterThan(blues.reduce(0) { $0 + $1.population }, 0.3)
        let schemes = ColorExtractor.recommendedSchemes(from: image)
        XCTAssertEqual(schemes.count, 3)
        XCTAssertGreaterThan(schemes[1].background.b, schemes[1].background.r)
        XCTAssertEqual(schemes, ColorExtractor.recommendedSchemes(from: image))
        let transparent = paletteImage { _, _ in (0, 0, 0, 0) }
        XCTAssertTrue(ColorExtractor.palette(from: transparent).isEmpty)
        XCTAssertEqual(ColorExtractor.recommendedSchemes(from: transparent), [ColorExtractor.fallback])
        let partial = paletteImage { x, _ in x < 64 ? (0, 0, 0, 0) : (128, 0, 0, 128) }
        let red = ColorExtractor.palette(from: partial)
        XCTAssertEqual(red.count, 1)
        XCTAssertEqual(red[0].color.r, 1, accuracy: 0.001, "Unpremultiply transparent pixels before counting colors")
        XCTAssertEqual(red[0].population, 1)
    }

    func testRecommendedPalettesMeetContrastIncludingSecondaryText() {
        for color in [ColorExtractor.RGB.black, .white, .init(0.5, 0.5, 0.5), .init(0, 0, 1), .init(1, 0, 0), .init(0, 1, 0), .init(1, 1, 0)] {
            for scheme in ColorExtractor.schemes(from: [.init(color: color, population: 1)]) {
                XCTAssertGreaterThanOrEqual(scheme.contrast, 4.5)
                XCTAssertTrue(scheme.background.components.allSatisfy { $0.isFinite && (0...1).contains($0) })
                for preferred in [0.4, 0.5, 0.65, 0.7, 1.0] {
                    let opacity = ColorExtractor.readableOpacity(text: scheme.text, background: scheme.background, preferred: preferred)
                    XCTAssertGreaterThanOrEqual(opacity, preferred)
                    XCTAssertLessThanOrEqual(opacity, 1)
                    XCTAssertGreaterThanOrEqual(ColorExtractor.contrast(scheme.text.over(scheme.background, opacity: opacity), scheme.background), 4.5)
                }
            }
        }
    }

    @MainActor
    func testPaletteSelectionPreservesOtherDiscsAndCoverLoadNeverWritesPreferences() {
        let suite = "PaletteTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = AppViewModel(defaults: defaults)
        model.meta.tracks = [Track(title: "A", filePath: "a", discNumber: 1, duration: 1), Track(title: "B", filePath: "b", discNumber: 2, duration: 1)]
        model.discBgColors = ["1": [0.1, 0.2, 0.3], "2": [0.3, 0.2, 0.1]]
        model.discTextColors = ["1": [0.7, 0.8, 0.9], "2": [0.9, 0.8, 0.7]]
        model.applyCoverScheme(ColorExtractor.fallback, disc: 2)
        XCTAssertEqual(model.discBgColors["1"], [0.1, 0.2, 0.3])
        XCTAssertEqual(model.discTextColors["1"], [0.7, 0.8, 0.9])
        XCTAssertEqual(model.discBgColors["2"], ColorExtractor.fallback.background.components)
        model.applyCoverScheme(ColorExtractor.fallback)
        let snapshot = defaults.dictionaryRepresentation()
        let savedAppearance = model.albumPreferences
        model.coverImage = paletteImage { _, _ in (255, 255, 255, 255) }
        _ = ColorExtractor.recommendedSchemes(from: model.coverImage)
        XCTAssertEqual(defaults.dictionaryRepresentation() as NSDictionary, snapshot as NSDictionary)
        XCTAssertEqual(model.discBgColors["1"], [0.1, 0.2, 0.3])
        XCTAssertEqual(model.albumPreferences, savedAppearance)
        var config = model.frameConfig
        let manual = FrameView(meta: model.meta, coverImage: model.coverImage, currentTrackIndex: 0, bgColor: .red, scale: 1, config: config)
        let manualRGB = ColorExtractor.RGB(NSColor(manual.effectiveBgColor).cgColor)!
        for (actual, expected) in zip(manualRGB.components, ColorExtractor.fallback.background.components) {
            XCTAssertEqual(actual, expected, accuracy: 0.000001)
        }
        config.useCustomColors = false
        let automatic = FrameView(meta: model.meta, coverImage: model.coverImage, currentTrackIndex: 0, bgColor: .red, scale: 1, config: config)
        let automaticRGB = ColorExtractor.RGB(NSColor(automatic.effectiveBgColor).cgColor)!
        for (actual, expected) in zip(automaticRGB.components, automatic.automaticScheme.background.components) {
            XCTAssertEqual(actual, expected, accuracy: 0.000001)
        }
    }

    @MainActor
    func testPalettePreviewFramesForVisualReview() throws {
        let cover = paletteImage { x, y in
            x < 64 ? (245, 245, 245, 255) : (UInt8(y / 4), UInt8(y), UInt8(150 + y / 2), 255)
        }
        var meta = AlbumMetadata()
        meta.title = "POINT"
        meta.artist = "CORNELIUS"
        meta.tracks = [Track(title: "Point of View Point", filePath: "", duration: 1), Track(title: "Another View", filePath: "", duration: 1)]
        for scheme in ColorExtractor.recommendedSchemes(from: cover) {
            var config = FrameViewConfig(defaults: testDefaults)
            config.useCustomColors = true
            config.bgR = scheme.background.r; config.bgG = scheme.background.g; config.bgB = scheme.background.b
            config.textR = scheme.text.r; config.textG = scheme.text.g; config.textB = scheme.text.b
            config.layoutMode = "Left"
            let frame = FrameView(meta: meta, coverImage: cover, currentTrackIndex: 0, bgColor: .red, scale: 0.5, config: config).frame(width: 960, height: 540)
            let image = try XCTUnwrap(ImageRenderer(content: frame).nsImage)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: Self.snapshots.appendingPathComponent("mv-palette-\(scheme.id).png"))
        }
    }

    @MainActor
    func testAutomaticPaletteMatchesExportInBothRenderPaths() async throws {
        let (directory, meta) = try makeHiddenTrackFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cover = paletteImage { x, _ in x < 80 ? (245, 245, 240, 255) : (10, 30, 160, 255) }
        let expected = ColorExtractor.recommendedSchemes(from: cover)[0].background
        for segmented in [true, false] {
            let suite = "AutoPaletteExport-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(false, forKey: "useCustomColors")
            defaults.set(15, forKey: "videoFramerate")
            defaults.set(true, forKey: "useConstantFrameRate")
            defaults.set(segmented, forKey: "useSegmentAssembly")
            defaults.set("AAC", forKey: "audioQuality")
            let output = directory.appendingPathComponent("palette-\(segmented).mp4")
            let succeeded = await withCheckedContinuation { continuation in
                NativeVideoAssembler.assemble(meta: meta, coverImage: cover, resolution: "480p", outputURL: output, defaultsSuite: suite, progress: { _, _ in }, completion: { continuation.resume(returning: $0) })
            }
            XCTAssertTrue(succeeded)
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: output))
            let image = try await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)).image
            let pixel = try XCTUnwrap(CoverPixelSampler.color(in: image, at: CGPoint(x: 5, y: 5), displayedSize: CGSize(width: image.width, height: image.height)))
            let actual = ColorExtractor.RGB(pixel.cgColor)!
            for (a, b) in zip(actual.components, expected.components) { XCTAssertEqual(a, b, accuracy: 0.035) }
        }
    }

    private func makeHiddenTrackFixture() throws -> (URL, AlbumMetadata) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("HiddenTrackTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        var meta = AlbumMetadata()
        meta.title = "Hidden Track Test"
        meta.artist = "Test Artist"
        for (index, title) in ["Normal song", "[Blank]", "[Blank]", "Hidden song"].enumerated() {
            let url = directory.appendingPathComponent("\(index).wav")
            let frames: AVAudioFrameCount = 88200
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
            buffer.frameLength = frames
            for channel in 0..<2 {
                for i in 0..<Int(frames) {
                    buffer.floatChannelData![channel][i] = (index == 1 || index == 2) ? 0 : Float(sin(Double(i) * 2 * .pi * 440 / 44100) * 0.2)
                }
            }
            do {
                let file = try AVAudioFile(forWriting: url, settings: format.settings)
                try file.write(from: buffer)
            }
            var track = Track(title: title, filePath: url.path, discNumber: 1, duration: 2)
            track.detectedBlank = AudioScanner.verifyBlankAudio(track)
            meta.tracks.append(track)
        }
        return (directory, meta)
    }

    func testBlankDetectionChecksWholeRangeAndPreservesAudio() throws {
        let (directory, meta) = try makeHiddenTrackFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertEqual(meta.tracks.map(\.isCoverOnly), [false, true, true, false])
        XCTAssertEqual(meta.tracks.reduce(0) { $0 + $1.duration }, 8)
        XCTAssertEqual(meta.blankRun(at: 1), 1..<3)
        XCTAssertTrue(meta.startsHiddenSection(at: 3))
        var audible = meta.tracks[0]
        audible.title = " [bLaNk] "
        XCTAssertFalse(AudioScanner.verifyBlankAudio(audible))
        var truncated = meta.tracks[1]
        truncated.duration = 3
        XCTAssertFalse(AudioScanner.verifyBlankAudio(truncated))
        var ordinary = meta.tracks[1]
        ordinary.title = "Blank"
        XCTAssertFalse(AudioScanner.verifyBlankAudio(ordinary))
        var override = meta.tracks[1]
        override.coverOnlyOverride = false
        XCTAssertFalse(override.isCoverOnly)
        var secondDisc = meta
        secondDisc.tracks[3].discNumber = 2
        XCTAssertFalse(secondDisc.isHiddenTrack(at: 3))
        var openingBlank = meta
        openingBlank.tracks.removeFirst()
        XCTAssertFalse(openingBlank.isHiddenTrack(at: 2))
        let edit = AlbumSettingsData.TrackEdit(filename: "1.wav", coverOnlyOverride: false)
        let restored = try JSONDecoder().decode(AlbumSettingsData.TrackEdit.self, from: JSONEncoder().encode(edit))
        XCTAssertEqual(restored.coverOnlyOverride, false)
    }

    @MainActor
    func testSavedVisualChoicesMatchCueRangesAndOverrideDetection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("disc.wav").path
        let viewModel = AppViewModel(defaults: testDefaults)
        viewModel.activeAlbumDirectory = directory
        viewModel.meta.tracks = [
            Track(title: "[Blank]", filePath: file, audioStartTime: 0, duration: 2, detectedBlank: true),
            Track(title: "Song", filePath: file, audioStartTime: 2, duration: 2)
        ]
        var settings = AlbumSettingsData()
        settings.trackEdits = [
            .init(filename: "disc.wav", audioStartTime: 2, duration: 2, coverOnlyOverride: true),
            .init(filename: "disc.wav", audioStartTime: 0, duration: 2, coverOnlyOverride: false)
        ]
        try JSONEncoder().encode(settings).write(to: directory.appendingPathComponent(".mv_settings.json"))
        XCTAssertNotNil(viewModel.loadAlbumSettings())
        XCTAssertEqual(viewModel.meta.tracks.map(\.title), ["Song", "[Blank]"])
        XCTAssertEqual(viewModel.meta.tracks.map(\.isCoverOnly), [true, false])
        XCTAssertEqual(viewModel.meta.tracks.map(\.duration), [2, 2])
    }

    @MainActor
    func testHiddenTrackFrameStatesAndFade() throws {
        let (directory, meta) = try makeHiddenTrackFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        var frame = FrameView(meta: meta, coverImage: nil, currentTrackIndex: 0, bgColor: .black, scale: 1, config: FrameViewConfig(defaults: testDefaults))
        XCTAssertEqual(frame.contentOpacity, 1)
        frame.nextTrackIndex = 1
        frame.transitionProgress = 0.5
        XCTAssertEqual(frame.contentOpacity, 0.5)
        frame.currentTrackIndex = 1
        frame.nextTrackIndex = 2
        XCTAssertEqual(frame.contentOpacity, 0)
        frame.currentTrackIndex = 2
        frame.nextTrackIndex = 3
        XCTAssertEqual(frame.contentOpacity, 0.5)
        frame.transitionProgress = 1
        XCTAssertEqual(frame.contentOpacity, 1)
        let viewModel = AppViewModel(defaults: testDefaults)
        viewModel.meta = meta
        let editor = NSHostingView(rootView: MetadataEditorView(viewModel: viewModel).environment(viewModel).defaultAppStorage(testDefaults))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 680), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = editor
        editor.frame = NSRect(x: 0, y: 0, width: 780, height: 680)
        editor.layoutSubtreeIfNeeded()
        let snapshot = try XCTUnwrap(editor.bitmapImageRepForCachingDisplay(in: editor.bounds))
        editor.cacheDisplay(in: editor.bounds, to: snapshot)
        try XCTUnwrap(snapshot.representation(using: .png, properties: [:])).write(to: Self.snapshots.appendingPathComponent("mv-hidden-editor.png"))
        window.contentView = nil

        // Render all layouts and phases, including a real blank frame, for visual review.
        for layout in ["Left", "Right", "Center"] {
            for index in [0, 1, 3] {
                var config = FrameViewConfig(defaults: testDefaults)
                config.layoutMode = layout
                config.useCustomColors = true
                config.bgR = 0.12; config.bgG = 0.16; config.bgB = 0.2
                let view = FrameView(meta: meta, coverImage: nil, currentTrackIndex: index, bgColor: .black, scale: 0.5, config: config)
                    .frame(width: 960, height: 540)
                let image = try XCTUnwrap(ImageRenderer(content: view).nsImage)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: Self.snapshots.appendingPathComponent("mv-hidden-\(layout)-\(index).png"))
            }
        }
    }

    func testHiddenTrackExportKeepsBlankDurationInBothRenderPaths() async throws {
        try await verifyHiddenTrackExport(variant: "original")
    }

    func testRevealExportKeeps22BlankTracksAndChapterHeadingInBothPaths() async throws {
        try await verifyHiddenTrackExport(variant: "blankRun")
    }

    func testInsertedRevealWaitMatchesAudioAndPicturesInBothPaths() async throws {
        try await verifyHiddenTrackExport(variant: "inserted")
    }

    private func verifyHiddenTrackExport(variant: String) async throws {
        let (directory, original) = try makeHiddenTrackFixture()
        var meta = original
        if variant != "original" {
            let chapter = AlbumChapter(title: "Secret Track")
            meta.chapters = [chapter]
            meta.tracks = [original.tracks[0]]
            if variant == "blankRun" {
                meta.tracks += (0..<22).map { i in
                    Track(title: "[Blank]", filePath: original.tracks[1].filePath,
                        duration: 1, detectedBlank: true, chapterID: i > 10 ? chapter.id : nil)
                }
            }
            var secret = original.tracks.last!
            secret.chapterID = chapter.id
            secret.entryTransition = TrackEntryTransition(style: .fadeThroughBlank,
                addedSilence: variant == "blankRun" ? 30 : 4)
            meta.tracks.append(secret)
        }
        let expectedDuration = variant == "blankRun" ? 26.0 : 8.0
        let sampleTimes = variant == "blankRun" ? [1.8, 3.3, 14.3, 23.95, 24.3] : [1.8, 3.3, 4.3, 5.8, 6.3]
        defer { try? FileManager.default.removeItem(at: directory) }
        for segmented in [true, false] {
            let suite = "HiddenExport-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(15, forKey: "videoFramerate")
            defaults.set(true, forKey: "useConstantFrameRate")
            defaults.set(segmented, forKey: "useSegmentAssembly")
            defaults.set("AAC", forKey: "audioQuality")
            defaults.set(true, forKey: "useCustomColors")
            for key in ["customBgColorR", "customBgColorG", "customBgColorB"] { defaults.set(0.15, forKey: key) }
            for key in ["customTextColorR", "customTextColorG", "customTextColorB"] { defaults.set(1.0, forKey: key) }
            defaults.set("Left", forKey: "layoutMode")
            defaults.set("Top", forKey: "verticalAlignment")
            defaults.set("Top", forKey: "metadataPosition")
            defaults.set(64.0, forKey: "titleFontSize")
            defaults.set(20.0, forKey: "subtitleFontSize")
            defaults.set(24.0, forKey: "trackFontSize")
            let output = directory.appendingPathComponent("output-\(segmented).mp4")
            let succeeded = await withCheckedContinuation { continuation in
                NativeVideoAssembler.assemble(meta: meta, coverImage: nil, resolution: "480p", outputURL: output, defaultsSuite: suite, progress: { _, _ in }, completion: { continuation.resume(returning: $0) })
            }
            XCTAssertTrue(succeeded)
            let asset = AVURLAsset(url: output)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audio = try XCTUnwrap(audioTracks.first)
            let video = try XCTUnwrap(videoTracks.first)
            let audioRange = try await audio.load(.timeRange)
            let videoRange = try await video.load(.timeRange)
            XCTAssertEqual(audioRange.duration.seconds, expectedDuration, accuracy: 0.07)
            XCTAssertEqual(videoRange.duration.seconds, expectedDuration, accuracy: 0.07)

            // Inspect decoded video: the list must still be present at the end of
            // the song, vanish during silence, then reappear before hidden audio.
            let generator = AVAssetImageGenerator(asset: asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            var textPixels: [Int] = []
            for seconds in sampleTimes {
                let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
                let snapshot = NSBitmapImageRep(cgImage: image)
                try snapshot.representation(using: .png, properties: [:])?.write(to: Self.snapshots.appendingPathComponent("mv-reveal-\(variant)-\(segmented)-\(seconds).png"))
                let width = image.width, height = image.height
                var bytes = [UInt8](repeating: 0, count: width * height * 4)
                let count = bytes.withUnsafeMutableBytes { storage -> Int in
                    let context = CGContext(data: storage.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                    let pixels = storage.bindMemory(to: UInt8.self)
                    let corner = ((height - 10) * width + width - 10) * 4
                    var changed = 0
                    for y in 0..<height {
                        for x in (width * 56 / 100)..<(width * 95 / 100) {
                            let offset = (y * width + x) * 4
                            if (0..<3).contains(where: { abs(Int(pixels[offset + $0]) - Int(pixels[corner + $0])) > 20 }) {
                                changed += 1
                            }
                        }
                    }
                    return changed
                }
                textPixels.append(count)
            }
            // The retained album title/subtitle contribute pixels even during
            // silence. Song rows add visible text before and after the gap.
            XCTAssertGreaterThan(textPixels[1], 100, "Album information stays visible")
            // Separate hardware-encoded blocks can slightly change edge pixels.
            // Allow 3% codec variation while requiring the same retained metadata.
            XCTAssertEqual(Double(textPixels[1]), Double(textPixels[2]), accuracy: Double(textPixels[1]) * 0.03)
            XCTAssertGreaterThan(textPixels[0], textPixels[1] + 100)
            XCTAssertGreaterThan(textPixels[3], textPixels[1] + 100)
            XCTAssertGreaterThan(textPixels[4], textPixels[1] + 100)

            let decoded = try AVAudioFile(forReading: output, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = AVAudioPCMBuffer(pcmFormat: decoded.processingFormat, frameCapacity: 4096)!
            for (seconds, silent) in [(3.0, true), (expectedDuration - 2.7, true), (expectedDuration - 1.7, false)] {
                decoded.framePosition = AVAudioFramePosition(seconds * decoded.processingFormat.sampleRate)
                try decoded.read(into: buffer, frameCount: 4096)
                let peak = (0..<Int(buffer.frameLength)).map { abs(buffer.floatChannelData![0][$0]) }.max() ?? 0
                if silent { XCTAssertLessThan(peak, 0.0001) }
                else { XCTAssertGreaterThan(peak, 0.05) }
            }
        }
    }

    func testCoverSamplingUsesDisplayedCoordinatesAndRejectsOutsideClicks() throws {
        let pixels = Data([
            255, 0, 0, 255, 0, 255, 0, 255,
            0, 0, 255, 255, 255, 255, 255, 255
        ])
        let provider = try XCTUnwrap(CGDataProvider(data: pixels as CFData))
        let image = try XCTUnwrap(CGImage(
            width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: 8, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let size = CGSize(width: 360, height: 180)
        let topLeft = try XCTUnwrap(CoverPixelSampler.color(in: image, at: CGPoint(x: 1, y: 1), displayedSize: size))
        let bottomLeft = try XCTUnwrap(CoverPixelSampler.color(in: image, at: CGPoint(x: 1, y: 170), displayedSize: size))
        let bottomRight = try XCTUnwrap(CoverPixelSampler.color(in: image, at: CGPoint(x: 360, y: 180), displayedSize: size))
        XCTAssertEqual(topLeft.redComponent, 1, accuracy: 0.02)
        XCTAssertEqual(topLeft.blueComponent, 0, accuracy: 0.02)
        XCTAssertEqual(bottomLeft.blueComponent, 1, accuracy: 0.02)
        XCTAssertEqual(bottomLeft.redComponent, 0, accuracy: 0.02)
        XCTAssertEqual(bottomRight.redComponent, 1, accuracy: 0.02)
        XCTAssertEqual(bottomRight.greenComponent, 1, accuracy: 0.02)
        XCTAssertNil(CoverPixelSampler.color(in: image, at: CGPoint(x: -1, y: 1), displayedSize: size))
        XCTAssertNil(CoverPixelSampler.color(in: image, at: .zero, displayedSize: .zero))
    }

    @MainActor
    func testColorWellDefersAndCoalescesPanelCallbacksWithoutEchoingOldModel() async {
        var selected = NSColor.black
        var writes = 0
        let picker = MacColorPicker(selection: Binding(
            get: { selected },
            set: { selected = $0; writes += 1 }
        ))
        let coordinator = picker.makeCoordinator()
        let well = NSColorWell()

        well.color = .red
        coordinator.colorChanged(well)
        well.color = .blue
        coordinator.colorChanged(well)
        coordinator.updateColorWell(well)

        XCTAssertEqual(writes, 0, "Do not mutate SwiftUI inside AppKit's color action.")
        XCTAssertEqual(well.color, NSColor.blue, "An older model must not reset the active picker.")
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(selected, NSColor.blue)
    }

    @MainActor
    func testRemovedColorWellCancelsPendingEditsAndDisconnectsPanel() async {
        var writes = 0
        let picker = MacColorPicker(selection: Binding(
            get: { .black },
            set: { _ in writes += 1 }
        ))
        let coordinator = picker.makeCoordinator()
        let well = NSColorWell()
        well.target = coordinator
        well.action = #selector(MacColorPicker.Coordinator.colorChanged(_:))
        well.color = .red
        coordinator.colorChanged(well)

        MacColorPicker.dismantleNSView(well, coordinator: coordinator)
        coordinator.colorChanged(well)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(writes, 0)
        XCTAssertNil(well.target)
        XCTAssertNil(well.action)
        XCTAssertFalse(well.isActive)
    }

    @MainActor
    func testPendingColorEditKeepsItsOriginalBinding() async {
        var first = NSColor.black
        var second = NSColor.white
        let coordinator = MacColorPicker(selection: Binding(
            get: { first }, set: { first = $0 }
        )).makeCoordinator()
        let well = NSColorWell()
        well.color = .red
        coordinator.colorChanged(well)
        coordinator.parent = MacColorPicker(selection: Binding(
            get: { second }, set: { second = $0 }
        ))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(first, NSColor.red)
        XCTAssertEqual(second, NSColor.white)
    }

    func testMissingAlbumMetadataUsesEmptyDomainValues() {
        let metadata = AlbumMetadata()

        XCTAssertTrue(metadata.title.isEmpty)
        XCTAssertTrue(metadata.artist.isEmpty)
        XCTAssertTrue(metadata.year.isEmpty)
        XCTAssertTrue(metadata.genre.isEmpty)
    }

    func testLocalMetadataUsesFolderNameWhenTagsAreMissing() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let album = root.appendingPathComponent("Example Artist - Example Album", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let metadata = await MetadataFetcher.getLocalMetadata(for: album, embeddedTags: nil)

        XCTAssertEqual(metadata.artist, "Example Artist")
        XCTAssertEqual(metadata.title, "Example Album")
    }

    @MainActor
    func testResetClearsAllAlbumScopedState() {
        let viewModel = AppViewModel(defaults: testDefaults)
        viewModel.meta.title = "Old Album"
        viewModel.meta.tracks = [Track(title: "Track", filePath: "/tmp/track.m4a", discNumber: 1, duration: 1)]
        viewModel.coverImage = NSImage(size: NSSize(width: 10, height: 10))
        viewModel.activeAlbumDirectory = URL(fileURLWithPath: "/tmp/old-album")
        viewModel.localInferredMeta = viewModel.meta
        viewModel.hasOnlineOverride = true
        viewModel.activeDisc = 1
        viewModel.previewDisc = 1
        viewModel.discBgColors = ["1": [0.1, 0.2, 0.3]]
        viewModel.discTextColors = ["1": [0.9, 0.8, 0.7]]
        viewModel.isHovering = true
        viewModel.requestCloseAlbum()

        viewModel.resetAll()

        XCTAssertTrue(viewModel.meta.tracks.isEmpty)
        XCTAssertNil(viewModel.coverImage)
        XCTAssertNil(viewModel.activeAlbumDirectory)
        XCTAssertNil(viewModel.localInferredMeta)
        XCTAssertFalse(viewModel.hasOnlineOverride)
        XCTAssertNil(viewModel.activeDisc)
        XCTAssertNil(viewModel.previewDisc)
        XCTAssertTrue(viewModel.discBgColors.isEmpty)
        XCTAssertTrue(viewModel.discTextColors.isEmpty)
        XCTAssertFalse(viewModel.isHovering)
        XCTAssertNil(viewModel.pendingTransition)
    }

    @MainActor
    func testOnlineSearchUsesTypedQueryThenFallsBackToAlbumTitle() {
        let viewModel = AppViewModel(defaults: testDefaults)
        viewModel.meta.title = "Fallback Album"

        viewModel.searchTerm = "  Artist and Album  "
        XCTAssertEqual(viewModel.onlineSearchQuery, "Artist and Album")

        viewModel.searchTerm = "   "
        XCTAssertEqual(viewModel.onlineSearchQuery, "Fallback Album")
    }

    func testRendererDefaultsMatchEditorDefaults() {
        let suiteName = "CoreBehaviorTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let configuration = FrameViewConfig(defaults: defaults)

        XCTAssertEqual(configuration.trackNumberStyle, 0)
        XCTAssertEqual(configuration.titleFontSize, 64)
        XCTAssertEqual(configuration.subtitleFontSize, 20)
        XCTAssertEqual(configuration.trackFontSize, 24)
    }

    func testVideoSettingsUseRec709AndClosedReusableSegments() {
        let suiteName = "VideoSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = NativeVideoAssembler.makeVideoSettings(
            renderSize: CGSize(width: 1920, height: 1080),
            fps: 30,
            defaults: defaults,
            independentSegment: true
        )
        let color = settings[AVVideoColorPropertiesKey] as? [String: Any]
        let compression = settings[AVVideoCompressionPropertiesKey] as? [String: Any]

        XCTAssertEqual(settings[AVVideoCodecKey] as? AVVideoCodecType, .h264)
        XCTAssertEqual(color?[AVVideoColorPrimariesKey] as? String, AVVideoColorPrimaries_ITU_R_709_2)
        XCTAssertEqual(color?[AVVideoTransferFunctionKey] as? String, AVVideoTransferFunction_ITU_R_709_2)
        XCTAssertEqual(color?[AVVideoYCbCrMatrixKey] as? String, AVVideoYCbCrMatrix_ITU_R_709_2)
        XCTAssertEqual(compression?[AVVideoAverageBitRateKey] as? Int, 8_000_000)
        XCTAssertEqual(compression?[AVVideoAllowFrameReorderingKey] as? Bool, false)
        XCTAssertEqual(compression?[kVTCompressionPropertyKey_AllowOpenGOP as String] as? Bool, false)
    }

    @MainActor
    func testAlbumPreferencesAreCopiedFromGlobalDefaultsWithoutBleedingBack() {
        let suiteName = "AlbumPreferenceTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("Right", forKey: "preset_layoutMode")
        defaults.set("480p", forKey: "videoResolution")
        AlbumPreferenceStore.prepareGlobalDefaults(in: defaults)

        XCTAssertEqual(defaults.string(forKey: "albumDefault.layoutMode"), "Right")
        XCTAssertEqual(defaults.string(forKey: "albumDefault.videoResolution"), "480p")

        defaults.set("4K", forKey: "albumDefault.videoResolution")
        let model = AppViewModel(defaults: defaults)
        XCTAssertEqual(model.albumPreferences.export.resolution, .ultraHD)

        model.albumPreferences.export.resolution = .hd
        XCTAssertEqual(defaults.string(forKey: "albumDefault.videoResolution"), "4K")
    }

    func testAlbumSettingsRemainBackwardCompatibleAndPersistExportProfile() throws {
        let legacyData = Data(#"{"metaTitle":"Legacy Album","layoutMode":"Left"}"#.utf8)
        let legacy = try JSONDecoder().decode(AlbumSettingsData.self, from: legacyData)
        XCTAssertEqual(legacy.metaTitle, "Legacy Album")
        XCTAssertNil(legacy.videoResolution)

        var settings = AlbumSettingsData()
        settings.videoResolution = "4K"
        settings.videoFramerate = 60
        settings.outputFormat = "mov"
        settings.audioQuality = "Lossless"

        let decoded = try JSONDecoder().decode(
            AlbumSettingsData.self,
            from: JSONEncoder().encode(settings)
        )
        XCTAssertEqual(decoded.videoResolution, "4K")
        XCTAssertEqual(decoded.videoFramerate, 60)
        XCTAssertEqual(decoded.outputFormat, "mov")
        XCTAssertEqual(decoded.audioQuality, "Lossless")
    }

    func testVirtualTracksPreserveDurationAndDiscBoundaries() {
        let source = Track(title: "Continuous Mix", filePath: "/tmp/mix.wav", duration: 600)
        let tracks = AudioScanner.parseVirtualTracks(
            from: "Disc 1\n00:00 Opening\n03:00 Middle\nDisc 2\n07:00 Finale",
            originalTrack: source
        )

        XCTAssertEqual(tracks.map(\.title), ["Opening", "Middle", "Finale"])
        XCTAssertEqual(tracks.map(\.discNumber), [1, 1, 2])
        XCTAssertEqual(tracks.reduce(0) { $0 + $1.duration }, 600, accuracy: 0.001)
    }

    func testSegmentRendererHonorsSelectedFrameRate() async throws {
        let audioURL = TestMedia.neonPulse
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path))

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MusicVideoMacAppTests-\(UUID().uuidString).mp4")
        let suiteName = "RenderIntegrationTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.set(30, forKey: "videoFramerate")
        defaults.set(true, forKey: "useConstantFrameRate")
        defaults.set(true, forKey: "useSegmentAssembly")
        defaults.set(true, forKey: "hardwareAcceleration")
        defaults.set("AAC", forKey: "audioQuality")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: outputURL)
        }

        var metadata = AlbumMetadata()
        metadata.title = "Frame Rate Test"
        metadata.artist = "Test Artist"
        metadata.tracks = [
            Track(title: "First", filePath: audioURL.path, duration: 2.25),
            Track(title: "Second", filePath: audioURL.path, duration: 2.4)
        ]

        let succeeded = await withCheckedContinuation { continuation in
            NativeVideoAssembler.assemble(
                meta: metadata,
                coverImage: nil,
                resolution: "480p",
                outputURL: outputURL,
                defaultsSuite: suiteName,
                progress: { _, _ in },
                completion: { continuation.resume(returning: $0) }
            )
        }

        XCTAssertTrue(succeeded)
        let asset = AVURLAsset(url: outputURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let videoTrack = try XCTUnwrap(videoTracks.first)
        let audioTrack = try XCTUnwrap(audioTracks.first)
        let nominalFrameRate = try await videoTrack.load(.nominalFrameRate)
        XCTAssertEqual(nominalFrameRate, 30, accuracy: 0.1)

        let videoDuration = try await videoTrack.load(.timeRange).duration.seconds
        let audioDuration = try await audioTrack.load(.timeRange).duration.seconds
        XCTAssertGreaterThanOrEqual(videoDuration, audioDuration)
        XCTAssertEqual(videoDuration, audioDuration, accuracy: 1.0 / 30.0)

        let reader = try AVAssetReader(asset: asset)
        let readerOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        readerOutput.alwaysCopiesSampleData = false
        XCTAssertTrue(reader.canAdd(readerOutput))
        reader.add(readerOutput)
        XCTAssertTrue(reader.startReading())

        var previousPTS = CMTime.negativeInfinity
        var hiddenSampleCount = 0
        while let sample = readerOutput.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            if pts.isNumeric {
                XCTAssertGreaterThanOrEqual(CMTimeCompare(pts, previousPTS), 0)
                previousPTS = pts
            }
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
               attachments.contains(where: { ($0[kCMSampleAttachmentKey_DoNotDisplay] as? Bool) == true }) {
                hiddenSampleCount += 1
            }
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertEqual(hiddenSampleCount, 0)
    }

    func testLosslessSegmentAssemblyHasAlignedDurationsAndNoDisplayOnlyPreroll() async throws {
        let audioURL = TestMedia.neonPulse
        XCTAssertTrue(FileManager.default.fileExists(atPath: audioURL.path))

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MusicVideoMacApp-PassthroughTests-\(UUID().uuidString).mov")
        let suiteName = "PassthroughIntegrationTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.set(30, forKey: "videoFramerate")
        defaults.set(true, forKey: "useConstantFrameRate")
        defaults.set(true, forKey: "useSegmentAssembly")
        defaults.set(true, forKey: "hardwareAcceleration")
        defaults.set("Lossless", forKey: "audioQuality")
        defaults.set(0, forKey: "videoDitherIntensity")
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: outputURL)
        }

        var metadata = AlbumMetadata()
        metadata.title = "Passthrough Boundary Test"
        metadata.artist = "Test Artist"
        metadata.tracks = [
            Track(title: "First", filePath: audioURL.path, discNumber: 1, duration: 2.25),
            Track(title: "Second", filePath: audioURL.path, discNumber: 1, duration: 2.4)
        ]

        let succeeded = await withCheckedContinuation { continuation in
            NativeVideoAssembler.assemble(
                meta: metadata,
                coverImage: nil,
                resolution: "480p",
                outputURL: outputURL,
                defaultsSuite: suiteName,
                progress: { _, _ in },
                completion: { continuation.resume(returning: $0) }
            )
        }
        XCTAssertTrue(succeeded)

        let asset = AVURLAsset(url: outputURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let videoTrack = try XCTUnwrap(videoTracks.first)
        let audioTrack = try XCTUnwrap(audioTracks.first)
        let videoDuration = try await videoTrack.load(.timeRange).duration.seconds
        let audioDuration = try await audioTrack.load(.timeRange).duration.seconds
        XCTAssertEqual(videoDuration, audioDuration, accuracy: 1.0 / 30.0)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        XCTAssertTrue(reader.canAdd(output))
        reader.add(output)
        XCTAssertTrue(reader.startReading())

        var previousPTS = CMTime.negativeInfinity
        var hiddenSampleCount = 0
        var timedSampleCount = 0
        while let sample = output.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            if pts.isNumeric {
                XCTAssertGreaterThanOrEqual(CMTimeCompare(pts, previousPTS), 0)
                previousPTS = pts
                timedSampleCount += 1
            }

            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]],
               attachments.contains(where: { ($0[kCMSampleAttachmentKey_DoNotDisplay] as? Bool) == true }) {
                hiddenSampleCount += 1
            }
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertGreaterThan(timedSampleCount, 0)
        XCTAssertEqual(hiddenSampleCount, 0)
    }
}

extension CoreBehaviorTests {
    private var longCredits: String {
        "桜島麻衣（CV：瀬戸麻沙美）、古賀朋絵（CV：東山奈央）、双葉理央（CV：種﨑敦美）、豊浜のどか（CV：内田真礼）、梓川かえで（CV：久保ユリカ）、牧之原翔子（CV：水瀬いのり）"
    }

    private func creditFixture(layout: String = "Left", count: Int = 4) -> (AlbumMetadata, FrameViewConfig) {
        var meta = AlbumMetadata()
        meta.title = "不可思議のカルテ"
        meta.artist = longCredits
        meta.year = "2018"
        meta.genre = "Anime"
        meta.cjkVariant = "JP"
        meta.tracks = (0..<count).map { i in
            Track(title: i == 1 ? "BABY!" : "不可思議のカルテ \(i + 1)", artist: longCredits + "、Guest \(i + 1)", filePath: "", discNumber: 1, duration: 2)
        }
        let suite = "CreditLayout-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        var config = FrameViewConfig(defaults: defaults)
        defaults.removePersistentDomain(forName: suite)
        config.fontFamily = "System"
        config.layoutMode = layout
        config.subtitleFontSize = 28
        config.trackFontSize = 30
        config.useCustomColors = true
        config.bgR = 0.10; config.bgG = 0.13; config.bgB = 0.18
        return (meta, config)
    }

    @MainActor
    func testLongCreditsPreserveNamesAndPreferPersonBoundaries() throws {
        let (meta, config) = creditFixture()
        let layout = FrameTextLayout(meta: meta, config: config)
        let item = try XCTUnwrap(layout.metadata[1])
        XCTAssertNotNil(item.details)
        XCTAssertEqual(item.subtitle.lines.map(\.text).joined(), longCredits)
        XCTAssertGreaterThan(item.subtitle.lines.count, 1)
        for line in item.subtitle.lines {
            XCTAssertEqual(line.text.filter { $0 == "（" }.count, line.text.filter { $0 == "）" }.count)
            XCTAssertLessThanOrEqual(line.width, item.subtitle.width + 0.5)
        }
        XCTAssertFalse(layout.rows[0].inline)
        XCTAssertEqual(layout.rows[0].artist.lines.map(\.text).joined(), meta.tracks[0].artist)
        XCTAssertFalse(layout.subtitleOverflow)
        XCTAssertFalse(layout.trackOverflow)
        let font = NSFont.systemFont(ofSize: 24)
        let unicode = "👩🏽‍🎤e\u{301}音楽👨‍👩‍👧‍👦" + String(repeating: "長い名前", count: 30)
        let block = FrameTextBlock(unicode, width: 120, regular: font, credits: true)
        XCTAssertEqual(block.lines.map(\.text).joined(), unicode)
        XCTAssertFalse(block.lines.contains { $0.text.contains("\u{FFFD}") })
    }

    @MainActor
    func testCreditPaginationPreservesOrderAndFitsBothColumns() {
        for mode in ["Left", "Right", "Center"] {
            var (meta, config) = creditFixture(layout: mode, count: 40)
            config.trackFontSize = 38
            meta.tracks[19].coverOnlyOverride = true
            for i in 30..<40 { meta.tracks[i].discNumber = 2 }
            let layout = FrameTextLayout(meta: meta, config: config)
            XCTAssertEqual(layout.pages.flatMap(\.indices), meta.tracks.indices.filter { !meta.tracks[$0].isCoverOnly })
            XCTAssertGreaterThan(layout.pages.count, mode == "Center" ? 2 : 4)
            XCTAssertFalse(layout.trackOverflow)
            for page in layout.pages {
                let indices = page.indices
                XCTAssertEqual(Set(indices.map { meta.tracks[$0].discNumber }).count, 1)
                XCTAssertEqual(Set(indices.map { meta.isHiddenTrack(at: $0) }).count, 1)
                let item = layout.metadata[meta.tracks[indices[0]].discNumber ?? 1]!
                let available = mode == "Center" ? 960 : 920 - item.height - 30
                for column in [page.left, page.right] where !column.isEmpty {
                    let height = column.reduce(CGFloat(0)) { $0 + layout.rows[$1].height } + CGFloat(column.count - 1) * 15
                    XCTAssertLessThanOrEqual(height, available)
                }
            }
        }
    }

    @MainActor
    func testShortCreditsKeepInlineLayoutAndExtremeNamesReportOverflow() {
        var (meta, config) = creditFixture(count: 12)
        meta.artist = "Cornelius"
        meta.tracks = (0..<12).map { Track(title: "Point \($0)", artist: "Guest", filePath: "", duration: 1) }
        var layout = FrameTextLayout(meta: meta, config: config)
        XCTAssertNil(layout.metadata[1]?.details)
        XCTAssertTrue(layout.rows.allSatisfy(\.inline))
        XCTAssertEqual(layout.pages.count, 1)
        meta.artist = String(repeating: longCredits, count: 30)
        config.layoutMode = "Center"
        layout = FrameTextLayout(meta: meta, config: config)
        XCTAssertTrue(layout.subtitleOverflow)
    }

    @MainActor
    func testCreditFramesAtMultipleScalesAndTransitionPhases() throws {
        for mode in ["Left", "Right", "Center"] {
            let (meta, config) = creditFixture(layout: mode, count: 18)
            let plan = FrameTextLayout(meta: meta, config: config)
            let nextPageIndex = plan.pages.dropFirst().first?.indices.first ?? 1
            for (label, index, next, phase, scale) in [
                ("start", 0, 1, 0.0, 0.5),
                ("page", nextPageIndex - 1, nextPageIndex, 0.5, 0.5),
                ("next", nextPageIndex, nextPageIndex, 0.0, 0.5),
                ("480p", 0, 1, 1.0, 480.0 / 1080.0),
                ("4k", 0, 1, 0.0, 2.0)
            ] {
                let frame = FrameView(meta: meta, coverImage: nil, currentTrackIndex: index, nextTrackIndex: next,
                    transitionProgress: phase, bgColor: .black, scale: scale, config: config)
                XCTAssertEqual(frame.textLayout.pages.map(\.indices), plan.pages.map(\.indices))
                let renderer = ImageRenderer(content: frame.frame(width: 1920 * scale, height: 1080 * scale))
                let image = try XCTUnwrap(renderer.nsImage)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: Self.snapshots.appendingPathComponent("mv-credits-\(mode)-\(label).png"))
            }
        }
    }

    @MainActor
    func testShortLastPageKeepsBottomAnchorDuringPageTurn() throws {
        for mode in ["Left", "Right", "Center"] {
            for alignment in ["Split", "Bottom"] {
                var (meta, config) = creditFixture(layout: mode)
                config.verticalAlignment = alignment
                config.metadataPosition = "Top"
                config.titleFontSize = 40
                config.subtitleFontSize = 20
                config.trackFontSize = 24
                config.bgR = 0; config.bgG = 0; config.bgB = 0
                config.textR = 1; config.textG = 1; config.textB = 1
                meta.title = "Compilation"
                meta.artist = "Various Artists"
                meta.tracks = (0..<(mode == "Center" ? 27 : 15)).map { _ in
                    Track(title: "Track", artist: "Guest", filePath: "", duration: 1)
                }
                let plan = FrameTextLayout(meta: meta, config: config)
                XCTAssertEqual(plan.pages.count, 2)
                let next = try XCTUnwrap(plan.pages.last?.indices.first)
                var bottoms = [Int]()
                for phase in [0.0, 0.5, 1.0] {
                    let view = FrameView(meta: meta, coverImage: nil, currentTrackIndex: next - 1,
                        nextTrackIndex: next, transitionProgress: phase, bgColor: .black, scale: 0.5, config: config)
                    let renderer = ImageRenderer(content: view.frame(width: 960, height: 540))
                    renderer.scale = 1
                    let image = try XCTUnwrap(renderer.nsImage)
                    let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
                    // Layout names describe the cover position, not the text.
                    let xRange = mode == "Left" ? 470..<570 : 50..<150
                    let bottom = (150..<530).reversed().first { y in
                        xRange.contains { x in
                            guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                            return c.redComponent > 0.2 && c.greenComponent > 0.2 && c.blueComponent > 0.2
                        }
                    }
                    bottoms.append(try XCTUnwrap(bottom))
                }
                // Highlight scaling may move glyph ink slightly within the fixed
                // final row, but must never move a short page hundreds of pixels.
                XCTAssertLessThanOrEqual(bottoms.max()! - bottoms.min()!, 4, "\(mode) / \(alignment): \(bottoms)")
            }
        }
    }

    @MainActor
    func testDiscHeadingStaysAttachedToShortPages() throws {
        for mode in ["Left", "Right", "Center"] {
            var (meta, config) = creditFixture(layout: mode)
            config.verticalAlignment = "Split"
            config.metadataPosition = "Top"
            config.discLabelPosition = "Above Tracks"
            config.titleFontSize = 40
            config.subtitleFontSize = 20
            config.trackFontSize = 24
            config.bgR = 0; config.bgG = 0; config.bgB = 0
            config.textR = 1; config.textG = 1; config.textB = 1
            meta.title = "Compilation"
            meta.artist = "Various Artists"
            let firstDiscCount = mode == "Center" ? 27 : 15
            meta.tracks = (0..<(firstDiscCount + 2)).map { i in
                Track(title: "Track", artist: "Guest", filePath: "", discNumber: i < firstDiscCount ? 1 : 2, duration: 1)
            }
            let plan = FrameTextLayout(meta: meta, config: config)
            XCTAssertEqual(plan.pages.count, 3)
            XCTAssertEqual(plan.discHeadings[1]?.title.lines.map(\.text).joined(), "Disc 1")
            XCTAssertEqual(plan.discHeadings[2]?.title.lines.map(\.text).joined(), "Disc 2")
            for index in [firstDiscCount - 1, firstDiscCount] {
                let frame = FrameView(meta: meta, coverImage: nil, currentTrackIndex: index,
                    bgColor: .black, scale: 0.5, config: config)
                let renderer = ImageRenderer(content: frame.frame(width: 960, height: 540))
                renderer.scale = 1
                let image = try XCTUnwrap(renderer.nsImage)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
                let xRange = mode == "Left" ? 470..<570 : 50..<150
                var bands = [ClosedRange<Int>]()
                for y in 150..<530 {
                    let hasInk = xRange.contains { x in
                        guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                        return c.redComponent > 0.2 && c.greenComponent > 0.2 && c.blueComponent > 0.2
                    }
                    if hasInk {
                        if let last = bands.last, last.upperBound == y - 1 {
                            bands[bands.count - 1] = last.lowerBound...y
                        } else { bands.append(y...y) }
                    }
                }
                let page = plan.page(containing: index)
                let count = mode == "Center" ? page.left.count : page.indices.count
                XCTAssertEqual(bands.count, count + 1, "One disc heading plus every track: \(mode)")
                for (a, b) in zip(bands, bands.dropFirst()) {
                    XCTAssertLessThan(b.lowerBound - a.upperBound, 24, "Heading must not float above its short page: \(mode)")
                }
                if mode == "Right" && index == firstDiscCount - 1 {
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                        .write(to: Self.snapshots.appendingPathComponent("mv-disc-heading-short-page.png"))
                }
            }
            config.discLabelPosition = "Hidden"
            XCTAssertTrue(FrameTextLayout(meta: meta, config: config).discHeadings.isEmpty)
        }
    }

    @MainActor
    func testInlineArtistFollowsVisibleTitleAtEveryEmphasisSize() throws {
        var (meta, config) = creditFixture()
        config.trackFontSize = 24
        for title in ["wildcard", "Illuminaire (65daysofstatic remix)", "ペトリコール", "👩🏽‍🎤 café"] {
            meta.tracks = [Track(title: title, artist: "Guest", filePath: "", duration: 1)]
            let row = FrameTextLayout(meta: meta, config: config).rows[0]
            XCTAssertTrue(row.inline)
            for progress in [0.0, 0.5, 1.0] {
                let emphasis = (1 + 0.2 * progress) / 1.2
                let view = PlannedInlineTrackText(row: row,
                    titleColor: Color(red: 1, green: 0, blue: 0), artistColor: Color(red: 0, green: 1, blue: 0),
                    scale: 1, progress: progress, emphasisScale: emphasis).background(.black)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1
                let image = try XCTUnwrap(renderer.nsImage)
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
                var titleRight = 0
                var artistLeft = bitmap.pixelsWide
                for y in 0..<bitmap.pixelsHigh {
                    for x in 0..<bitmap.pixelsWide {
                        guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                        if c.redComponent > 0.25 && c.greenComponent < 0.1 { titleRight = max(titleRight, x) }
                        if c.greenComponent > 0.25 && c.redComponent < 0.1 { artistLeft = min(artistLeft, x) }
                    }
                }
                XCTAssertGreaterThan(artistLeft, titleRight)
                XCTAssertLessThan(artistLeft - titleRight, 18, "Unexpected title-credit gap for \(title) at \(progress)")
            }
        }
    }

    @MainActor
    func testCompilationPageFramesForVisualReview() throws {
        var (meta, config) = creditFixture()
        meta.title = "残響record Compilation vol.4"
        meta.artist = "Various Artists"
        meta.year = "2014"
        meta.genre = "Alternative Rock"
        let songs = [
            ("wildcard", "cinema staff"), ("Reverberation", "ATATA"), ("ペトリコール", "雨のパレード"),
            ("お祭りも〜ど", "chouchou merged syrups."), ("Traumerei", "perfect piano lesson"), ("so f y", "Rumb"),
            ("Illuminaire (65daysofstatic remix)", "Rolo Tomassi"), ("赤札", "People In The Box"),
            ("R.O.D (stayed in shell)", "mudy on the 昨晩"), ("変声期", "ハイスイノナサ x 藤江香織"),
            ("かける鳥", "TOKYOGUM"), ("De Niro", "Spielberg"), ("Fuguefat", "The Octopus Project"),
            ("引用の『妙』は深い陰影の底に在り、幽かな閃きにより趣を宿す。", "te’"), ("夢見た 蒼", "tayuta")
        ]
        meta.tracks = songs.map { Track(title: $0.0, artist: $0.1, filePath: "", duration: 1) }
        config.verticalAlignment = "Split"
        config.layoutMode = "Right"
        config.metadataPosition = "Top"
        config.isCompilation = true
        config.fontFamily = "Lexend"
        config.titleFontSize = 56
        config.subtitleFontSize = 20
        config.trackFontSize = 24
        config.bgR = 0.07; config.bgG = 0.11; config.bgB = 0.10
        config.textR = 0.88; config.textG = 0.88; config.textB = 0.65
        let plan = FrameTextLayout(meta: meta, config: config)
        XCTAssertEqual(plan.pages.map { $0.indices.count }, [12, 3])
        for (label, index, next, phase, scale) in [
            ("first", 0, 0, 0.0, 0.5), ("turn", 11, 12, 0.5, 0.5),
            ("last", 14, 14, 0.0, 0.5), ("last-4k", 14, 14, 0.0, 2.0)
        ] {
            let frame = FrameView(meta: meta, coverImage: nil, currentTrackIndex: index, nextTrackIndex: next,
                transitionProgress: phase, bgColor: .black, scale: scale, config: config)
            let renderer = ImageRenderer(content: frame.frame(width: 1920 * scale, height: 1080 * scale))
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.nsImage)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: try XCTUnwrap(image.tiffRepresentation)))
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: Self.snapshots.appendingPathComponent("mv-compilation-\(label).png"))
        }
    }
}

extension CoreBehaviorTests {
    @MainActor
    func testLongCreditsExportWithHeightBasedPageTurnInBothRenderPaths() async throws {
        let (directory, audioMeta) = try makeHiddenTrackFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        var meta = audioMeta
        meta.title = "不可思議のカルテ"
        meta.artist = longCredits
        meta.year = "2018"
        meta.genre = "Anime"
        meta.cjkVariant = "JP"
        for i in meta.tracks.indices {
            meta.tracks[i].coverOnlyOverride = false
            meta.tracks[i].title = "不可思議のカルテ \(i + 1)"
            meta.tracks[i].artist = longCredits + "、" + longCredits
        }
        for segmented in [true, false] {
            let suite = "LongCreditExport-\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(15, forKey: "videoFramerate")
            defaults.set(true, forKey: "useConstantFrameRate")
            defaults.set(segmented, forKey: "useSegmentAssembly")
            defaults.set("AAC", forKey: "audioQuality")
            defaults.set("System", forKey: "fontFamily")
            defaults.set("Left", forKey: "layoutMode")
            defaults.set("Split", forKey: "verticalAlignment")
            defaults.set("Top", forKey: "metadataPosition")
            defaults.set(28.0, forKey: "subtitleFontSize")
            defaults.set(42.0, forKey: "trackFontSize")
            defaults.set(true, forKey: "useCustomColors")
            for key in ["customBgColorR", "customBgColorG", "customBgColorB"] { defaults.set(0.15, forKey: key) }
            for key in ["customTextColorR", "customTextColorG", "customTextColorB"] { defaults.set(1.0, forKey: key) }
            let config = FrameViewConfig(defaults: defaults)
            let layout = FrameTextLayout(meta: meta, config: config)
            XCTAssertGreaterThan(layout.pages.count, 1)
            XCTAssertFalse(layout.trackOverflow)
            let output = directory.appendingPathComponent("credits-\(segmented).mp4")
            let succeeded = await withCheckedContinuation { continuation in
                NativeVideoAssembler.assemble(meta: meta, coverImage: nil, resolution: "480p", outputURL: output, defaultsSuite: suite, progress: { _, _ in }, completion: { continuation.resume(returning: $0) })
            }
            XCTAssertTrue(succeeded)
            let asset = AVURLAsset(url: output)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let range = try await XCTUnwrap(tracks.first).load(.timeRange)
            XCTAssertEqual(range.duration.seconds, 8, accuracy: 0.07)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            XCTAssertEqual(audio.count, 1)
            let generator = AVAssetImageGenerator(asset: asset)
            for seconds in [0.8, 6.8] {
                let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
                let bitmap = NSBitmapImageRep(cgImage: image)
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: Self.snapshots.appendingPathComponent("mv-credit-export-\(segmented)-\(seconds).png"))
            }
        }
    }

    @MainActor
    func testLayoutMeasurementUsesCompleteConfigurationAndAutoFitPreservesOtherSizes() {
        var (meta, config) = creditFixture(layout: "Right", count: 16)
        meta.title = String(repeating: "Very long album title ", count: 20)
        config.fontFamily = "Custom"; config.customFontName = "Helvetica"
        config.verticalAlignment = "Split"; config.metadataPosition = "Bottom"
        config.titleFontSize = 120; config.subtitleFontSize = 36; config.trackFontSize = 32
        let before = config
        let measured = FrameLayoutMeasurement.measure(meta: meta, config: config)
        let rendered = FrameTextLayout(meta: meta, config: config)
        XCTAssertEqual(measured.titleOverflow, rendered.titleOverflow)
        XCTAssertEqual(measured.subtitleOverflow, rendered.subtitleOverflow)
        XCTAssertEqual(measured.trackOverflow, rendered.trackOverflow)
        let size = FrameLayoutMeasurement.autoFit(.title, meta: meta, config: config)
        XCTAssertLessThanOrEqual(size, before.titleFontSize)
        config.titleFontSize = size
        XCTAssertTrue(size <= 10 || !FrameLayoutMeasurement.measure(meta: meta, config: config).titleOverflow)
        XCTAssertEqual(config.subtitleFontSize, before.subtitleFontSize)
        XCTAssertEqual(config.trackFontSize, before.trackFontSize)
        XCTAssertEqual(config.customFontName, before.customFontName)
    }

    @MainActor
    func testAlbumSettingBindingsKeepTheirSessionAndDefaultsScope() throws {
        struct Probe: View {
            @AlbumSetting private var size: Double
            let capture: (Binding<Double>) -> Void
            init(scope: AlbumPreferenceScope, capture: @escaping (Binding<Double>) -> Void) {
                _size = AlbumSetting(\.appearance.titleFontSize, scope: scope)
                self.capture = capture
            }
            var body: some View {
                let _ = capture($size)
                Text("Probe")
            }
        }
        let model = AppViewModel(defaults: testDefaults)
        var current: Binding<Double>?, global: Binding<Double>?
        let host = NSHostingView(rootView: VStack {
            Probe(scope: .current) { current = $0 }
            Probe(scope: .defaults) { global = $0 }
        }.environment(model))
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        host.layoutSubtreeIfNeeded()
        let oldCurrent = try XCTUnwrap(current)
        let defaultBinding = try XCTUnwrap(global)
        oldCurrent.wrappedValue = 88
        XCTAssertEqual(model.albumPreferences.appearance.titleFontSize, 88)
        XCTAssertEqual(model.globalSettings.appearance.titleFontSize, 64)
        model.resetAll()
        oldCurrent.wrappedValue = 99
        XCTAssertEqual(model.albumPreferences.appearance.titleFontSize, 64)
        XCTAssertEqual(oldCurrent.wrappedValue, 64)
        defaultBinding.wrappedValue = 72
        XCTAssertEqual(model.globalSettings.appearance.titleFontSize, 72)
        XCTAssertEqual(model.albumPreferences.appearance.titleFontSize, 64)
    }

    @MainActor
    func testCreditOverflowSimulationMatchesRenderedLayout() {
        let (meta, fixtureConfig) = creditFixture(layout: "Center", count: 30)
        let viewModel = AppViewModel(defaults: testDefaults)
        viewModel.meta = meta
        var config = FrameViewConfig(defaults: testDefaults)
        config.fontFamily = fixtureConfig.fontFamily
        config.layoutMode = fixtureConfig.layoutMode
        config.titleFontSize = fixtureConfig.titleFontSize
        config.subtitleFontSize = fixtureConfig.subtitleFontSize
        config.trackFontSize = fixtureConfig.trackFontSize
        config.trackNumberStyle = fixtureConfig.trackNumberStyle
        config.isCompilation = fixtureConfig.isCompilation
        config.coverScale = fixtureConfig.coverScale
        let plan = FrameTextLayout(meta: meta, config: config)
        let simulation = FrameLayoutMeasurement.measure(meta: meta, config: config)
        XCTAssertEqual(simulation.titleOverflow, plan.titleOverflow)
        XCTAssertEqual(simulation.subtitleOverflow, plan.subtitleOverflow)
        XCTAssertEqual(simulation.trackOverflow, plan.trackOverflow)
    }
}

extension CoreBehaviorTests {
    @MainActor
    func testLiveChapterColorBindingsStayWithTheirOriginalAlbumAndChapter() throws {
        let model = AppViewModel(defaults: testDefaults)
        let a = AlbumChapter(title: "雫")
        let b = AlbumChapter(title: "痕")
        let first = Track(title: "A", filePath: "", duration: 1, chapterID: a.id)
        let second = Track(title: "B", filePath: "", duration: 1, chapterID: b.id)
        model.meta.chapters = [a, b]
        model.meta.tracks = [first, second]
        let old = model.chapterColorBinding(chapterID: a.id, anchorTrackID: first.id, text: false)
        let other = model.chapterColorBinding(chapterID: b.id, anchorTrackID: second.id, text: true)
        old.wrappedValue = [0.1, 0.2, 0.3]
        other.wrappedValue = [0.9, 0.8, 0.7]
        // Retained panel actions do not follow the current preview selection.
        old.wrappedValue = [0.2, 0.3, 0.4]
        XCTAssertEqual(model.meta.chapters[0].backgroundColor, [0.2, 0.3, 0.4])
        XCTAssertNil(model.meta.chapters[1].backgroundColor)
        XCTAssertEqual(model.meta.chapters[1].textColor, [0.9, 0.8, 0.7])
        XCTAssertEqual(model.renderMetadata().chapters, model.meta.chapters)
        old.wrappedValue = [1, 2]
        XCTAssertEqual(old.wrappedValue, [0.2, 0.3, 0.4], "Invalid RGB must be rejected")
        old.wrappedValue = nil
        XCTAssertNil(model.meta.chapters[0].backgroundColor, "Disabling restores inheritance")
        // Saved chapter IDs can survive a reload, but the new track identities do not.
        model.meta.tracks = [Track(title: "Reloaded", filePath: "", duration: 1, chapterID: a.id)]
        old.wrappedValue = [1, 0, 0]
        XCTAssertNil(model.meta.chapters[0].backgroundColor)
        XCTAssertNil(old.wrappedValue)
        model.meta.tracks = [second]
        model.meta.removeChapter(b.id)
        other.wrappedValue = [1, 0, 0]
        XCTAssertNil(other.wrappedValue)
    }

    // Reproduces the saved two-disc BRS album, including its unnamed 29.973s
    // interval and a separately grouped, explicitly revealed instrumental.
    @MainActor
    private func blackRockShooterPreviewFixture() -> (AppViewModel, UserDefaults) {
        let model = AppViewModel(defaults: testDefaults)
        let chapter = AlbumChapter(title: "Secret Track",
            backgroundColor: [0.6665292978286743, 0.6784230470657349, 0.7058662176132202], textColor: [0.03827805072069168, 0.44767600297927856, 0.6743782758712769])
        model.meta.title = "BLACK★ROCK SHOOTER ANIMATION; ORIGINAL SOUNDTRACK & REMIXES"
        model.meta.artist = "ryo"; model.meta.year = "2011"; model.meta.genre = "Soundtrack"
        model.meta.chapters = [chapter]; model.meta.separateChapterColors = true
        model.meta.tracks = [
            Track(title: "Opening", artist: "ryo", filePath: "", discNumber: 1, duration: 74.32),
            Track(title: "風景", artist: "ryo", filePath: "", discNumber: 1, duration: 82.74666666666667),
            Track(title: "BRSのテーマ 1", artist: "ryo", filePath: "", discNumber: 1, duration: 69.36),
            Track(title: "駆ける", artist: "ryo", filePath: "", discNumber: 1, duration: 97.14666666666666),
            Track(title: "校長先生", artist: "ryo", filePath: "", discNumber: 1, duration: 44.29333333333334),
            Track(title: "BRSのテーマ 2", artist: "ryo", filePath: "", discNumber: 1, duration: 130.50666666666666),
            Track(title: "吹いてみた", artist: "ryo", filePath: "", discNumber: 1, duration: 29.986666666666668),
            Track(title: "戦い", artist: "ryo", filePath: "", discNumber: 1, duration: 40.72),
            Track(title: "夕暮れ", artist: "ryo", filePath: "", discNumber: 1, duration: 116.25333333333333),
            Track(title: "緊張", artist: "ryo", filePath: "", discNumber: 1, duration: 41.84),
            Track(title: "One day", artist: "ryo", filePath: "", discNumber: 1, duration: 104.30666666666667),
            Track(title: "白熱", artist: "ryo", filePath: "", discNumber: 1, duration: 46.13333333333333),
            Track(title: "スナップ", artist: "ryo", filePath: "", discNumber: 1, duration: 119.92),
            Track(title: "悲しみ", artist: "ryo", filePath: "", discNumber: 1, duration: 108.33333333333333),
            Track(title: "シャウト", artist: "ryo", filePath: "", discNumber: 1, duration: 95.50666666666666),
            Track(title: "事実", artist: "ryo", filePath: "", discNumber: 1, duration: 163.69333333333333),
            Track(title: "迷走", artist: "ryo", filePath: "", discNumber: 1, duration: 60.68),
            Track(title: "Battle of BRS", artist: "ryo", filePath: "", discNumber: 1, duration: 149.92),
            Track(title: "悲壮", artist: "ryo", filePath: "", discNumber: 1, duration: 110.33333333333333),
            Track(title: "小さな魂", artist: "ryo", filePath: "", discNumber: 1, duration: 104.65333333333334),
            Track(title: "勇壮", artist: "ryo", filePath: "", discNumber: 1, duration: 135.62666666666667),
            Track(title: "BRSのテーマ 3", artist: "ryo", filePath: "", discNumber: 1, duration: 86.81333333333333),
            Track(title: "Braveheart / THE GOMBAND", artist: "ryo", filePath: "", discNumber: 1, duration: 243.57333333333332),
            Track(title: "明日へ", artist: "ryo", filePath: "", discNumber: 1, duration: 47.6),
            Track(title: "", artist: nil, filePath: "", discNumber: 1, duration: 29.973333333333333, coverOnlyOverride: true, entryTransition: TrackEntryTransition(style: .standard, addedSilence: 0)),
            Track(title: "Braveheart (Instrumental)", artist: "ryo", filePath: "", discNumber: 1, duration: 244.57333333333332, chapterID: chapter.id, entryTransition: TrackEntryTransition(style: .fadeThroughBlank, addedSilence: 0)),
            Track(title: "Opening", artist: "Monkey_sequence.19 Remix", filePath: "", discNumber: 2, duration: 231.24),
            Track(title: "駆ける", artist: "RE:NDZ Remix", filePath: "", discNumber: 2, duration: 312.3333333333333),
            Track(title: "戦い", artist: " DEXPISTOLS Remix", filePath: "", discNumber: 2, duration: 274.6933333333333),
            Track(title: "One day", artist: "Shinichi Osawa Remix", filePath: "", discNumber: 2, duration: 301.52),
            Track(title: "悲しみ", artist: "AOKI takamasa Remix", filePath: "", discNumber: 2, duration: 330.2133333333333),
            Track(title: "事実", artist: "Kentaro Takizawa Remix", filePath: "", discNumber: 2, duration: 309.84),
            Track(title: "迷走", artist: "Yoshihiro HANNO Remix", filePath: "", discNumber: 2, duration: 275.93333333333334),
            Track(title: "悲壮", artist: "DJ Mitsu the Beats Remix", filePath: "", discNumber: 2, duration: 247.72),
            Track(title: "小さな魂", artist: "Yukihiro Fukutomi Remix", filePath: "", discNumber: 2, duration: 278.25333333333333),
            Track(title: "明日へ", artist: "FPM EVERLUST Remix", filePath: "", discNumber: 2, duration: 346.16)
        ]
        model.discBgColors = ["1": [0.666529301365011, 0.6784230234176569, 0.7058661919957377], "2": [0.028717025622452805, 0.4588251312495819, 0.6744799077156771]]
        model.discTextColors = ["1": [0.038278054810236495, 0.4476760273602544, 0.6743782796192278], "2": [0.666529301365011, 0.6784230234176569, 0.7058661919957377]]
        let defaults = UserDefaults(suiteName: "BRSPreviewRegression")!
        defaults.removePersistentDomain(forName: "BRSPreviewRegression")
        defaults.set(true, forKey: "useCustomColors")
        defaults.set(true, forKey: "separateDiscColors")
        defaults.set("Right", forKey: "layoutMode")
        defaults.set("Split", forKey: "verticalAlignment")
        defaults.set("Top", forKey: "metadataPosition")
        defaults.set("Above Tracks", forKey: "discLabelPosition")
        defaults.set("Lexend", forKey: "fontFamily")
        defaults.set(42.0, forKey: "titleFontSize")
        defaults.set(20.0, forKey: "subtitleFontSize")
        defaults.set(24.0, forKey: "trackFontSize")
        defaults.set(1.0, forKey: "coverScale")
        model.albumPreferences = AlbumPreferences(defaults: defaults)
        return (model, defaults)
    }

    @MainActor
    func testBlackRockShooterPreviewPhasesUseSavedSectionEntrance() throws {
        let (model, defaults) = blackRockShooterPreviewFixture()
        defer { defaults.removePersistentDomain(forName: "BRSPreviewRegression") }
        let disc1 = model.renderMetadata(for: 1)
        let normal = PreviewTrackChoices(meta: disc1, phase: 0, fallbackToAvailablePhase: true)
        let blank = PreviewTrackChoices(meta: disc1, phase: 1, fallbackToAvailablePhase: true)
        let hidden = PreviewTrackChoices(meta: disc1, phase: 2, fallbackToAvailablePhase: true)
        XCTAssertEqual(normal.entries.map(\.index), Array(0..<24))
        XCTAssertEqual(blank.entries.map(\.index), [24])
        XCTAssertEqual(hidden.entries.map(\.index), [25])
        XCTAssertEqual(hidden.phase, 2)
        XCTAssertEqual(hidden.selected(nil)?.title, "Secret Track · Braveheart (Instrumental)")
        XCTAssertEqual(PreviewChapterChoices(meta: disc1, tracks: hidden).entries.map(\.id), [disc1.chapters[0].id])
        let config = FrameViewConfig(defaults: defaults)
        let blankFrame = FrameView(meta: disc1, coverImage: nil, currentTrackIndex: 24,
            bgColor: .black, scale: 1, config: config)
        XCTAssertEqual(blankFrame.contentOpacity, 0)
        let hiddenFrame = FrameView(meta: disc1, coverImage: nil, currentTrackIndex: 25,
            bgColor: .black, scale: 1, config: config)
        XCTAssertEqual(hiddenFrame.contentOpacity, 1)
        XCTAssertEqual(hiddenFrame.textLayout.page(containing: 25).indices, [25])
        XCTAssertFalse(disc1.isHiddenTrack(at: 25), "Preview must honor explicit entrances without changing automatic hidden-song labels")

        let disc2 = model.renderMetadata(for: 2)
        let nextDisc = PreviewTrackChoices(meta: disc2, phase: 2, fallbackToAvailablePhase: true)
        XCTAssertEqual(nextDisc.availablePhases, [0])
        XCTAssertEqual(nextDisc.phase, 0)
        XCTAssertEqual(nextDisc.entries.count, 10)
        XCTAssertEqual(nextDisc.selected(hidden.selected(nil)?.id)?.index, 0)
        XCTAssertTrue(disc2.tracks.indices.allSatisfy { !disc2.isRevealSection(at: $0) })
        let back = PreviewTrackChoices(meta: disc1, phase: 2, fallbackToAvailablePhase: true)
        XCTAssertEqual(back.selected(nextDisc.selected(nil)?.id)?.index, 25)

        // Also cover deliberate reveal without a physical blank track.
        var inserted = disc1
        inserted.tracks.remove(at: 24)
        inserted.tracks[24].entryTransition?.addedSilence = 30
        XCTAssertEqual(PreviewTrackChoices(meta: inserted, phase: 2).entries.map(\.index), [24])
        XCTAssertEqual(PreviewTrackChoices(meta: inserted, phase: 0).entries.count, 24)

        let cover = NSImage(contentsOf: FileManager.default.temporaryDirectory.appendingPathComponent("brs-preview-cover.png"))
        for (label, meta, index) in [("normal", disc1, 23), ("blank", disc1, 24), ("secret", disc1, 25), ("disc2", disc2, 0)] {
            let frame = FrameView(meta: meta, coverImage: cover, currentTrackIndex: index,
                bgColor: .black, scale: 0.5, config: config).frame(width: 960, height: 540)
            let image = try XCTUnwrap(ImageRenderer(content: frame).cgImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            let output = Self.snapshots.appendingPathComponent("brs-preview-\(label).png")
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output)
            print("BRS preview: \(output.path)")
        }
    }

    func testPreviewChapterChoicesRespectTrackPhaseAndUngroupedTracks() {
        var meta = AlbumMetadata()
        let a = AlbumChapter(title: "Work")
        let b = AlbumChapter(title: "Work") // Same title does not merge identities.
        meta.chapters = [a, b]
        meta.tracks = [Track(title: "I", filePath: "", duration: 1, chapterID: a.id),
                       Track(title: "II", filePath: "", duration: 1, chapterID: a.id),
                       Track(title: "III", filePath: "", duration: 1, chapterID: b.id),
                       Track(title: "Other", filePath: "", duration: 1)]
        let normal = PreviewChapterChoices(meta: meta, tracks: PreviewTrackChoices(meta: meta, phase: 0))
        XCTAssertEqual(normal.entries.map(\.id), [a.id, b.id, nil])
        XCTAssertEqual(normal.entries.map(\.firstTrackID), [meta.tracks[0].id, meta.tracks[2].id, meta.tracks[3].id])
        meta.tracks[1].coverOnlyOverride = true
        let blank = PreviewChapterChoices(meta: meta, tracks: PreviewTrackChoices(meta: meta, phase: 1))
        XCTAssertEqual(blank.entries.map(\.id), [a.id])
        XCTAssertEqual(blank.entries.first?.firstTrackID, meta.tracks[1].id)
        meta.tracks.removeAll()
        XCTAssertTrue(PreviewChapterChoices(meta: meta, tracks: PreviewTrackChoices(meta: meta, phase: 0)).entries.isEmpty)
        XCTAssertEqual(normal.entries.count, 3, "Retained menu snapshot stays usable after reload")
    }

    @MainActor
    func testEmptySpaceFocusTargetOnlyHandlesItsOwnClicks() throws {
        let target = EditingFocusBackground.EmptySpaceView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let field = NSTextField(frame: NSRect(x: 20, y: 20, width: 100, height: 30))
        target.addSubview(field)
        XCTAssertTrue(target.hitTest(NSPoint(x: 30, y: 30)) === field)
        XCTAssertTrue(target.hitTest(NSPoint(x: 200, y: 100)) === target)
        var completed = 0
        target.finishEditing = { completed += 1 }
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 200, y: 100),
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        target.mouseDown(with: click)
        XCTAssertEqual(completed, 1)
        EditingFocusBackground.dismantleNSView(target, coordinator: ())
        target.mouseDown(with: click)
        XCTAssertEqual(completed, 1, "Removed backgrounds cannot mutate focus")
    }

    @MainActor
    func testRenderChapterColorFormRendersAndSurvivesSelectionChanges() async throws {
        let defaults = testDefaults
        let previous = defaults.object(forKey: "useCustomColors")
        let previousDiscColors = defaults.object(forKey: "separateDiscColors")
        defaults.set(true, forKey: "separateDiscColors")
        defer {
            if let previousDiscColors { defaults.set(previousDiscColors, forKey: "separateDiscColors") }
            else { defaults.removeObject(forKey: "separateDiscColors") }
        }
        defaults.set(true, forKey: "useCustomColors")
        defer { if let previous { defaults.set(previous, forKey: "useCustomColors") } else { defaults.removeObject(forKey: "useCustomColors") } }
        let model = AppViewModel(defaults: defaults)
        model.meta.title = "雫・痕 オリジナルサウンドトラック"
        let a = AlbumChapter(title: "雫", backgroundColor: [0.04, 0.12, 0.23], textColor: [0.9, 0.9, 1])
        let b = AlbumChapter(title: "痕")
        model.meta.chapters = [a, b]
        model.meta.separateChapterColors = true
        model.meta.tracks = [Track(title: "第一章", filePath: "", discNumber: 1, duration: 1, chapterID: a.id),
                             Track(title: "第二章", filePath: "", discNumber: 2, duration: 1, chapterID: b.id)]
        model.discBgColors = ["1": [0.1, 0.2, 0.3], "2": [0.3, 0.2, 0.1]]
        model.previewDisc = 1
        let host = NSHostingView(rootView: LayoutSettingsForm(previewTrackID: model.meta.tracks[0].id)
            .environment(model).defaultAppStorage(testDefaults).environment(\.locale, Locale(identifier: "zh-Hans")))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 2200),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: Self.snapshots.appendingPathComponent("mv-render-chapter-colors.png"))
        model.previewDisc = 2
        host.rootView = LayoutSettingsForm(previewTrackID: model.meta.tracks[1].id)
            .environment(model).defaultAppStorage(testDefaults).environment(\.locale, Locale(identifier: "zh-Hans"))
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        model.meta = AlbumMetadata()
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(model.meta.chapters.isEmpty)
    }

    @MainActor
    func testPreviewPickerRetainedBindingSurvivesAlbumReplacement() {
        var meta = AlbumMetadata()
        meta.tracks = (1...4).map { Track(title: "Track \($0)", filePath: "", duration: 1) }
        let original = meta
        var selectedID: UUID? = meta.tracks[3].id
        let selection = Binding<UUID?>(get: { selectedID }, set: { selectedID = $0 })
        let oldChoices = PreviewTrackChoices(meta: meta, phase: 0)
        let oldBinding = oldChoices.binding(to: selection)
        meta.tracks.removeAll()
        let empty = PreviewTrackChoices(meta: meta, phase: 0)
        XCTAssertNil(empty.binding(to: selection).wrappedValue)
        // SwiftUI may query the old menu binding during removal/reconciliation.
        XCTAssertEqual(oldBinding.wrappedValue, original.tracks[3].id)
        meta.tracks = [Track(title: "Replacement", filePath: "", duration: 1)]
        let replacement = PreviewTrackChoices(meta: meta, phase: 0)
        XCTAssertEqual(replacement.selected(selectedID)?.id, meta.tracks[0].id)
        XCTAssertEqual(replacement.selected(selectedID)?.index, 0)
        oldBinding.wrappedValue = original.tracks[2].id
        XCTAssertEqual(replacement.binding(to: selection).wrappedValue, meta.tracks[0].id)
        XCTAssertEqual(oldChoices.entries.map(\.title), original.tracks.map(\.title))
    }

    @MainActor
    func testPreviewDiscFallbackUsesRealStableTracksAndEmptyPhasesAreSafe() {
        let viewModel = AppViewModel(defaults: testDefaults)
        viewModel.meta.tracks = [Track(title: "Actual song", filePath: "", discNumber: 1, duration: 1)]
        viewModel.previewDisc = 9
        let preview = RenderPreviewView(viewModel: viewModel)
        XCTAssertEqual(preview.previewMeta.tracks.map(\.id), viewModel.meta.tracks.map(\.id))
        XCTAssertEqual(preview.previewMeta.tracks.map(\.id), preview.previewMeta.tracks.map(\.id))
        for phase in [1, 2] {
            XCTAssertNil(PreviewTrackChoices(meta: preview.previewMeta, phase: phase).selected(nil))
        }
        viewModel.meta.tracks.removeAll()
        XCTAssertTrue(preview.previewMeta.tracks.isEmpty)
        XCTAssertNil(PreviewTrackChoices(meta: preview.previewMeta, phase: 0).selected(UUID()))
    }

    @MainActor
    func testPreviewViewCanClearReloadAndSwitchDiscWhileHosted() async throws {
        let viewModel = AppViewModel(defaults: testDefaults)
        let original = (1...8).map { Track(title: "Track \($0)", artist: longCredits, filePath: "", discNumber: $0 <= 4 ? 1 : 2, duration: 1) }
        viewModel.meta.tracks = original
        let host = NSHostingView(rootView: RenderPreviewView(viewModel: viewModel).environment(viewModel).defaultAppStorage(testDefaults))
        host.frame = NSRect(x: 0, y: 0, width: 1100, height: 760)
        for disc in [1, 2, 9] {
            viewModel.previewDisc = disc
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            viewModel.meta.tracks.removeAll()
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            viewModel.meta.tracks = [original[0]]
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            viewModel.meta.tracks = original
        }
        XCTAssertEqual(viewModel.meta.tracks.count, 8)
    }
}
