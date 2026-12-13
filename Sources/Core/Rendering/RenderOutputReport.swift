import Foundation
import AVFoundation

/// Observed container/track properties, separate from the requested configuration.
struct RenderOutputReport: Equatable {
    let container: String
    let videoCodec: String
    let width: Int
    let height: Int
    let nominalFrameRate: Double
    let estimatedVideoBitrate: Double
    let audioCodec: String
    let sampleRate: Double
    let channels: Int
    let audioBitsPerChannel: Int?
    let audioDuration: Double
    let videoDuration: Double
    let containerDuration: Double
    let warnings: [String]
    let audioProcessingDescription: String?

    // The encoder input and selected H.264 High profile are 8-bit. This is a
    // pipeline property, not a fabricated bit-depth tag observed in the container.
    var videoPipelineDescription: String { L10n.text("H.264 High · 8-bit SDR pipeline") }
    var summary: String {
        let media = L10n.format("%@ · %@ · %lld×%lld · %.2f fps · %.2f Mb/s\n%@ · %lld Hz · %lld ch · %.3f s",
                    container, videoCodec, Int64(width), Int64(height), nominalFrameRate,
                    estimatedVideoBitrate / 1_000_000, audioCodec, Int64(sampleRate), Int64(channels), containerDuration)
        return media + (audioProcessingDescription.map { "\n" + $0 } ?? "")
    }

    static func inspect(url: URL, configuration: RenderConfiguration, timeline: RenderTimelinePlan, audioPlan: AudioAssemblyPlan? = nil) async throws -> Self {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first,
              let audio = try await asset.loadTracks(withMediaType: .audio).first else { throw AssemblerError.audioInputFailed }
        let size = try await video.load(.naturalSize)
        let fps = try await video.load(.nominalFrameRate)
        let bitrate = try await video.load(.estimatedDataRate)
        let videoRange = try await video.load(.timeRange)
        let audioRange = try await audio.load(.timeRange)
        let containerDuration = try await asset.load(.duration).seconds
        let videoFormats = try await video.load(.formatDescriptions)
        let audioFormats = try await audio.load(.formatDescriptions)
        guard let v = videoFormats.first, let a = audioFormats.first,
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(a)?.pointee else { throw AssemblerError.audioInputFailed }
        let expected = timeline.audioDuration.seconds
        let tolerance = 1 / configuration.frameRate + 0.002
        guard containerDuration.isFinite, videoRange.duration.seconds.isFinite, audioRange.duration.seconds.isFinite,
              abs(containerDuration - timeline.videoDuration.seconds) <= tolerance,
              abs(audioRange.duration.seconds - expected) <= tolerance,
              abs(videoRange.duration.seconds - timeline.videoDuration.seconds) <= tolerance else {
            throw RenderOutputError.timelineMismatch
        }
        var warnings: [String] = []
        if let audioPlan {
            if audioPlan.method == .decodedALAC || audioPlan.method == .decodedPCM {
                let expectedCodec = audioPlan.method == .decodedPCM ? kAudioFormatLinearPCM : kAudioFormatAppleLossless
                guard stream.mFormatID == expectedCodec, stream.mSampleRate == audioPlan.sampleRate,
                      stream.mChannelsPerFrame == audioPlan.channels else { throw RenderOutputError.timelineMismatch }
                let observed = try AudioAssemblyPlan.Format(a)
                guard audioPlan.method == .decodedPCM
                    ? (stream.mFormatFlags & kAudioFormatFlagIsFloat != 0 && Int(stream.mBitsPerChannel) == audioPlan.bitDepth)
                    : observed.integerDepth == audioPlan.bitDepth else { throw RenderOutputError.timelineMismatch }
            }
            warnings += audioPlan.notices
        }
        if configuration.constantFrameRate && abs(Double(fps) - configuration.frameRate) > 0.2 {
            warnings.append(L10n.text("Reported nominal frame rate differs from the requested frame rate; inspect packet timing before uploading."))
        }
        if audioPlan == nil && configuration.audioQuality == .lossless && [kAudioFormatMPEGLayer3, kAudioFormatMPEG4AAC].contains(stream.mFormatID) {
            warnings.append(L10n.text("Original compressed audio was preserved; passthrough does not make a lossy source lossless."))
        }
        return Self(container: url.pathExtension.uppercased(), videoCodec: code(CMFormatDescriptionGetMediaSubType(v)),
                    width: Int(abs(size.width)), height: Int(abs(size.height)), nominalFrameRate: Double(fps),
                    estimatedVideoBitrate: Double(bitrate), audioCodec: code(stream.mFormatID),
                    sampleRate: stream.mSampleRate, channels: Int(stream.mChannelsPerFrame),
                    audioBitsPerChannel: stream.mBitsPerChannel > 0 ? Int(stream.mBitsPerChannel) : nil,
                    audioDuration: audioRange.duration.seconds, videoDuration: videoRange.duration.seconds,
                    containerDuration: containerDuration, warnings: warnings, audioProcessingDescription: audioPlan?.description)
    }

    private static func code(_ value: FourCharCode) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8((value >> $0) & 255) }, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? String(value)
    }
}

enum RenderOutputError: LocalizedError {
    case timelineMismatch
    var errorDescription: String? { L10n.text("The rendered video/audio duration does not match the planned timeline. The original output was not replaced.") }
}
