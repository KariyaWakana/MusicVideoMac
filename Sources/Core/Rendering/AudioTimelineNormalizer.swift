import Foundation
import AVFoundation
import AudioToolbox

/// AVAudioFile's float output settings can select Float32 even when 64 bits were
/// requested. Use an explicit CAF ASBD for Float64, and verify it again on read.
final class TimelineAudioWriter {
    let processingFormat: AVAudioFormat
    private var file: AVAudioFile?
    private var extended: ExtAudioFileRef?

    init(url: URL, settings: [String: Any], commonFormat: AVAudioCommonFormat) throws {
        if commonFormat != .pcmFormatFloat64 {
            let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: commonFormat, interleaved: false)
            self.file = file; processingFormat = file.processingFormat
            return
        }
        let rate = (settings[AVSampleRateKey] as? Double) ?? (settings[AVSampleRateKey] as? NSNumber)?.doubleValue ?? 0
        let channels = (settings[AVNumberOfChannelsKey] as? UInt32) ?? (settings[AVNumberOfChannelsKey] as? NSNumber)?.uint32Value ?? 0
        guard let defaultClient = AVAudioFormat(commonFormat: .pcmFormatFloat64, sampleRate: rate, channels: channels, interleaved: false),
              let storage = AVAudioFormat(commonFormat: .pcmFormatFloat64, sampleRate: rate, channels: channels, interleaved: true) else {
            throw AssemblerError.audioInputFailed
        }
        let layout = settings[AVChannelLayoutKey] as? Data
        var client = defaultClient
        if let layout {
            let speakerLayout = layout.withUnsafeBytes { AVAudioChannelLayout(layout: $0.baseAddress!.assumingMemoryBound(to: AudioChannelLayout.self)) }
            var clientDescription = defaultClient.streamDescription.pointee
            guard let mapped = AVAudioFormat(streamDescription: &clientDescription, channelLayout: speakerLayout) else { throw AssemblerError.audioInputFailed }
            client = mapped
        }
        processingFormat = client
        var asbd = storage.streamDescription.pointee
        var reference: ExtAudioFileRef?
        let status: OSStatus
        if let layout {
            status = layout.withUnsafeBytes {
                ExtAudioFileCreateWithURL(url as CFURL, kAudioFileCAFType, &asbd,
                    $0.baseAddress?.assumingMemoryBound(to: AudioChannelLayout.self), AudioFileFlags.eraseFile.rawValue, &reference)
            }
        } else {
            status = ExtAudioFileCreateWithURL(url as CFURL, kAudioFileCAFType, &asbd, nil, AudioFileFlags.eraseFile.rawValue, &reference)
        }
        guard status == noErr, let reference else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        extended = reference
        var clientASBD = client.streamDescription.pointee
        let configured = ExtAudioFileSetProperty(reference, kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &clientASBD)
        guard configured == noErr else { close(); throw NSError(domain: NSOSStatusErrorDomain, code: Int(configured)) }
        if let layout {
            let status = layout.withUnsafeBytes {
                ExtAudioFileSetProperty(reference, kExtAudioFileProperty_ClientChannelLayout, UInt32($0.count), $0.baseAddress!)
            }
            guard status == noErr else { close(); throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        }
    }

    func write(from buffer: AVAudioPCMBuffer) throws {
        if let file { try file.write(from: buffer) }
        else if let extended {
            let status = ExtAudioFileWrite(extended, buffer.frameLength, buffer.audioBufferList)
            guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        } else { throw AssemblerError.audioInputFailed }
    }
    func close() {
        file = nil
        if let extended { ExtAudioFileDispose(extended); self.extended = nil }
    }
    deinit { close() }
}

/// Stream only the audio through the selected lossless/PCM representation.
/// Integer lossless sources use Int32 processing; decoded/floating sources use
/// Float32/Float64 so peaks above full scale are not clipped to integer PCM.
enum AudioTimelineNormalizer {
    static func normalize(in audio: AVMutableCompositionTrack, plan: AudioAssemblyPlan, temporaryDirectory: URL) async throws {
        guard plan.method == .decodedALAC || plan.method == .decodedPCM else { return }
        let isPCM = plan.method == .decodedPCM
        guard let commonFormat = plan.decodingFormat else { return }
        var settings: [String: Any] = [AVFormatIDKey: isPCM ? kAudioFormatLinearPCM : kAudioFormatAppleLossless,
            AVSampleRateKey: plan.sampleRate, AVNumberOfChannelsKey: plan.channels]
        if isPCM {
            settings[AVLinearPCMBitDepthKey] = plan.bitDepth
            settings[AVLinearPCMIsFloatKey] = true
            settings[AVLinearPCMIsBigEndianKey] = false
        } else { settings[AVEncoderBitDepthHintKey] = plan.bitDepth }
        if let layout = plan.channelLayout { settings[AVChannelLayoutKey] = layout }
        let segments = audio.segments ?? []
        // Validate every source before writing. AVAudioFile selects one audio
        // stream, so ambiguous multitrack sources must not be read implicitly.
        for segment in segments where !segment.isEmpty {
            try Task.checkCancellation()
            guard let url = segment.sourceURL else { throw AssemblerError.audioInputFailed }
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard tracks.count == 1, tracks[0].trackID == segment.sourceTrackID else {
                throw AudioMuxError.originalAudioNotSupported
            }
        }
        let url = temporaryDirectory.appendingPathComponent("assembled-audio-\(UUID()).caf")
        let frames = try writeTimeline(segments, to: url, settings: settings, commonFormat: commonFormat)
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let description = try await track.load(.formatDescriptions).first,
              let actual = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              actual.mFormatID == (isPCM ? kAudioFormatLinearPCM : kAudioFormatAppleLossless),
              (isPCM ? Int(actual.mBitsPerChannel) : bitDepth(actual)) == plan.bitDepth,
              actual.mSampleRate == plan.sampleRate, actual.mChannelsPerFrame == plan.channels else {
            throw AssemblerError.audioInputFailed
        }
        let duration = CMTime(value: frames, timescale: CMTimeScale(plan.sampleRate))
        let range = CMTimeRange(start: .zero, duration: duration)
        let replacement = AVCompositionTrackSegment(url: url, trackID: track.trackID,
            sourceTimeRange: range, targetTimeRange: range)
        try Task.checkCancellation()
        try audio.validateSegments([replacement])
        audio.segments = [replacement]
    }

    private static func bitDepth(_ format: AudioStreamBasicDescription) -> Int? {
        if format.mFormatID == kAudioFormatLinearPCM {
            guard format.mFormatFlags & kAudioFormatFlagIsFloat == 0,
                  [16, 20, 24, 32].contains(format.mBitsPerChannel) else { return nil }
            return Int(format.mBitsPerChannel)
        }
        guard format.mFormatID == kAudioFormatAppleLossless else { return nil }
        switch format.mFormatFlags {
        case kAppleLosslessFormatFlag_16BitSourceData: return 16
        case kAppleLosslessFormatFlag_20BitSourceData: return 20
        case kAppleLosslessFormatFlag_24BitSourceData: return 24
        case kAppleLosslessFormatFlag_32BitSourceData: return 32
        default: return nil
        }
    }

    private static func writeTimeline(_ segments: [AVCompositionTrackSegment], to url: URL,
                                      settings: [String: Any], commonFormat: AVAudioCommonFormat) throws -> Int64 {
        let destination = try TimelineAudioWriter(url: url, settings: settings, commonFormat: commonFormat)
        defer { destination.close() }
        let format = destination.processingFormat
        guard format.sampleRate.isFinite, format.sampleRate >= 1,
              format.sampleRate <= Double(Int32.max), format.sampleRate.rounded() == format.sampleRate,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384) else { throw AssemblerError.audioInputFailed }
        let rate = CMTimeScale(format.sampleRate)
        func frame(_ time: CMTime) throws -> Int64 {
            guard time.isNumeric, time.seconds >= 0 else { throw AssemblerError.audioInputFailed }
            return CMTimeConvertScale(time, timescale: rate, method: .roundHalfAwayFromZero).value
        }
        var written: Int64 = 0
        func silence(until end: Int64) throws {
            for part in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
                guard let data = part.mData else { throw AssemblerError.audioInputFailed }
                memset(data, 0, Int(buffer.frameCapacity) * Int(format.streamDescription.pointee.mBytesPerFrame))
            }
            while written < end {
                try Task.checkCancellation()
                buffer.frameLength = AVAudioFrameCount(min(16_384, end - written))
                try destination.write(from: buffer)
                written += Int64(buffer.frameLength)
            }
        }
        for segment in segments {
            try Task.checkCancellation()
            let start = try frame(segment.timeMapping.target.start)
            let end = try frame(CMTimeRangeGetEnd(segment.timeMapping.target))
            guard start >= written, end >= start else { throw AssemblerError.audioInputFailed }
            try silence(until: start)
            if segment.isEmpty { try silence(until: end); continue }
            guard let sourceURL = segment.sourceURL,
                  abs(segment.timeMapping.source.duration.seconds - segment.timeMapping.target.duration.seconds) * format.sampleRate < 0.5 else {
                throw AssemblerError.audioInputFailed
            }
            let source = try AVAudioFile(forReading: sourceURL, commonFormat: commonFormat, interleaved: false)
            let sourceRate = source.processingFormat.sampleRate
            guard source.processingFormat.channelCount == format.channelCount ||
                    (source.processingFormat.channelCount == 1 && format.channelCount == 2),
                  sourceRate.isFinite, sourceRate >= 1, sourceRate <= Double(Int32.max),
                  sourceRate.rounded() == sourceRate else { throw AssemblerError.audioInputFailed }
            let sourceScale = CMTimeScale(sourceRate)
            let offset = CMTimeConvertScale(segment.timeMapping.source.start, timescale: sourceScale,
                                            method: .roundHalfAwayFromZero).value
            let requested = CMTimeConvertScale(segment.timeMapping.source.duration, timescale: sourceScale,
                                               method: .roundHalfAwayFromZero).value
            guard offset >= 0, requested >= 0, offset <= source.length else { throw AssemblerError.audioInputFailed }
            // M4A's movie clock may round a whole-file duration up by < 1 ms.
            // Read only real source samples and materialize the planned tail.
            let available = source.length - offset
            let missing = max(0, requested - available)
            let codec = source.fileFormat.streamDescription.pointee.mFormatID
            let padding = [kAudioFormatMPEGLayer3, kAudioFormatMPEG4AAC].contains(codec)
                ? Int64(2_304) : Int64(ceil(sourceRate / 1_000))
            guard missing <= padding else { throw AssemblerError.audioInputFailed }
            source.framePosition = offset
            if sourceRate != format.sampleRate {
                let sourceFrames = min(requested, available)
                let musicFrames = CMTimeConvertScale(CMTime(value: sourceFrames, timescale: sourceScale),
                    timescale: rate, method: .roundHalfAwayFromZero).value
                // Independent conversion grids can differ by a single endpoint
                // sample. Do not let that change the next segment's placement.
                guard musicFrames <= end - written + 1 else { throw AssemblerError.audioInputFailed }
                written += try resample(source, frames: sourceFrames, to: destination,
                                        outputFrames: min(musicFrames, end - written))
            } else {
                let mono = source.processingFormat.channelCount == 1 && format.channelCount == 2
                guard source.processingFormat == format || mono else { throw AssemblerError.audioInputFailed }
                let input = mono ? AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 16_384) : buffer
                guard let input else { throw AssemblerError.audioInputFailed }
                let musicEnd = end - missing
                while written < musicEnd {
                    try Task.checkCancellation()
                    try source.read(into: input, frameCount: AVAudioFrameCount(min(16_384, musicEnd - written)))
                    guard input.frameLength > 0 else { throw AssemblerError.audioInputFailed }
                    if mono {
                        buffer.frameLength = input.frameLength
                        let bytes = Int(input.frameLength) * Int(format.streamDescription.pointee.mBytesPerFrame)
                        guard let data = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)[0].mData else { throw AssemblerError.audioInputFailed }
                        for channel in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
                            guard let target = channel.mData else { throw AssemblerError.audioInputFailed }
                            memcpy(target, data, bytes)
                        }
                    }
                    try destination.write(from: buffer)
                    written += Int64(buffer.frameLength)
                }
            }
            try silence(until: end)
        }
        return written
    }

    /// Drain the converter through EOS so its filter tail is retained. The normal
    /// priming method compensates filter latency; only endpoint sample rounding
    /// may be trimmed/padded, never a missing converter buffer or music tail.
    private static func resample(_ source: AVAudioFile, frames: Int64, to destination: TimelineAudioWriter,
                                 outputFrames: Int64) throws -> Int64 {
        guard let converter = AVAudioConverter(from: source.processingFormat, to: destination.processingFormat),
              let input = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 16_384),
              let output = AVAudioPCMBuffer(pcmFormat: destination.processingFormat, frameCapacity: 16_384) else {
            throw AssemblerError.audioInputFailed
        }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        converter.primeMethod = .normal
        converter.dither = false
        if source.processingFormat.channelCount == 1 && destination.processingFormat.channelCount == 2 {
            converter.channelMap = [0, 0]
        }
        var remaining = frames
        var produced: Int64 = 0
        var written: Int64 = 0
        var inputError: Error?
        while true {
            try Task.checkCancellation()
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { requested, status in
                do {
                    try Task.checkCancellation()
                    guard remaining > 0 else { status.pointee = .endOfStream; return nil }
                    let count = AVAudioFrameCount(min(Int64(requested), min(16_384, remaining)))
                    try source.read(into: input, frameCount: count)
                    guard input.frameLength > 0 else { throw AssemblerError.audioInputFailed }
                    remaining -= Int64(input.frameLength)
                    status.pointee = .haveData
                    return input
                } catch {
                    inputError = error
                    status.pointee = .endOfStream
                    return nil
                }
            }
            if let inputError { throw inputError }
            if let conversionError { throw conversionError }
            guard status != .error else { throw AssemblerError.audioInputFailed }
            let convertedFrames = output.frameLength
            produced += Int64(convertedFrames)
            guard produced <= outputFrames + 1 else { throw AssemblerError.audioInputFailed }
            let count = min(Int64(output.frameLength), outputFrames - written)
            if count > 0 {
                output.frameLength = AVAudioFrameCount(count)
                try destination.write(from: output)
                written += count
            }
            if status == .endOfStream { break }
            guard convertedFrames > 0 else { throw AssemblerError.audioInputFailed }
        }
        guard remaining == 0, abs(produced - outputFrames) <= 1 else { throw AssemblerError.audioInputFailed }
        // The caller fills a possible one-sample rounding remainder with silence.
        return written
    }

}
