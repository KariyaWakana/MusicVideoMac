import AVFoundation
import XCTest
@testable import Music_Video_Generator

final class AudioImportTests: XCTestCase {
    func testMP4LocalTrackAndDiscTagsAreNotConfusedWithTotals() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MVMP4Tags-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        do {
            let file = try AVAudioFile(forWriting: source, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
            buffer.frameLength = 44100
            buffer.floatChannelData![0].initialize(repeating: 0.1, count: 44100)
            try file.write(from: buffer)
        }
        let output = directory.appendingPathComponent("01.m4a")
        let exporter = try XCTUnwrap(AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetAppleM4A))
        exporter.outputURL = output; exporter.outputFileType = .m4a
        let track = AVMutableMetadataItem(); track.identifier = .iTunesMetadataTrackNumber
        track.value = Data([0, 0, 0, 7, 0, 15, 0, 0]) as NSData
        let disc = AVMutableMetadataItem(); disc.identifier = .iTunesMetadataDiscNumber
        disc.value = Data([0, 0, 0, 2, 0, 3]) as NSData
        exporter.metadata = [track, disc]
        await exporter.export()
        XCTAssertEqual(exporter.status, .completed)
        try FileManager.default.removeItem(at: source)
        let imported = await AudioScanner.scanForAudio(at: directory)
        let first = try XCTUnwrap(imported.tracks.first)
        XCTAssertEqual(first.trackNumber, 7); XCTAssertEqual(first.discNumber, 2)
    }

    private let root = URL(fileURLWithPath: "/tmp/MVCueFixture")
    private func source(_ name: String, duration: Double = 10) -> Track {
        Track(title: name, filePath: root.appendingPathComponent(name).path, duration: duration)
    }
    private func cue(_ text: String, sources: [Track]) -> CueImportResult {
        CueSheetParser.parse(text, at: root.appendingPathComponent("album.cue"), sources: sources)
    }

    func testMultiFileCueEndsEachFileAtItsOwnDuration() {
        let result = cue("""
        TITLE "Album"
        PERFORMER "Ensemble"
        FILE "a.wav" WAVE
          TRACK 01 AUDIO
            TITLE "One"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Two"
            INDEX 01 00:04:00
        FILE "b.wav" WAVE
          TRACK 03 AUDIO
            TITLE "Three"
            INDEX 01 00:00:00
        """, sources: [source("a.wav"), source("b.wav", duration: 7)])
        XCTAssertEqual(result.tracks.map(\.duration), [4, 6, 7])
        XCTAssertEqual(result.tracks.map(\.audioStartTime), [0, 4, 0])
        XCTAssertEqual(result.tracks.map(\.artist), ["Ensemble", "Ensemble", "Ensemble"])
        XCTAssertEqual(Set(result.tracks.map(\.id)).count, 3)
        XCTAssertTrue(result.warnings.isEmpty)
    }

    func testCueWhitespaceCaseAndFrames() {
        let result = cue("file \"a.wav\" WAVE\n track 1 audio\n title \"A\"\n index\t01\t00:00:00\n track 2 audio\n index 01 00:00:30", sources: [source("a.wav")])
        XCTAssertEqual(result.tracks.count, 2)
        XCTAssertEqual(result.tracks.first?.duration ?? 0, 0.4, accuracy: 0.00001)
        XCTAssertEqual(result.tracks.last?.audioStartTime ?? 0, 0.4, accuracy: 0.00001)
    }

    func testMissingIndexRejectsWholeCue() {
        let result = cue("FILE \"a.wav\" WAVE\nTRACK 1 AUDIO\nTITLE \"No index\"", sources: [source("a.wav")])
        XCTAssertTrue(result.tracks.isEmpty); XCTAssertFalse(result.warnings.isEmpty)
    }

    func testInvalidSecondsFramesAndDuplicateStartsRejectCue() {
        for time in ["00:60:00", "00:00:75", "00:00:00"] {
            let result = cue("FILE \"a.wav\" WAVE\nTRACK 1 AUDIO\nINDEX 01 00:00:00\nTRACK 2 AUDIO\nINDEX 01 \(time)", sources: [source("a.wav")])
            XCTAssertTrue(result.tracks.isEmpty, time)
        }
    }

    func testMissingSourceAndOverlappingFileReuseRejectCue() {
        for text in [
            "FILE \"missing.wav\" WAVE\nTRACK 1 AUDIO\nINDEX 01 00:00:00",
            "FILE \"a.wav\" WAVE\nTRACK 1 AUDIO\nINDEX 01 00:00:00\nFILE \"b.wav\" WAVE\nTRACK 2 AUDIO\nINDEX 01 00:00:00\nFILE \"a.wav\" WAVE\nTRACK 3 AUDIO\nINDEX 01 00:01:00"
        ] { XCTAssertTrue(cue(text, sources: [source("a.wav"), source("b.wav")]).tracks.isEmpty) }
    }

    func testCuePreservesLeadingAudioForHiddenPregapVerification() {
        let result = cue("FILE \"a.wav\" WAVE\nTRACK 1 AUDIO\nTITLE \"Main\"\nINDEX 01 00:02:00", sources: [source("a.wav")])
        XCTAssertEqual(result.tracks.map(\.duration), [2, 8])
        XCTAssertEqual(result.tracks.first?.importInfo?.isPregap, true)
        XCTAssertEqual(result.tracks.first?.title, "[blank]")
        XCTAssertFalse(result.tracks.first?.detectedBlank ?? true) // Only PCM verification may hide it.
    }

    func testCueKeepsArtworkAndBandcampProvenance() {
        var track = source("a.wav")
        track.discNumber = 2; track.bandcampURL = URL(string: "https://artist.bandcamp.com/album/source")
        let result = cue("FILE \"a.wav\" WAVE\nTRACK 1 AUDIO\nTITLE \"Movement\"\nINDEX 01 00:00:00", sources: [track])
        XCTAssertEqual(result.tracks.first?.discNumber, 2)
        XCTAssertEqual(result.tracks.first?.bandcampURL, track.bandcampURL)
        XCTAssertEqual(result.tracks.first?.importInfo?.origins["title"], .cueSheet)
    }

    func testLegacyCueEncodingAndReferences() throws {
        let text = "FILE \"音源.wav\" WAVE\nTRACK 1 AUDIO\nINDEX 01 00:00:00"
        let bytes = try XCTUnwrap(text.data(using: .shiftJIS))
        XCTAssertEqual(CueSheetParser.decode(bytes), text)
        XCTAssertEqual(CueSheetParser.referencedFiles(text, directory: root).first?.lastPathComponent, "音源.wav")
        XCTAssertTrue(CueSheetParser.referencedFiles("FILE \"../outside.wav\" WAVE", directory: root).isEmpty)
    }

    func testSecondVirtualSplitKeepsAbsoluteAudioOffsetAndContext() {
        var track = source("a.wav", duration: 10)
        track.audioStartTime = 30; track.chapterID = UUID(); track.discNumber = 2
        track.entryTransition = TrackEntryTransition(style: .fadeThroughBlank, addedSilence: 3)
        track.bandcampURL = URL(string: "https://a.bandcamp.com/album/a")
        let result = AudioScanner.parseVirtualTracks(from: "00:00 A\n00:04 B", originalTrack: track)
        XCTAssertEqual(result.map(\.audioStartTime), [30, 34]); XCTAssertEqual(result.map(\.duration), [4, 6])
        XCTAssertEqual(result.map(\.chapterID), [track.chapterID, track.chapterID])
        XCTAssertEqual(result.first?.entryTransition, track.entryTransition); XCTAssertNil(result.last?.entryTransition)
        XCTAssertEqual(result.last?.bandcampURL, track.bandcampURL)
    }

    func testVirtualSplitRejectsDuplicatesOutOfRangeAndMissingOpening() {
        let track = source("a.wav")
        for text in ["00:01 A", "00:00 A\n00:00 B", "00:00 A\n00:10 B", "00:00 A\n00:75 B"] {
            XCTAssertTrue(AudioScanner.parseVirtualTracks(from: text, originalTrack: track).isEmpty, text)
        }
    }

    func testNaturalOrderDiscAndLocalTrackNumber() {
        var tracks = [source("10.wav"), source("2.wav"), source("1.wav")]
        XCTAssertEqual(AudioImportMerger.ordered(tracks).map(\.title), ["1.wav", "2.wav", "10.wav"])
        tracks[0].trackNumber = 1; tracks[1].trackNumber = 3; tracks[2].trackNumber = 2
        XCTAssertEqual(AudioImportMerger.ordered(tracks).map(\.title), ["10.wav", "1.wav", "2.wav"])
        tracks[0].discNumber = 2
        XCTAssertEqual(AudioImportMerger.ordered(tracks).last?.discNumber, 2)
        XCTAssertEqual(AudioImportMerger.positiveNumber("12/15"), 12)
        XCTAssertNil(AudioImportMerger.positiveNumber("0"))
        XCTAssertEqual(AudioImportMerger.mp4Number(Data([0, 0, 0, 3, 0, 12])), 3)
        XCTAssertEqual(AudioImportMerger.mp4Number(Data([0, 0, 1, 44, 1, 255, 0, 0])), 300)
        XCTAssertNil(AudioImportMerger.mp4Number(Data([0, 0, 0, 0, 0, 12])))
        XCTAssertNil(AudioImportMerger.mp4Number(Data([0, 0, 1])))
        XCTAssertNil(AudioImportMerger.mp4Number(Data([1, 0, 0, 3, 0, 12])))
    }

    func testMetadataConsensusIndependentOfCompletionOrder() {
        var tracks = [source("1.wav"), source("2.wav"), source("3.wav")]
        for index in tracks.indices {
            tracks[index].importInfo = TrackImportInfo(origins: ["album.title": .localTag], albumFields: ["title": index == 1 ? "Other" : "Album"])
        }
        for order in [tracks, Array(tracks.reversed()), [tracks[1], tracks[0], tracks[2]]] {
            let summary = AudioImportMerger.summarize(AudioImportMerger.ordered(order))
            XCTAssertEqual(summary.fields["title"], "Album"); XCTAssertEqual(summary.origins["title"], .localTag)
            XCTAssertEqual(summary.warnings.count, 1)
        }
    }

    func testConsensusTiesChooseFirstStableTrackAndArtistsUseVerifiedTags() {
        var a = source("1.wav"), b = source("2.wav")
        a.artist = "A"; b.artist = "B"
        a.importInfo = TrackImportInfo(origins: ["artist": .localTag], albumFields: ["title": "First"])
        b.importInfo = TrackImportInfo(origins: ["artist": .localTag], albumFields: ["title": "Second"])
        let summary = AudioImportMerger.summarize(AudioImportMerger.ordered([b, a]))
        XCTAssertEqual(summary.fields["title"], "First"); XCTAssertEqual(summary.fields["artist"], "Various Artists")
        b.importInfo?.origins["artist"] = .filenameInference
        XCTAssertEqual(AudioImportMerger.summarize([a, b]).fields["artist"], "A")
    }

    func testArtistFallbackDoesNotInventVariousArtistsIndividualCredit() {
        var meta = AlbumMetadata(); meta.artist = "Ensemble"
        let track = source("1.wav")
        XCTAssertEqual(meta.effectiveArtist(for: track), "Ensemble")
        XCTAssertEqual(meta.visibleTrackArtist(for: track, compilation: false), "")
        XCTAssertEqual(meta.visibleTrackArtist(for: track, compilation: true), "Ensemble")
        meta.artist = "Various Artists"
        XCTAssertEqual(meta.effectiveArtist(for: track), "")
    }

    func testFilenameInferencePreservesAllTitleParts() {
        let result = AudioScanner.cleanTrackTitle("01 Artist - Symphony - I. Allegro")
        XCTAssertEqual(result.artist, "Artist"); XCTAssertEqual(result.title, "Symphony - I. Allegro")
    }

    private func writeAudio(_ url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
        buffer.frameLength = 44100
        for channel in 0..<2 { for sample in 0..<44100 { buffer.floatChannelData![channel][sample] = 0.1 } }
        try file.write(from: buffer)
    }

    func testScanUsesAllCuesAndPreservesUnclaimedAudio() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MVImportTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["1.wav", "2.wav", "3.wav"] { try writeAudio(folder.appendingPathComponent(name)) }
        for number in [1, 2] {
            let text = "FILE \"\(number).wav\" WAVE\nTRACK 1 AUDIO\nTITLE \"Part \(number)\"\nINDEX 01 00:00:00\nTRACK 2 AUDIO\nTITLE \"End \(number)\"\nINDEX 01 00:00:30"
            try text.write(to: folder.appendingPathComponent("\(number).cue"), atomically: true, encoding: .utf8)
        }
        let scan = await AudioScanner.scanForAudio(at: folder)
        XCTAssertEqual(scan.tracks.map(\.title), ["Part 1", "End 1", "Part 2", "End 2", "3"])
        XCTAssertEqual(scan.tracks.reduce(0) { $0 + $1.duration }, 3, accuracy: 0.001)
    }

    func testInvalidCueFallsBackToWholeAudioWithWarning() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MVImportTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try writeAudio(folder.appendingPathComponent("audio.wav"))
        try "FILE \"audio.wav\" WAVE\nTRACK 1 AUDIO".write(to: folder.appendingPathComponent("invalid.cue"), atomically: true, encoding: .utf8)
        let scan = await AudioScanner.scanForAudio(at: folder)
        XCTAssertEqual(scan.tracks.count, 1); XCTAssertEqual(scan.tracks.first?.duration ?? 0, 1, accuracy: 0.001)
        XCTAssertFalse(AudioImportMerger.summarize(scan.tracks).warnings.isEmpty)
    }

    func testNormalFilesystemIsNotAnAudioCD() throws {
        XCTAssertFalse(OpticalMedia.isAudioCD(FileManager.default.temporaryDirectory))
        XCTAssertFalse(OpticalMedia.isAudioCD(URL(fileURLWithPath: "/Volumes/NotARealAudioCD")))
    }

    private func ripFixture() throws -> (URL, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MVRipTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let source = directory.appendingPathComponent("source.wav")
        try writeAudio(source)
        return (directory, source)
    }

    func testRipVerifiesRealAudioAndSavesReportWithoutChangingSource() async throws {
        let (directory, source) = try ripFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let before = try Data(contentsOf: source)
        let report = await CDRipService.copy(files: [source], to: directory, progress: { _, _ in })
        XCTAssertTrue(report.isComplete, report.message)
        let folder = try XCTUnwrap(report.directoryURL)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("source.wav")), before)
        XCTAssertEqual(try Data(contentsOf: source), before)
        let saved = try JSONDecoder().decode(CDRipReport.self, from: Data(contentsOf: folder.appendingPathComponent(".mv_rip_report.json")))
        XCTAssertTrue(saved.isComplete)
    }

    func testPartialRipRetainsOnlyVerifiedTracksAndRecordsFailure() async throws {
        let (directory, source) = try ripFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let broken = directory.appendingPathComponent("broken.wav")
        try Data("invalid audio".utf8).write(to: broken)
        let report = await CDRipService.copy(files: [source, broken], to: directory, progress: { _, _ in })
        XCTAssertEqual(report.status, .partial); XCTAssertFalse(report.isComplete)
        XCTAssertEqual(report.completedFiles, ["source.wav"]); XCTAssertEqual(report.failures.first?.filename, "broken.wav")
        let folder = try XCTUnwrap(report.directoryURL)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertTrue(files.contains("source.wav")); XCTAssertFalse(files.contains("broken.wav"))
        XCTAssertFalse(files.contains(where: { $0.hasSuffix(".partial") }))
    }

    func testCancelledRipRetainsEarlierSuccessfulTracksAndRemovesPartialFile() async throws {
        let (directory, source) = try ripFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let next = directory.appendingPathComponent("next.wav")
        try writeAudio(next)
        let report = await CDRipService.copy(files: [source, next], to: directory, progress: { _, _ in }, copier: { input, output, progress in
            if input == next {
                try Data("incomplete".utf8).write(to: output)
                throw CancellationError()
            }
            try await CDRipService.copyVerified(from: input, to: output, progress: progress)
        })
        XCTAssertEqual(report.status, .cancelled); XCTAssertEqual(report.completedFiles, ["source.wav"])
        let folder = try XCTUnwrap(report.directoryURL)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertFalse(files.contains(where: { $0.hasSuffix(".partial") })); XCTAssertFalse(files.contains("next.wav"))
    }

    func testCancelledBeforeRipCreatesNoOutputDirectory() async throws {
        let (directory, source) = try ripFixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return await CDRipService.copy(files: [source], to: directory, progress: { _, _ in })
        }
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result.status, .cancelled); XCTAssertNil(result.directoryURL)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["source.wav"])
    }
}
