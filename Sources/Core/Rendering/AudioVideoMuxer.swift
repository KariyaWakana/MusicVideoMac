import Foundation
import AVFoundation

enum AudioMuxError: LocalizedError {
    case originalAudioNotSupported
    var errorDescription: String? {
        L10n.text("The selected container cannot preserve the original audio. Choose MOV or explicitly select AAC, then export again. No audio conversion was performed.")
    }
}

/// Shared final mux: video is never re-encoded, and original-audio mode never
/// silently falls back to AAC. AAC packet trimming is checked against the plan
/// after export; a sub-frame duration tolerance does not replace listening tests.
enum AudioVideoMuxer {
    static func export(composition: AVMutableComposition, video: AVMutableCompositionTrack, audio: AVMutableCompositionTrack,
                       videoDuration: CMTime, audioDuration: CMTime, destinationURL: URL,
                       quality: RenderConfiguration.AudioQuality, temporaryDirectory: URL,
                       progress: @escaping @MainActor @Sendable (String, Double?) -> Void) async throws {
        let compVideoTrack = video
        let compAudioTrack = audio
        let desiredFileType = destinationURL.pathExtension.lowercased() == "mov" ? AVFileType.mov : AVFileType.mp4

        var exportAsset: AVAsset = composition
        let convertedAudioToAAC = quality == .aac

        if quality == .lossless {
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
            audioExport.outputURL = aacURL
            audioExport.outputFileType = .m4a
            audioExport.shouldOptimizeForNetworkUse = true
            try await exportCancellably(audioExport)
            guard audioExport.status == .completed else {
                throw audioExport.error ?? AssemblerError.audioInputFailed
            }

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

        exportSession.outputURL = destinationURL
        exportSession.outputFileType = desiredFileType
        exportSession.shouldOptimizeForNetworkUse = false

        try await exportCancellably(exportSession)

        if exportSession.status != .completed {
            throw exportSession.error ?? AssemblerError.writerInitializationFailed
        }

        await MainActor.run { progress(L10n.text("Done!"), 0.98) }
    }

    private static func exportCancellably(_ session: AVAssetExportSession) async throws {
        try Task.checkCancellation()
        await withTaskCancellationHandler {
            await session.export()
        } onCancel: {
            session.cancelExport()
        }
        try Task.checkCancellation()
    }


}
