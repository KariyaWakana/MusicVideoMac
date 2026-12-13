import Foundation
import AVFoundation

enum AudioMuxError: LocalizedError {
    case originalAudioNotSupported
    case originalAudioGapNotSupported
    case originalALACCutNotSupported
    var errorDescription: String? {
        switch self {
        case .originalAudioNotSupported:
            return L10n.text("The selected container cannot preserve the original audio. Choose MOV or explicitly select AAC, then export again. No audio conversion was performed.")
        case .originalAudioGapNotSupported:
            return L10n.text("Original audio with added silence requires matching PCM or ALAC formats. Use matching PCM or ALAC sources, set added silence to 0, or explicitly select AAC. No audio conversion was performed.")
        case .originalALACCutNotSupported:
            return L10n.text("Original ALAC with added silence supports whole tracks or packet-aligned cuts. This cut falls inside a compressed packet. Use whole tracks, set added silence to 0, or explicitly select AAC. No audio conversion was performed.")
        }
    }
}

/// Shared final mux: video is never re-encoded, and original-audio mode never
/// silently falls back to AAC. AAC packet trimming is checked against the plan
/// after export; a sub-frame duration tolerance does not replace listening tests.
enum AudioVideoMuxer {
    /// Keep audio source cuts on their sample grid. General timeline ticks cannot
    /// exactly represent every 44.1/48 kHz sample and may add/drop a boundary sample.
    static func insertAudio(from source: AVAssetTrack, sourceStart: CMTime, duration: CMTime,
                            at position: CMTime, into audio: AVMutableCompositionTrack) async throws {
        let descriptions = try await source.load(.formatDescriptions)
        if let description = descriptions.first,
           let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
           format.mSampleRate >= 1, format.mSampleRate <= Double(Int32.max),
           format.mSampleRate.rounded() == format.mSampleRate {
            let rate = CMTimeScale(format.mSampleRate)
            func onSample(_ value: CMTime, scale: CMTimeScale) -> CMTime {
                CMTimeConvertScale(value, timescale: scale, method: .roundHalfAwayFromZero)
            }
            // Use the established destination clock for placement, rather than
            // changing its grid when a later source has a different sample rate.
            let hasAudio = audio.segments.contains { !$0.isEmpty }
            let placementScale = hasAudio ? audio.naturalTimeScale : rate
            let requestedPosition = onSample(position, scale: placementScale)
            // Album clips are sequential. Independently rounding their lengths
            // and cumulative positions can put the next clip inside the previous
            // clip by a sample. insertTimeRange would split that source and move
            // its suffix to the end of the album. Keep every source sample in
            // order instead; positive, explicitly requested gaps are preserved.
            let placement = hasAudio
                ? CMTimeMaximum(requestedPosition, CMTimeRangeGetEnd(audio.timeRange))
                : requestedPosition
            try audio.insertTimeRange(CMTimeRange(start: onSample(sourceStart, scale: rate), duration: onSample(duration, scale: rate)),
                of: source, at: placement)
        } else {
            try audio.insertTimeRange(CMTimeRange(start: sourceStart, duration: duration), of: source, at: position)
        }
    }

    static func export(composition: AVMutableComposition, video: AVMutableCompositionTrack, audio: AVMutableCompositionTrack,
                       videoDuration: CMTime, audioDuration: CMTime, destinationURL: URL,
                       plan: AudioAssemblyPlan, temporaryDirectory: URL,
                       progress: @escaping @MainActor @Sendable (String, Double?) -> Void) async throws {
        let compVideoTrack = video
        let compAudioTrack = audio
        let desiredFileType = destinationURL.pathExtension.lowercased() == "mov" ? AVFileType.mov : AVFileType.mp4

        var exportAsset: AVAsset = composition
        let convertedAudioToAAC = plan.method == .aac

        if !convertedAudioToAAC {
            await MainActor.run { progress(plan.description, 0.75) }
            try await AudioTimelineNormalizer.normalize(in: compAudioTrack, plan: plan, temporaryDirectory: temporaryDirectory)
            try await OriginalAudioGapMaterializer.fillGaps(in: compAudioTrack, temporaryDirectory: temporaryDirectory)
            guard let probe = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
                  probe.supportedFileTypes.contains(desiredFileType) else {
                throw AudioMuxError.originalAudioNotSupported
            }
        }

        if convertedAudioToAAC {
            // Encode only the audio, then remux it with the already-encoded video.
            // Using HighestQuality on the combined composition would encode the
            // video again and could reintroduce B-frame/open-GOP preroll.
            await MainActor.run { progress(L10n.text("Encoding AAC Audio..."), 0.76) }

            let audioOnlyComposition = AVMutableComposition()
            guard let audioOnlyTrack = audioOnlyComposition.addMutableTrack(
                withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ) else {
                throw AssemblerError.audioInputFailed
            }
            try audioOnlyTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: audioDuration),
                of: compAudioTrack,
                at: .zero
            )
            // Give the AAC encoder enough real silent samples to absorb its fixed
            // packet priming/padding. Empty composition ranges are omitted by an
            // audio-only export, so create a tiny PCM tail explicitly.
            let silenceURL = temporaryDirectory.appendingPathComponent("aac-tail.caf")
            let silenceSeconds = 0.25
            let silenceSampleRate = 48_000.0
            guard let silenceFormat = AVAudioFormat(
                standardFormatWithSampleRate: silenceSampleRate,
                channels: 2
            ) else {
                throw AssemblerError.audioInputFailed
            }
            let silenceFrameCount = AVAudioFrameCount(silenceSeconds * silenceSampleRate)
            do {
                let silenceFile = try AVAudioFile(
                    forWriting: silenceURL,
                    settings: silenceFormat.settings
                )
                guard let silenceBuffer = AVAudioPCMBuffer(
                    pcmFormat: silenceFormat,
                    frameCapacity: silenceFrameCount
                ) else {
                    throw AssemblerError.audioInputFailed
                }
                silenceBuffer.frameLength = silenceFrameCount
                if let channels = silenceBuffer.floatChannelData {
                    for channel in 0..<Int(silenceFormat.channelCount) {
                        channels[channel].initialize(
                            repeating: 0,
                            count: Int(silenceFrameCount)
                        )
                    }
                }
                try silenceFile.write(from: silenceBuffer)
            }
            let silenceAsset = AVURLAsset(url: silenceURL)
            guard let silenceTrack = try await silenceAsset.loadTracks(withMediaType: .audio).first else {
                throw AssemblerError.audioInputFailed
            }
            try audioOnlyTrack.insertTimeRange(
                CMTimeRange(
                    start: .zero,
                    duration: CMTime(seconds: silenceSeconds, preferredTimescale: RenderTimelinePlan.timeScale)
                ),
                of: silenceTrack,
                at: audioDuration
            )

            let aacURL = temporaryDirectory.appendingPathComponent("album-audio.m4a")
            try? FileManager.default.removeItem(at: aacURL)
            guard let audioExport = AVAssetExportSession(
                asset: audioOnlyComposition,
                presetName: AVAssetExportPresetAppleM4A
            ) else {
                throw AssemblerError.audioInputFailed
            }
            audioExport.shouldOptimizeForNetworkUse = true
            try await exportCancellably(audioExport, to: aacURL, as: .m4a)

            let aacAsset = AVURLAsset(url: aacURL)
            guard let aacTrack = try await aacAsset.loadTracks(withMediaType: .audio).first else {
                throw AssemblerError.audioInputFailed
            }
            let aacTimeRange = try await aacTrack.load(.timeRange)
            let aacFormatDescriptions = try await aacTrack.load(.formatDescriptions)
            let aacSampleRate = aacFormatDescriptions.first
                .flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mSampleRate }
                ?? 44_100
            let aacTrimAllowance = CMTime(
                seconds: 2_048 / aacSampleRate,
                preferredTimescale: RenderTimelinePlan.timeScale
            )
            let muxComposition = AVMutableComposition()
            guard let muxVideoTrack = muxComposition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ), let muxAudioTrack = muxComposition.addMutableTrack(
                withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ) else {
                throw AssemblerError.writerInitializationFailed
            }
            try muxVideoTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: videoDuration),
                of: compVideoTrack,
                at: .zero
            )
            let requestedAACDuration = CMTimeAdd(audioDuration, aacTrimAllowance)
            let availableAACDuration = CMTimeMinimum(aacTimeRange.duration, requestedAACDuration)
            try muxAudioTrack.insertTimeRange(
                CMTimeRange(start: aacTimeRange.start, duration: availableAACDuration),
                of: aacTrack,
                at: .zero
            )
            if CMTimeCompare(availableAACDuration, audioDuration) < 0 {
                // AAC works in fixed-size sample packets and can report a slightly
                // shorter tail after encoder priming is removed. Preserve the album
                // timeline with a tiny silent tail instead of shortening the video.
                muxAudioTrack.insertEmptyTimeRange(
                    CMTimeRange(
                        start: availableAACDuration,
                        duration: CMTimeSubtract(audioDuration, availableAACDuration)
                    )
                )
            }
            exportAsset = muxComposition
        }

        guard let exportSession = AVAssetExportSession(
            asset: exportAsset,
            presetName: AVAssetExportPresetPassthrough
        ) else {
            throw AssemblerError.writerInitializationFailed
        }

        guard exportSession.supportedFileTypes.contains(desiredFileType) else {
            throw AudioMuxError.originalAudioNotSupported
        }

        exportSession.shouldOptimizeForNetworkUse = false

        try await exportCancellably(exportSession, to: destinationURL, as: desiredFileType)

        await MainActor.run { progress(L10n.text("Done!"), 0.98) }
    }

    private static func exportCancellably(_ session: AVAssetExportSession, to url: URL, as fileType: AVFileType) async throws {
        try Task.checkCancellation()
        do {
            // The SDK's actor-aware async API handles cancellation, including
            // its back-deployed implementation on macOS 14.
            try await session.export(to: url, as: fileType)
        } catch {
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
    }


}


/// A MOV empty edit is not a portable substitute for silent audio samples.
/// Replace only empty audio segments; the original music and encoded video stay
/// passthrough. Runs in the shared mux, so both rendering engines use this policy.
enum OriginalAudioGapMaterializer {
    static func fillGaps(in audio: AVMutableCompositionTrack, temporaryDirectory: URL) async throws {
        let segments = audio.segments ?? []
        let gaps = segments.filter { $0.isEmpty && CMTimeCompare($0.timeMapping.target.duration, .zero) > 0 }
        guard !gaps.isEmpty else { return }
        try Task.checkCancellation()

        let descriptions = try await audio.load(.formatDescriptions)
        guard let description = descriptions.first,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              asbd.mSampleRate.isFinite, asbd.mSampleRate > 0,
              asbd.mChannelsPerFrame > 0,
              (asbd.mFormatID == kAudioFormatLinearPCM && asbd.mBitsPerChannel >= 8) ||
                (asbd.mFormatID == kAudioFormatAppleLossless && alacBitDepth(asbd) != nil),
              descriptions.allSatisfy({ candidate in
                  guard let other = CMAudioFormatDescriptionGetStreamBasicDescription(candidate)?.pointee else { return false }
                  return sameFormat(asbd, other)
              }) else {
            // Lossy codecs need their own priming/trimming policy. Do not silently
            // transcode Original Audio or rely on a player's edit-list policy.
            throw AudioMuxError.originalAudioGapNotSupported
        }

        if asbd.mFormatID == kAudioFormatAppleLossless {
            try await validateALACCuts(segments, format: asbd)
        }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let longest = gaps.max { CMTimeCompare($0.timeMapping.target.duration, $1.timeMapping.target.duration) < 0 }!.timeMapping.target.duration
        var settings = format.settings
        let isALAC = asbd.mFormatID == kAudioFormatAppleLossless
        if let bits = alacBitDepth(asbd) {
            // ALAC stores source precision in flags; settings omits the hint.
            settings[AVEncoderBitDepthHintKey] = bits
        }
        var silenceByFrames: [Int64: (url: URL, trackID: CMPersistentTrackID)] = [:]
        var filled = segments
        for (index, segment) in segments.enumerated() where segment.isEmpty && CMTimeCompare(segment.timeMapping.target.duration, .zero) > 0 {
            // PCM can trim the longest file sample by sample. ALAC needs a whole
            // file for each distinct gap, including its final partial packet.
            let duration = isALAC ? segment.timeMapping.target.duration : longest
            let frames = try silenceFrameCount(duration: duration, sampleRate: asbd.mSampleRate)
            if silenceByFrames[frames] == nil {
                let url = temporaryDirectory.appendingPathComponent("original-audio-silence-\(frames).caf")
                try writeSilence(to: url, settings: settings, channels: asbd.mChannelsPerFrame, frames: frames)
                let asset = AVURLAsset(url: url)
                guard let track = try await asset.loadTracks(withMediaType: .audio).first,
                      let description = try await track.load(.formatDescriptions).first,
                      let actual = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                      sameFormat(asbd, actual) else { throw AudioMuxError.originalAudioGapNotSupported }
                silenceByFrames[frames] = (url, track.trackID)
            }
            let silence = silenceByFrames[frames]!
            filled[index] = AVCompositionTrackSegment(url: silence.url, trackID: silence.trackID,
                sourceTimeRange: CMTimeRange(start: .zero, duration: segment.timeMapping.target.duration),
                targetTimeRange: segment.timeMapping.target)
        }
        try audio.validateSegments(filled)
        audio.segments = filled
    }

    private static func silenceFrameCount(duration: CMTime, sampleRate: Double) throws -> Int64 {
        let approximate = duration.seconds * sampleRate
        guard approximate.isFinite, approximate > 0, approximate < Double(Int64.max) else {
            throw RenderTimelineError.excessiveDuration
        }
        if sampleRate.rounded() == sampleRate, sampleRate <= Double(Int32.max) {
            // Rational conversion avoids ceil(6576.000000000001) adding a sample.
            return CMTimeConvertScale(duration, timescale: CMTimeScale(sampleRate), method: .roundAwayFromZero).value
        }
        return Int64(ceil(approximate))
    }

    private static func alacBitDepth(_ format: AudioStreamBasicDescription) -> Int? {
        guard format.mFormatID == kAudioFormatAppleLossless else { return nil }
        switch format.mFormatFlags {
        case kAppleLosslessFormatFlag_16BitSourceData: return 16
        case kAppleLosslessFormatFlag_20BitSourceData: return 20
        case kAppleLosslessFormatFlag_24BitSourceData: return 24
        case kAppleLosslessFormatFlag_32BitSourceData: return 32
        default: return nil
        }
    }

    /// Whole ALAC files carry their final partial packet's valid sample count.
    /// Arbitrary cuts through a packet can leak samples in non-Apple decoders;
    /// do not hide that by rounding the requested cut or re-encoding the music.
    private static func validateALACCuts(_ segments: [AVCompositionTrackSegment], format: AudioStreamBasicDescription) async throws {
        guard format.mSampleRate.rounded() == format.mSampleRate,
              format.mSampleRate <= Double(Int32.max), format.mFramesPerPacket > 0 else {
            throw AudioMuxError.originalALACCutNotSupported
        }
        let rate = CMTimeScale(format.mSampleRate)
        let packetFrames = Int64(format.mFramesPerPacket)
        for segment in segments where !segment.isEmpty {
            try Task.checkCancellation()
            let range = segment.timeMapping.source
            let start = CMTimeConvertScale(range.start, timescale: rate, method: .roundHalfAwayFromZero).value
            let endTime = CMTimeRangeGetEnd(range)
            let end = CMTimeConvertScale(endTime, timescale: rate, method: .roundHalfAwayFromZero).value
            guard start % packetFrames == 0 else { throw AudioMuxError.originalALACCutNotSupported }
            if end % packetFrames == 0 { continue }
            guard let url = segment.sourceURL else { throw AudioMuxError.originalALACCutNotSupported }
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first(where: { $0.trackID == segment.sourceTrackID }) else {
                throw AudioMuxError.originalALACCutNotSupported
            }
            let sourceEnd = CMTimeRangeGetEnd(try await source.load(.timeRange))
            guard abs(CMTimeSubtract(endTime, sourceEnd).seconds) * format.mSampleRate < 0.5 else {
                throw AudioMuxError.originalALACCutNotSupported
            }
        }
    }

    private static func sameFormat(_ a: AudioStreamBasicDescription, _ b: AudioStreamBasicDescription) -> Bool {
        a.mFormatID == b.mFormatID && a.mSampleRate == b.mSampleRate && a.mFormatFlags == b.mFormatFlags &&
        a.mBytesPerPacket == b.mBytesPerPacket && a.mFramesPerPacket == b.mFramesPerPacket &&
        a.mBytesPerFrame == b.mBytesPerFrame && a.mChannelsPerFrame == b.mChannelsPerFrame &&
        a.mBitsPerChannel == b.mBitsPerChannel
    }

    private static func writeSilence(to url: URL, settings: [String: Any],
                                     channels: AVAudioChannelCount, frames: Int64) throws {
        let file = try AVAudioFile(forWriting: url, settings: settings,
                                  commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096),
              let data = buffer.floatChannelData else { throw AssemblerError.audioInputFailed }
        for channel in 0..<Int(channels) { data[channel].initialize(repeating: 0, count: 4096) }
        var remaining = frames
        while remaining > 0 {
            try Task.checkCancellation()
            buffer.frameLength = AVAudioFrameCount(min(4096, remaining))
            try file.write(from: buffer)
            remaining -= Int64(buffer.frameLength)
        }
    }
}
