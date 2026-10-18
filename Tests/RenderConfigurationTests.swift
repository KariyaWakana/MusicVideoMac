import XCTest
import AVFoundation
@testable import Music_Video_Generator

final class RenderConfigurationTests: XCTestCase {
    func testBothEnginesMaterializeMultipleDiscGapsWithoutChanging24BitPCM() async throws {
        try await originalPCMGapFixture(discGap: 3)
    }

    func testBothEnginesMaterializeFractionalChapterGapWithoutChanging24BitPCM() async throws {
        try await originalPCMGapFixture(discGap: nil)
    }

    func testBothEnginesKeepZeroDiscGapSampleContiguous() async throws {
        try await originalPCMGapFixture(discGap: 0)
    }

    func testBothEnginesMaterialize44kHzMono16BitPCM() async throws {
        try await originalPCMGapFixture(discGap: 3, rate: 44_100, channels: 1, bits: 16, bigEndian: false)
    }

    func testBothEnginesMaterializeDiscGapsWithoutChanging16BitALAC() async throws {
        try await originalPCMGapFixture(discGap: 3, rate: 44_100, channels: 2, bits: 16, alac: true)
    }

    func testBothEnginesMaterializeFractionalGapsWithoutChanging24BitALAC() async throws {
        try await originalPCMGapFixture(discGap: nil, rate: 48_000, channels: 1, bits: 24, alac: true)
    }

    func testBothEnginesMaterializeFractionalGapsWithoutChanging44kHzALAC() async throws {
        try await originalPCMGapFixture(discGap: nil, rate: 44_100, channels: 2, bits: 16, alac: true)
    }

    func testBothEnginesPreservePacketAlignedALACCutsWithDiscGaps() async throws {
        try await originalPCMGapFixture(discGap: 3, rate: 44_100, channels: 2, bits: 16, alac: true, wholeALACSources: false)
    }

    func testOriginalAACGapFailsWithoutReplacingExistingOutput() async throws {
        try await unsupportedGapPreservesOutput(alac: false)
    }

    func testALACPartialPacketCutWithAddedSilenceFailsWithoutReplacingExistingOutput() async throws {
        try await unsupportedGapPreservesOutput(alac: true)
    }

    private func unsupportedGapPreservesOutput(alac: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MVCompressedGap-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.m4a")
        do {
            let settings: [String: Any] = alac ? [AVFormatIDKey: kAudioFormatAppleLossless,
                AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 16] : [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
            let file = try AVAudioFile(forWriting: source, settings: settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48_000))
            buffer.frameLength = buffer.frameCapacity
            for channel in 0..<2 { buffer.floatChannelData![channel].initialize(repeating: 0.2, count: 48_000) }
            try file.write(from: buffer)
        }
        for segmented in [true, false] {
            let suite = "MVCompressedGap-\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(true, forKey: "useConstantFrameRate"); defaults.set(segmented, forKey: "useSegmentAssembly")
            defaults.set("Lossless", forKey: "audioQuality"); defaults.set(0.25, forKey: "discTransitionDuration")
            let configuration = RenderConfiguration(defaults: defaults, resolution: "480p")
            var meta = AlbumMetadata()
            meta.tracks = [Track(title: "A", filePath: source.path, discNumber: 1, duration: 0.4),
                           Track(title: "B", filePath: source.path, discNumber: 2, duration: 0.4)]
            let output = directory.appendingPathComponent("\(segmented).mov")
            let previous = Data("existing video".utf8); try previous.write(to: output)
            let destination = try VideoExportDestination(url: output, sourceURLs: [source])
            let result: Result<Void, Error> = await withCheckedContinuation { continuation in
                NativeVideoAssembler.assembleResult(meta: meta, coverImage: nil, configuration: configuration,
                    destination: destination, progress: { _, _ in }, completion: { continuation.resume(returning: $0) })
            }
            guard case .failure(let error) = result, let error = error as? AudioMuxError else {
                XCTFail("Unsafe compressed gap was exported: \(result)"); continue
            }
            if alac { guard case .originalALACCutNotSupported = error else { return XCTFail("Unexpected error: \(error)") } }
            else { guard case .originalAudioGapNotSupported = error else { return XCTFail("Unexpected error: \(error)") } }
            XCTAssertEqual(try Data(contentsOf: output), previous)
            // No-gap compressed passthrough remains allowed by the materializer.
            let asset = AVURLAsset(url: source)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            let composition = AVMutableComposition()
            let audio = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
            try audio.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(seconds: 0.4, preferredTimescale: 600000)), of: try XCTUnwrap(tracks.first), at: .zero)
            try await OriginalAudioGapMaterializer.fillGaps(in: audio, temporaryDirectory: directory)
            XCTAssertFalse(audio.segments.contains(where: \.isEmpty))
        }
    }

    func testMixedPCMFormatsWithAddedSilenceAreRejectedWithoutChangingTimeline() async throws {
        try await mixedFormatsAreRejected(alac: false)
    }

    func testMixedALACBitDepthsWithAddedSilenceAreRejectedWithoutChangingTimeline() async throws {
        try await mixedFormatsAreRejected(alac: true)
    }

    private func mixedFormatsAreRejected(alac: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MVMixedPCM-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let composition = AVMutableComposition()
        let audio = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        for (index, bits) in [16, 24].enumerated() {
            let source = directory.appendingPathComponent("\(bits).\(alac ? "m4a" : "wav")")
            do {
                let settings: [String: Any] = alac ? [AVFormatIDKey: kAudioFormatAppleLossless,
                    AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitDepthHintKey: bits] : [AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: bits,
                    AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
                let file = try AVAudioFile(forWriting: source, settings: settings)
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100))
                buffer.frameLength = buffer.frameCapacity
                buffer.floatChannelData![0].initialize(repeating: 0, count: 44_100)
                try file.write(from: buffer)
            }
            let asset = AVURLAsset(url: source)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            try audio.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(seconds: 1, preferredTimescale: 44100)),
                of: try XCTUnwrap(tracks.first), at: CMTime(seconds: Double(index * 2), preferredTimescale: 44100))
        }
        let ranges = audio.segments.map { $0.timeMapping.target }
        do {
            try await OriginalAudioGapMaterializer.fillGaps(in: audio, temporaryDirectory: directory)
            XCTFail("Mixed formats should require an explicit conversion decision")
        } catch AudioMuxError.originalAudioGapNotSupported { }
        XCTAssertEqual(audio.segments.map { $0.timeMapping.target }, ranges)
        XCTAssertTrue(audio.segments.contains(where: \.isEmpty))
    }

    private func originalPCMGapFixture(discGap: Double?, rate: Double = 48_000, channels: Int = 2,
                                       bits: Int = 24, bigEndian: Bool = true, alac: Bool = false, wholeALACSources: Bool = true) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MVPCMGap-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent(alac ? "source.m4a" : bigEndian ? "source.aiff" : "source.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels)))
        do {
            let settings: [String: Any] = alac ? [AVFormatIDKey: kAudioFormatAppleLossless,
                AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVEncoderBitDepthHintKey: bits] : [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: bits,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: bigEndian]
            let file = try AVAudioFile(forWriting: source, settings: settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(2 * rate)))
            buffer.frameLength = buffer.frameCapacity
            for channel in 0..<channels { for frame in 0..<Int(buffer.frameLength) {
                buffer.floatChannelData![channel][frame] = Float(sin(Double(frame) * Double(440 + channel * 137) * 2 * .pi / rate) * 0.2)
            } }
            try file.write(from: buffer)
        }
        let original = try readPhysicalPCM(source)
        let lengths = alac && !wholeALACSources ? [16_384, 20_480, 24_576] : [15_216, 20_112, 25_104]
        let offsets = alac && !wholeALACSources ? [0, 24_576, 61_440] : [0, 24_000, 60_000]
        var sources = Array(repeating: source, count: lengths.count)
        if alac && wholeALACSources {
            // Separate whole files exercise their partial final packets too.
            for index in lengths.indices {
                sources[index] = directory.appendingPathComponent("track-\(index).m4a")
                let file = try AVAudioFile(forWriting: sources[index], settings: [AVFormatIDKey: kAudioFormatAppleLossless,
                    AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVEncoderBitDepthHintKey: bits])
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(lengths[index])))
                buffer.frameLength = buffer.frameCapacity
                for channel in 0..<channels { for frame in 0..<lengths[index] {
                    buffer.floatChannelData![channel][frame] = original[(offsets[index] + frame) * channels + channel]
                } }
                try file.write(from: buffer)
            }
        }
        for segmented in [true, false] {
            let suite = "MVPCMGap-\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(60, forKey: "videoFramerate")
            defaults.set(true, forKey: "useConstantFrameRate")
            defaults.set(segmented, forKey: "useSegmentAssembly")
            defaults.set("Lossless", forKey: "audioQuality")
            defaults.set(discGap ?? 0, forKey: "discTransitionDuration")
            defaults.set(0, forKey: "videoDitherIntensity")
            let configuration = RenderConfiguration(defaults: defaults, resolution: "480p")
            var meta = AlbumMetadata(); meta.title = "Physical silence regression"
            if discGap == nil { meta.chapters = (0..<3).map { AlbumChapter(title: "Work \($0)") } }
            meta.tracks = lengths.indices.map { index in
                Track(title: "Track \(index)", filePath: sources[index].path,
                      discNumber: discGap == nil ? 1 : index + 1,
                      audioStartTime: alac && wholeALACSources ? 0 : Double(offsets[index]) / rate, duration: Double(lengths[index]) / rate,
                      chapterID: discGap == nil ? meta.chapters[index].id : nil,
                      entryTransition: discGap == nil && index > 0 ? TrackEntryTransition(addedSilence: alac && index == 2 ? 0.211 : 0.137) : nil)
            }
            let plan = try RenderTimelinePlan(meta: meta, configuration: configuration)
            var expected: [Float] = []
            for index in lengths.indices {
                expected += original[(offsets[index] * channels)..<((offsets[index] + lengths[index]) * channels)]
                expected += [Float](repeating: 0, count: Int((plan.items[index].gapDuration.seconds * rate).rounded()) * channels)
            }
            let output = directory.appendingPathComponent("\(segmented).mov")
            let destination = try VideoExportDestination(url: output, sourceURLs: sources)
            let result: Result<Void, Error> = await withCheckedContinuation { continuation in
                NativeVideoAssembler.assembleResult(meta: meta, coverImage: nil, configuration: configuration,
                    destination: destination, progress: { _, _ in }, completion: { continuation.resume(returning: $0) })
            }
            try result.get()
            let report = try await RenderOutputReport.inspect(url: output, configuration: configuration, timeline: plan)
            XCTAssertEqual(report.audioCodec, alac ? "alac" : "lpcm")
            // Track output does not synthesize mix silence. Count actual media
            // samples as well as comparing the decoded music and inserted zeros.
            // AVAudioFile is not a MOV demuxer (it may expose only the first edit).
            let windows = plan.items.map { $0.audioStart.seconds + 0.1 } + plan.items.dropLast().filter { $0.gapDuration.seconds > 0 }.map { $0.audioEnd.seconds + $0.gapDuration.seconds / 2 }
            let (actual, peaks) = try await readTrackPCM(output, windows: windows)
            // AVAssetExportSession quantizes MOV edits to the movie timescale.
            // Allow sub-frame edit rounding, never a missing multi-second gap.
            XCTAssertEqual(Double(actual.count), Double(expected.count), accuracy: rate / configuration.frameRate * Double(channels),
                           "Missing real silence, segmented=\(segmented)")
            let nativeDifference = zip(actual.prefix(10_000), expected.prefix(10_000)).map { abs($0 - $1) }.max() ?? 0
            XCTAssertLessThanOrEqual(nativeDifference, 2 / Float(1 << 23), "Native float decoding changed music")
            for peak in peaks.prefix(3) { XCTAssertGreaterThan(peak, 0.15, "Missing track onset") }
            for peak in peaks.dropFirst(3) { XCTAssertEqual(peak, 0, "Gap contains music") }
            XCTAssertEqual(report.audioBitsPerChannel, alac ? nil : bits)
            XCTAssertEqual(report.sampleRate, rate)
            XCTAssertEqual(report.channels, channels)
            // This optional independent reader is an additional integration check;
            // physical-sample assertions above are mandatory on every machine.
            if let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
                let process = Process(); process.executableURL = URL(fileURLWithPath: ffmpeg)
                process.arguments = ["-v", "error", "-i", output.path, "-map", "0:a:0", "-f", "f32le", "-acodec", "pcm_f32le", "-"]
                let pipe = Pipe(); process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
                try process.run()
                let decoded = pipe.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
                XCTAssertEqual(process.terminationStatus, 0)
                XCTAssertEqual(decoded, expected.withUnsafeBytes { Data($0) }, "External decoder did not preserve music and real silence")
            }
        }
    }

    private func readPhysicalPCM(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: true)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096))
        var samples: [Float] = []
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(4096, file.length - file.framePosition)))
            if buffer.frameLength == 0 { break }
            samples += UnsafeBufferPointer(start: try XCTUnwrap(buffer.floatChannelData?[0]), count: Int(buffer.frameLength) * Int(file.processingFormat.channelCount))
        }
        return samples
    }

    private func readTrackPCM(_ url: URL, windows: [Double]) async throws -> ([Float], [Float]) {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first), outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false])
        reader.add(output); XCTAssertTrue(reader.startReading())
        var samples: [Float] = []
        var peaks = [Float](repeating: 0, count: windows.count)
        while let sample = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sample) > 0, let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            var bytes = Data(count: CMBlockBufferGetDataLength(block))
            let status = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            XCTAssertEqual(status, noErr)
            let values = bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            samples += values
            let description = try XCTUnwrap(CMSampleBufferGetFormatDescription(sample))
            let format = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(description)).pointee
            let start = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            for frame in 0..<CMSampleBufferGetNumSamples(sample) {
                let seconds = start + Double(frame) / format.mSampleRate
                for index in windows.indices where seconds >= windows[index] && seconds < windows[index] + 0.006 {
                    peaks[index] = max(peaks[index], abs(values[frame * Int(format.mChannelsPerFrame)]))
                }
            }
        }
        XCTAssertEqual(reader.status, .completed)
        return (samples, peaks)
    }

    func testSegmentedOneHourOriginalAudioKeepsFinalMediaSamples() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MVHour-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("hour.wav")
        let rate = 16000.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        do {
            let audio = try AVAudioFile(forWriting: source, settings: [AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16000))
            buffer.frameLength = 16000
            for i in 0..<16000 { buffer.floatChannelData![0][i] = Float(sin(Double(i) * 440 * 2 * .pi / rate) * 0.2) }
            for _ in 0..<3600 { try audio.write(from: buffer) }
        }
        let suite = "MVHour-\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "useConstantFrameRate"); defaults.set(true, forKey: "useSegmentAssembly")
        defaults.set("Lossless", forKey: "audioQuality"); defaults.set(0, forKey: "videoDitherIntensity")
        let configuration = RenderConfiguration(defaults: defaults, resolution: "480p")
        var meta = AlbumMetadata(); meta.title = "One-hour synthetic regression"
        meta.tracks = [Track(title: "Tone", filePath: source.path, duration: 3600)]
        let timeline = try RenderTimelinePlan(meta: meta, configuration: configuration)
        let output = directory.appendingPathComponent("hour.mov")
        let destination = try VideoExportDestination(url: output, sourceURLs: [source])
        let result: Result<Void, Error> = await withCheckedContinuation { continuation in
            NativeVideoAssembler.assembleResult(meta: meta, coverImage: nil, configuration: configuration,
                destination: destination, progress: { _, _ in }, completion: { continuation.resume(returning: $0) })
        }
        try result.get()
        let report = try await RenderOutputReport.inspect(url: output, configuration: configuration, timeline: timeline)
        XCTAssertEqual(report.containerDuration, 3600, accuracy: 0.002)
        XCTAssertEqual(report.audioDuration, 3600, accuracy: 0.002)
        XCTAssertEqual(report.videoDuration, 3600, accuracy: 0.002)
        XCTAssertEqual(report.audioCodec, "lpcm")
        let asset = AVURLAsset(url: output)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let reader = try AVAssetReader(asset: asset)
        let samples = AVAssetReaderTrackOutput(track: try XCTUnwrap(tracks.first), outputSettings: nil)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: 3599, preferredTimescale: 600000), duration: CMTime(seconds: 1, preferredTimescale: 600000))
        reader.add(samples); XCTAssertTrue(reader.startReading())
        var frames = 0
        while let sample = samples.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(sample) }
        XCTAssertEqual(reader.status, .completed); XCTAssertEqual(frames, 30)
    }

    private func renderFixture(gap: Double, original: Bool = false, fileExtension: String = "mp4", tiny: Bool = false, rate: Double = 44100, fps: Int = 15) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MVRenderRules-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        do {
            let file = try AVAudioFile(forWriting: source, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(3 * rate)))
            buffer.frameLength = buffer.frameCapacity
            for channel in 0..<2 { for frame in 0..<Int(buffer.frameLength) {
                buffer.floatChannelData![channel][frame] = Float(sin(Double(frame) * 440 * 2 * .pi / rate) * 0.2)
            } }
            try file.write(from: buffer)
        }
        for segmented in [true, false] {
            let suite = "MVRenderRules-\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(fps, forKey: "videoFramerate")
            defaults.set(true, forKey: "useConstantFrameRate")
            defaults.set(segmented, forKey: "useSegmentAssembly")
            defaults.set(original ? "Lossless" : "AAC", forKey: "audioQuality")
            defaults.set(0, forKey: "videoDitherIntensity")
            let configuration = RenderConfiguration(defaults: defaults, resolution: "480p")
            var meta = AlbumMetadata(); meta.title = "Timeline fixture"
            meta.tracks = tiny ? [Track(title: "Tiny", filePath: source.path, duration: 0.01)] : [
                Track(title: "A", filePath: source.path, duration: 1.017),
                Track(title: "B", filePath: source.path, audioStartTime: 1.1, duration: 0.917,
                      entryTransition: TrackEntryTransition(addedSilence: gap))]
            let output = directory.appendingPathComponent("\(segmented).\(fileExtension)")
            let previous = Data("old video".utf8); try previous.write(to: output)
            let destination = try VideoExportDestination(url: output, sourceURLs: [source])
            let plan = try RenderTimelinePlan(meta: meta, configuration: configuration)
            let result: Result<Void, Error> = await withCheckedContinuation { continuation in
                NativeVideoAssembler.assembleResult(meta: meta, coverImage: nil, configuration: configuration,
                    destination: destination, progress: { _, _ in }, completion: { continuation.resume(returning: $0) })
            }
            if case .failure(let error) = result {
                if original && fileExtension == "mp4" {
                    XCTAssertEqual(try Data(contentsOf: output), previous)
                    XCTAssertFalse(error.localizedDescription.isEmpty)
                    continue // Container support varies by OS; conversion is never allowed.
                }
                XCTFail("\(segmented): \(error)"); continue
            }
            let report = try await RenderOutputReport.inspect(url: output, configuration: configuration, timeline: plan)
            XCTAssertEqual(report.width, 854); XCTAssertEqual(report.height, 480)
            XCTAssertEqual(report.videoCodec, "avc1")
            XCTAssertEqual(report.audioCodec, original ? "lpcm" : "aac")
            XCTAssertEqual(report.containerDuration, plan.videoDuration.seconds, accuracy: 0.002)
            XCTAssertLessThanOrEqual(report.audioDuration, report.videoDuration + 0.002)
            if !tiny {
                // AVAudioFile does not apply MOV edit-list silence for raw PCM.
                // Decode the rendered track timeline, as an AV player does.
                let asset = AVURLAsset(url: output)
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                let reader = try AVAssetReader(asset: asset)
                let rendered = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
                    AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false])
                reader.add(rendered); XCTAssertTrue(reader.startReading())
                let windows = [plan.audioDuration.seconds - 0.025, 1.017 + gap + 0.03, 1.017 + gap / 2]
                var peaks = [Float](repeating: 0, count: windows.count)
                while let sample = rendered.copyNextSampleBuffer() {
                    guard let block = CMSampleBufferGetDataBuffer(sample),
                          let description = CMSampleBufferGetFormatDescription(sample),
                          let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { continue }
                    let length = CMBlockBufferGetDataLength(block)
                    var bytes = [UInt8](repeating: 0, count: length)
                    let status = bytes.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
                    XCTAssertEqual(status, noErr)
                    let start = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    bytes.withUnsafeBytes { data in
                        let floats = data.bindMemory(to: Float.self)
                        for frame in 0..<CMSampleBufferGetNumSamples(sample) {
                            let seconds = start + Double(frame) / format.mSampleRate
                            for index in windows.indices where seconds >= windows[index] && seconds < windows[index] + 0.006 {
                                peaks[index] = max(peaks[index], abs(floats[frame * Int(format.mChannelsPerFrame)]))
                            }
                        }
                    }
                }
                XCTAssertEqual(reader.status, .completed)
                XCTAssertGreaterThan(peaks[0], 0.05, "Final audible tail was cut")
                XCTAssertGreaterThan(peaks[1], 0.05, "Incoming track onset was delayed")
                if gap > 0.1 { XCTAssertLessThan(peaks[2], 0.005) }
            }
            if segmented {
                let asset = AVURLAsset(url: output)
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                let video = try XCTUnwrap(videoTracks.first)
                let reader = try AVAssetReader(asset: asset)
                let samples = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
                reader.add(samples); XCTAssertTrue(reader.startReading())
                var count = 0; var previousPTS = CMTime.negativeInfinity
                while let sample = samples.copyNextSampleBuffer() {
                    guard CMSampleBufferGetNumSamples(sample) > 0 else { continue } // Edit markers are not video frames.
                    count += CMSampleBufferGetNumSamples(sample)
                    let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                    XCTAssertGreaterThanOrEqual(CMTimeCompare(pts, previousPTS), 0); previousPTS = pts
                    let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
                    XCTAssertFalse(attachments?.contains { ($0[kCMSampleAttachmentKey_DoNotDisplay] as? Bool) == true } ?? false)
                }
                XCTAssertEqual(reader.status, .completed)
                XCTAssertEqual(Int64(count), plan.videoFrameCount)
            }
        }
    }

    func testBothEnginesPreserveAACClockAndDecodedTail() async throws { try await renderFixture(gap: 0.123) }
    func testBothEnginesPreserveAACClockAt60FPSAnd48kHz() async throws { try await renderFixture(gap: 0.123, rate: 48000, fps: 60) }
    func testBothEnginesPreserveLongWaitWithFractionalBoundaries() async throws { try await renderFixture(gap: 5.137) }
    func testBothEnginesPreserveOriginalPCMAudioInMOV() async throws { try await renderFixture(gap: 0.123, original: true, fileExtension: "mov") }
    func testOriginalMP4NeverSilentlyBecomesAAC() async throws { try await renderFixture(gap: 0, original: true) }
    func testSubFrameAlbumStillHasDecodableVideo() async throws { try await renderFixture(gap: 0, tiny: true) }

    private func fixture(_ body: (UserDefaults) throws -> Void) rethrows {
        let suite = "RenderConfigurationTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    func testDefaultsMatchExistingExportPolicy() {
        fixture { defaults in
            let value = RenderConfiguration(defaults: defaults, resolution: "4K")
            XCTAssertEqual(value.resolution.size.width, 3840)
            XCTAssertEqual(value.resolution.scale, 2)
            XCTAssertEqual(value.frameRate, 30)
            XCTAssertTrue(value.constantFrameRate); XCTAssertFalse(value.segmented)
            XCTAssertTrue(value.hardwareAcceleration)
            XCTAssertEqual(value.vfrBaselineFPS, 15)
            XCTAssertEqual(value.ditherIntensity, 0.05)
            XCTAssertEqual(value.discTransitionDuration, 3)
            XCTAssertEqual(value.audioQuality, .aac)
            XCTAssertEqual(value.frame.titleFontSize, 64)
        }
    }

    func testSnapshotIsImmutableAndExcludesUnrelatedPreferences() {
        fixture { defaults in
            defaults.set("Custom", forKey: "fontFamily")
            defaults.set(3, forKey: "trackNumberStyle")
            defaults.set("secret", forKey: "unrelatedAccountToken")
            let first = RenderConfiguration(defaults: defaults, resolution: "480p")
            defaults.set("Another secret", forKey: "unrelatedAccountToken")
            XCTAssertEqual(first, RenderConfiguration(defaults: defaults, resolution: "480p"))
            defaults.set("Changed", forKey: "fontFamily")
            XCTAssertEqual(first.frame.fontFamily, "Custom")
            XCTAssertEqual(first.frame.trackNumberStyle, 3)
            XCTAssertNotEqual(first, RenderConfiguration(defaults: defaults, resolution: "480p"))
        }
    }

    func testInvalidScalarsAndOptionsFallBackWithoutNaNReachingRenderer() {
        fixture { defaults in
            defaults.set(Double.nan, forKey: "trackFontSize")
            defaults.set(Double.infinity, forKey: "customBgColorR")
            defaults.set(-100, forKey: "videoFramerate")
            defaults.set(500, forKey: "discTransitionDuration")
            defaults.set(-1, forKey: "videoDitherIntensity")
            defaults.set("Unknown", forKey: "layoutMode")
            defaults.set("Unknown", forKey: "audioQuality")
            let value = RenderConfiguration(defaults: defaults, resolution: "Unknown")
            XCTAssertEqual(value.frame.trackFontSize, 24)
            XCTAssertEqual(value.frame.bgR, 0.2)
            XCTAssertEqual(value.frame.layoutMode, "Left")
            XCTAssertEqual(value.frameRate, 30)
            XCTAssertEqual(value.discTransitionDuration, 3)
            XCTAssertEqual(value.ditherIntensity, 0.05)
            XCTAssertEqual(value.resolution, .hd); XCTAssertEqual(value.audioQuality, .aac)
        }
    }

    func testCumulativeTimelineDoesNotAccumulatePerTrackRoundingError() throws {
        try fixture { defaults in
            let config = RenderConfiguration(defaults: defaults, resolution: "480p")
            var meta = AlbumMetadata()
            meta.tracks = (0..<1000).map { Track(title: "\($0)", filePath: "/tmp/fixture.wav", duration: 1.017) }
            let plan = try RenderTimelinePlan(meta: meta, configuration: config)
            XCTAssertEqual(plan.audioDuration.seconds, 1017, accuracy: 0.00001)
            XCTAssertEqual(plan.videoDuration.seconds, 1017, accuracy: 1 / 30)
            for pair in zip(plan.items, plan.items.dropFirst()) {
                XCTAssertEqual(pair.0.afterGap, pair.1.audioStart)
                XCTAssertEqual(pair.0.afterGapFrame, pair.1.videoStartFrame)
                XCTAssertGreaterThanOrEqual(pair.0.staticFrames, 0)
            }
        }
    }

    func testDiscBoundaryWinsOverChapterGapAndDoesNotAddBoth() throws {
        try fixture { defaults in
            defaults.set(2.25, forKey: "discTransitionDuration")
            let chapter = AlbumChapter(title: "Work", gapBefore: 60)
            var meta = AlbumMetadata(); meta.chapters = [chapter]
            meta.tracks = [Track(title: "A", filePath: "/tmp/a", discNumber: 1, duration: 1.017),
                           Track(title: "B", filePath: "/tmp/b", discNumber: 2, duration: 2, chapterID: chapter.id)]
            let plan = try RenderTimelinePlan(meta: meta, configuration: RenderConfiguration(defaults: defaults, resolution: "480p"))
            XCTAssertEqual(plan.items[0].gapDuration.seconds, 2.25)
            XCTAssertEqual(plan.items[1].audioStart.seconds, 3.267, accuracy: 0.00001)
            XCTAssertEqual(plan.audioDuration.seconds, 5.267, accuracy: 0.00001)
            XCTAssertGreaterThanOrEqual(plan.videoDuration.seconds, plan.audioDuration.seconds)
            XCTAssertLessThan(plan.videoDuration.seconds - plan.audioDuration.seconds, 1 / 30)
        }
    }

    func testLongWaitUsesEdgeFadesAndShortStandardGapKeepsLegacyTransition() throws {
        try fixture { defaults in
            var meta = AlbumMetadata()
            meta.tracks = [Track(title: "A", filePath: "/tmp/a", duration: 2),
                           Track(title: "B", filePath: "/tmp/b", duration: 2, entryTransition: TrackEntryTransition(addedSilence: 120))]
            let config = RenderConfiguration(defaults: defaults, resolution: "480p")
            let long = try RenderTimelinePlan(meta: meta, configuration: config)
            XCTAssertEqual(long.items[0].gapFrames, 3600)
            XCTAssertTrue(long.items[0].gapUsesReveal)
            meta.tracks[1].entryTransition?.addedSilence = 2
            XCTAssertFalse(try RenderTimelinePlan(meta: meta, configuration: config).items[0].gapUsesReveal)
            meta.tracks[1].entryTransition?.style = .fadeThroughBlank
            XCTAssertTrue(try RenderTimelinePlan(meta: meta, configuration: config).items[0].gapUsesReveal)
        }
    }

    func testBlankAudioOwnsItsTimeWithoutAdditionalDiscOrChapterSilence() throws {
        try fixture { defaults in
            var meta = AlbumMetadata()
            meta.tracks = [Track(title: "A", filePath: "/tmp/a", discNumber: 1, duration: 2),
                           Track(title: "Wait", filePath: "/tmp/a", discNumber: 2, duration: 7, detectedBlank: true),
                           Track(title: "B", filePath: "/tmp/a", discNumber: 2, duration: 2, entryTransition: TrackEntryTransition(style: .fadeThroughBlank, addedSilence: 30))]
            let plan = try RenderTimelinePlan(meta: meta, configuration: RenderConfiguration(defaults: defaults, resolution: "480p"))
            XCTAssertEqual(plan.audioDuration.seconds, 11)
            XCTAssertTrue(plan.items.allSatisfy { $0.gapDuration.value == 0 })
            XCTAssertEqual(plan.items[0].crossfadeFrames, 0)
            XCTAssertEqual(plan.items[1].entryFrames, 30)
            XCTAssertEqual(plan.items[1].crossfadeFrames, 30)
        }
    }

    func testTinyTrackBudgetsNeverOverlapAndFinalVideoRoundsUp() throws {
        try fixture { defaults in
            var meta = AlbumMetadata()
            meta.tracks = (0..<5).map { Track(title: "\($0)", filePath: "/tmp/a", duration: 0.01) }
            let plan = try RenderTimelinePlan(meta: meta, configuration: RenderConfiguration(defaults: defaults, resolution: "480p"))
            XCTAssertEqual(plan.audioDuration.seconds, 0.05, accuracy: 0.000001)
            XCTAssertEqual(plan.videoFrameCount, 2)
            for item in plan.items { XCTAssertLessThanOrEqual(Int64(item.entryFrames + item.crossfadeFrames), item.videoEndFrame - item.videoStartFrame) }
        }
    }

    func testInvalidTimelineFailsBeforeWritingMedia() throws {
        try fixture { defaults in
            let config = RenderConfiguration(defaults: defaults, resolution: "480p")
            XCTAssertThrowsError(try RenderTimelinePlan(meta: AlbumMetadata(), configuration: config))
            for duration in [Double.nan, .infinity, -1, 0] {
                var meta = AlbumMetadata(); meta.tracks = [Track(title: "Bad", filePath: "/tmp/a", duration: duration)]
                XCTAssertThrowsError(try RenderTimelinePlan(meta: meta, configuration: config))
            }
        }
    }

    func testVFRDisablesSegmentStrategyAndCapsBaselineToFrameRate() {
        fixture { defaults in
            defaults.set(false, forKey: "useConstantFrameRate")
            defaults.set(true, forKey: "useSegmentAssembly")
            defaults.set(10, forKey: "videoFramerate")
            defaults.set(30, forKey: "vfrBaselineFPS")
            defaults.set("Lossless", forKey: "audioQuality")
            let value = RenderConfiguration(defaults: defaults, resolution: "1080p")
            XCTAssertFalse(value.segmented)
            XCTAssertEqual(value.vfrBaselineFPS, 10)
            XCTAssertEqual(value.audioQuality, .lossless)
        }
    }
}
