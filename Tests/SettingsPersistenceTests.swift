import Foundation
import XCTest
@testable import Music_Video_Generator

final class SettingsPersistenceTests: XCTestCase {
    func testTypedPreferencesKeepLegacyVocabularyAndRoundTrip() throws {
        var value = AlbumPreferences()
        value.appearance.layout = .right
        value.appearance.verticalAlignment = .split
        value.appearance.trackNumbers = .roman
        value.appearance.customFontName = "日本語 Font"
        value.appearance.background = .init(red: 0.1, green: 0.4, blue: 0.8)
        value.export.resolution = .ultraHD
        value.export.frameRate = 60
        value.export.audioQuality = .lossless
        value.export.container = .mov
        XCTAssertEqual(Set(value.storageValues.keys), Set(AlbumPreferences.keys))
        XCTAssertEqual(value.storageValues["layoutMode"] as? String, "Right")
        XCTAssertEqual(value.storageValues["trackNumberStyle"] as? Int, 3)
        XCTAssertEqual(value.storageValues["audioQuality"] as? String, "Lossless")
        XCTAssertEqual(AlbumPreferences(values: value.storageValues), value)
        XCTAssertEqual(try JSONDecoder().decode(AlbumPreferences.self, from: JSONEncoder().encode(value)), value)
    }

    func testLegacyPreferenceNormalizationDoesNotRewriteSource() {
        let name = "MVTypedPreferences-\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("unknown", forKey: "layoutMode")
        defaults.set(-1, forKey: "coverScale")
        defaults.set(Double.nan, forKey: "titleFontSize")
        defaults.set(2, forKey: "customBgColorR")
        defaults.set(121, forKey: "videoFramerate")
        defaults.set(9, forKey: "trackNumberStyle")
        let before = defaults.dictionaryRepresentation()
        let value = AlbumPreferences(defaults: defaults)
        XCTAssertEqual(value, .factory)
        XCTAssertEqual(FrameViewConfig(defaults: defaults), FrameViewConfig(appearance: value.appearance))
        XCTAssertEqual(defaults.dictionaryRepresentation() as NSDictionary, before as NSDictionary)
    }

    func testLegacySplitPreferenceHasOneDeterministicMigration() {
        let value = AlbumPreferences(values: ["metadataPosition": "Split", "verticalAlignment": "Bottom"])
        XCTAssertEqual(value.appearance.metadataPosition, .top)
        XCTAssertEqual(value.appearance.verticalAlignment, .split)
        XCTAssertEqual(AlbumPreferences(values: value.storageValues), value)
    }

    func testExplicitlyClearedArtistSurvivesReloadWithoutLosingImportIdentity() throws {
        try temporaryAlbum { directory in
            let source = Track(title: "Local", artist: "Tagged artist", filePath: directory.appendingPathComponent("01.wav").path,
                duration: 10, bandcampURL: URL(string: "https://example.bandcamp.com/album/example"), trackNumber: 7,
                importInfo: TrackImportInfo(origins: ["artist": .localTag], warnings: ["Preserve warning"]))
            let oldEdit = AlbumSettingsData.TrackEdit(filename: "01.wav", relativePath: "01.wav")
            let legacy = AlbumTrackRestorer.restore([oldEdit], scanned: [source], directory: directory, chapters: [])
            XCTAssertEqual(legacy.tracks.first?.artist, "Tagged artist", "Absent legacy fields still inherit local tags")
            let edit = AlbumSettingsData.TrackEdit(filename: "01.wav", title: "Edited", relativePath: "01.wav", artistCleared: true)
            var settings = AlbumSettingsData(); settings.trackEdits = [edit]
            let repository = AlbumSettingsRepository()
            _ = try repository.save(settings, coverPNG: nil, to: directory)
            let loaded = try XCTUnwrap(repository.load(from: directory))
            let restored = AlbumTrackRestorer.restore(try XCTUnwrap(loaded.settings.trackEdits), scanned: [source], directory: directory, chapters: [])
            let track = try XCTUnwrap(restored.tracks.first)
            XCTAssertNil(track.artist); XCTAssertEqual(track.title, "Edited")
            XCTAssertEqual(track.trackNumber, 7); XCTAssertEqual(track.bandcampURL, source.bandcampURL)
            XCTAssertEqual(track.importInfo?.warnings, ["Preserve warning"])
            XCTAssertEqual(track.importInfo?.origins["artist"], .savedConfiguration)
            XCTAssertEqual(track.importInfo?.origins["title"], .savedConfiguration)
        }
    }

    private func temporaryAlbum(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MVSettingsTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    func testRelativePathsDistinguishSameNamedFilesAndSurviveAlbumMove() throws {
        try temporaryAlbum { directory in
            let scanned = [
                Track(title: "one", filePath: directory.appendingPathComponent("Disc 1/01.flac").path, discNumber: 1, duration: 10),
                Track(title: "two", filePath: directory.appendingPathComponent("Disc 2/01.flac").path, discNumber: 2, duration: 20)
            ]
            let edits = try scanned.map { track in
                AlbumSettingsData.TrackEdit(filename: "01.flac", title: "edited \(track.title)", duration: track.duration,
                    relativePath: try AlbumSourcePath.relativePath(for: track.filePath, in: directory))
            }
            let result = AlbumTrackRestorer.restore(edits.reversed(), scanned: scanned, directory: directory, chapters: [])
            XCTAssertTrue(result.warnings.isEmpty)
            XCTAssertEqual(result.tracks.map(\.filePath), scanned.reversed().map(\.filePath))
            XCTAssertEqual(result.tracks.map(\.title), ["edited two", "edited one"])
            let movedRoot = directory.appendingPathComponent("moved")
            let moved = try scanned.map { track in
                Track(title: track.title, filePath: movedRoot.appendingPathComponent(try AlbumSourcePath.relativePath(for: track.filePath, in: directory)).path,
                    discNumber: track.discNumber, duration: track.duration)
            }
            let movedResult = AlbumTrackRestorer.restore(edits, scanned: moved, directory: movedRoot, chapters: [])
            XCTAssertEqual(movedResult.tracks.map(\.title), ["edited one", "edited two"])
        }
    }

    func testLegacyAmbiguityKeepsOriginalsInsteadOfDuplicatingAudio() throws {
        try temporaryAlbum { directory in
            let tracks = ["a", "b"].map { Track(title: $0, filePath: directory.appendingPathComponent("\($0)/01.wav").path, duration: 10) }
            let result = AlbumTrackRestorer.restore([.init(filename: "01.wav", title: "wrong")], scanned: tracks, directory: directory, chapters: [])
            XCTAssertEqual(result.tracks, tracks)
            XCTAssertEqual(result.warnings.count, 1)
        }
    }

    func testLegacyDiscHintOnlyResolvesUniqueSource() throws {
        try temporaryAlbum { directory in
            let tracks = [1, 2].map { (disc: Int) in
                Track(title: "Disc \(disc)", filePath: directory.appendingPathComponent("Disc \(disc)/01.wav").path, discNumber: disc, duration: 10)
            }
            let result = AlbumTrackRestorer.restore([.init(filename: "01.wav", title: "Second", discNumber: 2)], scanned: tracks, directory: directory, chapters: [])
            XCTAssertTrue(result.warnings.isEmpty)
            XCTAssertEqual(result.tracks.count, 2)
            XCTAssertEqual(result.tracks[0].filePath, tracks[1].filePath)
            XCTAssertEqual(result.tracks[0].title, "Second")
        }
    }

    func testVirtualSlicesShareSourceWithoutAppendingOriginal() throws {
        try temporaryAlbum { directory in
            let chapter = AlbumChapter(title: "Work")
            let source = Track(title: "full", filePath: directory.appendingPathComponent("mix.wav").path, duration: 120)
            let edits: [AlbumSettingsData.TrackEdit] = [
                .init(filename: "mix.wav", title: "First", audioStartTime: 0, duration: 30, chapterID: chapter.id, relativePath: "mix.wav"),
                .init(filename: "mix.wav", title: "Second", audioStartTime: 30, duration: 90, coverOnlyOverride: true, relativePath: "mix.wav")
            ]
            let result = AlbumTrackRestorer.restore(edits, scanned: [source], directory: directory, chapters: [chapter])
            XCTAssertTrue(result.warnings.isEmpty)
            XCTAssertEqual(result.tracks.count, 2)
            XCTAssertEqual(result.tracks.map(\.audioStartTime), [0, 30])
            XCTAssertEqual(result.tracks.map(\.duration), [30, 90])
            XCTAssertEqual(result.tracks[0].chapterID, chapter.id)
            XCTAssertTrue(result.tracks[1].isCoverOnly)
            XCTAssertEqual(Set(result.tracks.map(\.id)).count, 2)
        }
    }

    func testCueRangesRestoreReorderingAndRetainUneditedRange() throws {
        try temporaryAlbum { directory in
            let path = directory.appendingPathComponent("disc.wav").path
            let tracks = [Track(title: "first", filePath: path, duration: 10),
                          Track(title: "second", filePath: path, audioStartTime: 10, duration: 20),
                          Track(title: "last", filePath: path, audioStartTime: 30, duration: 10)]
            let result = AlbumTrackRestorer.restore([
                .init(filename: "disc.wav", audioStartTime: 10, duration: 20),
                .init(filename: "disc.wav", audioStartTime: 0, duration: 10)
            ], scanned: tracks, directory: directory, chapters: [])
            XCTAssertTrue(result.warnings.isEmpty)
            XCTAssertEqual(result.tracks.map(\.title), ["second", "first", "last"])
        }
    }

    func testMissingV2PathDoesNotFallBackToAnotherSameNamedFile() throws {
        try temporaryAlbum { directory in
            let source = Track(title: "keep", filePath: directory.appendingPathComponent("new/01.wav").path, duration: 10)
            let result = AlbumTrackRestorer.restore([.init(filename: "01.wav", title: "bad", relativePath: "old/01.wav")], scanned: [source], directory: directory, chapters: [])
            XCTAssertEqual(result.tracks, [source])
            XCTAssertFalse(result.warnings.isEmpty)
        }
    }

    func testOutOfBoundsAndDuplicateRangesCannotCreateExtraAudio() throws {
        try temporaryAlbum { directory in
            let source = Track(title: "source", filePath: directory.appendingPathComponent("01.wav").path, duration: 10)
            let result = AlbumTrackRestorer.restore([
                .init(filename: "01.wav", audioStartTime: 9, duration: 10),
                .init(filename: "01.wav", audioStartTime: 0, duration: 10),
                .init(filename: "01.wav", audioStartTime: 0, duration: 10)
            ], scanned: [source], directory: directory, chapters: [])
            XCTAssertEqual(result.tracks.count, 1)
            XCTAssertEqual(result.tracks[0].duration, 10)
            XCTAssertEqual(result.warnings.count, 2)
        }
    }

    func testValidationRejectsUnsafeValuesWithoutDiscardingOtherSettings() throws {
        var settings = AlbumSettingsData()
        settings.metaTitle = "Preserved"
        settings.discBgColors = ["1": [0.2], "2": [0.1, 0.2, 0.3], "3": [0, 0, 2]]
        settings.bgR = -1; settings.coverScale = 100; settings.titleFontSize = 64
        let chapter = AlbumChapter(title: "Work", backgroundColor: [0.5])
        settings.chapters = [chapter, chapter]
        settings.trackEdits = [.init(filename: "x", audioStartTime: -1), .init(filename: "ok", duration: 1, chapterID: UUID())]
        let result = try AlbumSettingsValidator.validate(settings)
        XCTAssertEqual(result.settings.metaTitle, "Preserved")
        XCTAssertEqual(result.settings.discBgColors, ["2": [0.1, 0.2, 0.3]])
        XCTAssertNil(result.settings.bgR); XCTAssertNil(result.settings.coverScale)
        XCTAssertEqual(result.settings.titleFontSize, 64)
        XCTAssertEqual(result.settings.chapters?.count, 1)
        XCTAssertNil(result.settings.chapters?.first?.backgroundColor)
        XCTAssertEqual(result.settings.trackEdits?.count, 1)
        XCTAssertNil(result.settings.trackEdits?.first?.chapterID)
        XCTAssertFalse(result.warnings.isEmpty)
    }

    func testUnsafePathsAndFutureVersionsAreRejected() throws {
        for path in ["../outside", "/absolute", "a/../b", "a//b", "a\\b", ""] {
            XCTAssertFalse(AlbumSourcePath.isSafe(path))
        }
        var settings = AlbumSettingsData(); settings.coverFilename = "../outside.png"
        XCTAssertThrowsError(try AlbumSettingsValidator.validate(settings))
        settings.coverFilename = nil; settings.schemaVersion = 99
        XCTAssertThrowsError(try AlbumSettingsValidator.validate(settings))
    }

    func testLegacyMigrationBacksUpJSONAndPreservesCoverPNG() throws {
        try temporaryAlbum { directory in
            let oldJSON = Data("{\"metaTitle\":\"Old\"}".utf8)
            let oldCover = Data("old cover".utf8), newCover = Data("new cover".utf8)
            try oldJSON.write(to: directory.appendingPathComponent(".mv_settings.json"))
            try oldCover.write(to: directory.appendingPathComponent("cover.png"))
            var settings = AlbumSettingsData(); settings.metaTitle = "New"
            let repository = AlbumSettingsRepository()
            let saved = try repository.save(settings, coverPNG: newCover, to: directory)
            XCTAssertEqual(saved.settings.schemaVersion, 2)
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(".mv_settings.pre-v2.json")), oldJSON)
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("cover.png")), oldCover)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(saved.coverURL)), newCover)
            let reloaded = try XCTUnwrap(repository.load(from: directory))
            XCTAssertEqual(reloaded.settings.metaTitle, "New")
            XCTAssertEqual(reloaded.coverURL, saved.coverURL)
        }
    }

    func testUnchangedCoverIsReusedAcrossSaves() throws {
        try temporaryAlbum { directory in
            let repository = AlbumSettingsRepository()
            let first = try repository.save(AlbumSettingsData(), coverPNG: Data([1, 2, 3]), to: directory)
            let second = try repository.save(AlbumSettingsData(), coverPNG: Data([1, 2, 3]), to: directory)
            XCTAssertEqual(first.coverURL, second.coverURL)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".mv_cover-") }.count, 1)
        }
    }

    func testFailedJSONCommitKeepsOldJSONAndCover() throws {
        try temporaryAlbum { directory in
            let repository = AlbumSettingsRepository()
            let original = try repository.save(AlbumSettingsData(), coverPNG: Data([1]), to: directory)
            let originalJSON = try Data(contentsOf: directory.appendingPathComponent(".mv_settings.json"))
            let failing = AlbumSettingsRepository(write: { data, url in
                if url.lastPathComponent == ".mv_settings.json" { throw CocoaError(.fileWriteNoPermission) }
                try data.write(to: url, options: .atomic)
            })
            XCTAssertThrowsError(try failing.save(AlbumSettingsData(), coverPNG: Data([2]), to: directory))
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(".mv_settings.json")), originalJSON)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(original.coverURL)), Data([1]))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".mv_cover-") }.count, 1)
        }
    }

    func testFailedCoverWriteDoesNotCommitJSON() throws {
        try temporaryAlbum { directory in
            let failing = AlbumSettingsRepository(write: { data, url in
                // A failed write may leave an incomplete new asset, but never a committed manifest.
                try data.prefix(1).write(to: url)
                throw CocoaError(.fileWriteNoPermission)
            })
            XCTAssertThrowsError(try failing.save(AlbumSettingsData(), coverPNG: Data([2]), to: directory))
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(".mv_settings.json").path))
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        }
    }

    func testMalformedOrFutureSettingsCannotBeOverwrittenBySave() throws {
        try temporaryAlbum { directory in
            let url = directory.appendingPathComponent(".mv_settings.json")
            for original in [Data("not JSON".utf8), Data("{\"schemaVersion\":99}".utf8)] {
                try original.write(to: url)
                XCTAssertThrowsError(try AlbumSettingsRepository().save(AlbumSettingsData(), coverPNG: nil, to: directory))
                XCTAssertEqual(try Data(contentsOf: url), original)
            }
        }
    }
}
