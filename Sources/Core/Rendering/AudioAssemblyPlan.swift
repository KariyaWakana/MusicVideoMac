import Foundation
import AVFoundation

/// Decide from source formats and the requested timeline, never from filename
/// extensions. The persisted Lossless value means "avoid another lossy encode",
/// not "reject any album that cannot be packet-copied".
struct AudioAssemblyPlan: Sendable {
    enum Method: Sendable { case aac, passthrough, decodedALAC, decodedPCM }
    let method: Method
    let sampleRate: Double
    let channels: UInt32
    let bitDepth: Int
    let channelLayout: Data?
    let containsLossySources: Bool
    let resamples: Bool
    let expandsMono: Bool

    var decodingFormat: AVAudioCommonFormat? {
        switch method {
        case .decodedALAC: return .pcmFormatInt32
        case .decodedPCM: return bitDepth == 64 ? .pcmFormatFloat64 : .pcmFormatFloat32
        default: return nil
        }
    }

    var description: String {
        switch method {
        case .aac: return L10n.text("Audio: AAC encoding selected.")
        case .passthrough: return L10n.text("Audio: original encoding preserved; added waits use real silence.")
        case .decodedALAC: return L10n.text("Audio: compatible ALAC assembly without another lossy encode.")
        case .decodedPCM: return L10n.text("Audio: decoded floating-point PCM; no additional lossy encoding.")
        }
    }

    var notices: [String] {
        var result: [String] = []
        if containsLossySources && method != .aac {
            result.append(L10n.text("Lossy sources remain lossy. Decoding to PCM does not restore information lost in the source."))
        }
        if resamples { result.append(L10n.text("Mixed sample rates were converted to the highest source rate. Resampling changes samples.")) }
        if expandsMono { result.append(L10n.text("Mono tracks were duplicated to stereo; no channels were downmixed.")) }
        return result
    }

    struct Format: Equatable, Sendable {
        let codec: UInt32
        let rate: Double
        let channels: UInt32
        let flags: UInt32
        let bytesPerPacket: UInt32
        let framesPerPacket: UInt32
        let bytesPerFrame: UInt32
        let bits: UInt32
        let layout: Data?
        let cookie: Data?

        init(_ description: CMAudioFormatDescription) throws {
            guard let value = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                  value.mSampleRate.isFinite, value.mSampleRate >= 1,
                  value.mSampleRate <= Double(Int32.max), value.mSampleRate.rounded() == value.mSampleRate,
                  value.mChannelsPerFrame > 0 else { throw AssemblerError.audioInputFailed }
            codec = value.mFormatID; rate = value.mSampleRate; channels = value.mChannelsPerFrame
            flags = value.mFormatFlags; bytesPerPacket = value.mBytesPerPacket
            framesPerPacket = value.mFramesPerPacket; bytesPerFrame = value.mBytesPerFrame; bits = value.mBitsPerChannel
            var size = 0
            layout = CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &size).map { Data(bytes: $0, count: size) }
            size = 0
            cookie = CMAudioFormatDescriptionGetMagicCookie(description, sizeOut: &size).map { Data(bytes: $0, count: size) }
        }

        var integerDepth: Int? {
            if codec == kAudioFormatLinearPCM, flags & kAudioFormatFlagIsFloat == 0,
               [8, 16, 20, 24, 32].contains(bits) { return Int(bits) }
            if codec == kAudioFormatFLAC, [16, 20, 24, 32].contains(bits) { return Int(bits) }
            guard codec == kAudioFormatAppleLossless else { return nil }
            switch flags {
            case kAppleLosslessFormatFlag_16BitSourceData: return 16
            case kAppleLosslessFormatFlag_20BitSourceData: return 20
            case kAppleLosslessFormatFlag_24BitSourceData: return 24
            case kAppleLosslessFormatFlag_32BitSourceData: return 32
            default: return nil
            }
        }
        var isLossy: Bool { ![kAudioFormatLinearPCM, kAudioFormatAppleLossless, kAudioFormatFLAC].contains(codec) }
    }

    static func inspect(meta: AlbumMetadata, timeline: RenderTimelinePlan,
                        quality: RenderConfiguration.AudioQuality, destination: URL) async throws -> Self {
        if quality == .aac {
            return Self(method: .aac, sampleRate: 0, channels: 0, bitDepth: 0, channelLayout: nil,
                        containsLossySources: false, resamples: false, expandsMono: false)
        }
        let hasWaits = timeline.items.contains { CMTimeCompare($0.gapDuration, .zero) > 0 }
        struct Source { let format: Format; let range: CMTimeRange }
        var sources: [String: Source] = [:]
        var formats: [Format] = []
        var requiresDecodeForCut = false
        for track in meta.tracks {
            try Task.checkCancellation()
            let source: Source
            if let cached = sources[track.filePath] { source = cached }
            else {
                let asset = AVURLAsset(url: URL(fileURLWithPath: track.filePath))
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                guard tracks.count == 1, let audio = tracks.first else {
                    throw AssemblerError.trackNotFound(URL(fileURLWithPath: track.filePath).lastPathComponent)
                }
                let descriptions = try await audio.load(.formatDescriptions)
                guard descriptions.count == 1, let description = descriptions.first else { throw AssemblerError.audioInputFailed }
                source = Source(format: try Format(description), range: try await audio.load(.timeRange))
                sources[track.filePath] = source
            }
            formats.append(source.format)
            let format = source.format
            guard source.range.isValid, source.range.duration.seconds.isFinite,
                  track.audioStartTime <= CMTimeRangeGetEnd(source.range).seconds,
                  track.audioStartTime + track.duration <= CMTimeRangeGetEnd(source.range).seconds + 0.1 else {
                throw AssemblerError.trackNotFound(URL(fileURLWithPath: track.filePath).lastPathComponent)
            }
            if format.codec == kAudioFormatAppleLossless {
                let startTime = CMTime(seconds: track.audioStartTime, preferredTimescale: CMTimeScale(format.rate))
                let endTime = CMTime(seconds: track.audioStartTime + track.duration, preferredTimescale: CMTimeScale(format.rate))
                guard startTime.isNumeric, endTime.isNumeric else { throw AssemblerError.audioInputFailed }
                let start = startTime.value, end = endTime.value
                let packet = Int64(format.framesPerPacket)
                let wholeEnd = abs(CMTimeSubtract(endTime, CMTimeRangeGetEnd(source.range)).seconds) * format.rate < 0.5
                if packet == 0 || start % max(1, packet) != 0 || (!wholeEnd && end % max(1, packet) != 0) {
                    requiresDecodeForCut = true
                }
            } else if format.isLossy {
                let whole = track.audioStartTime == 0 && abs(track.duration - source.range.duration.seconds) < 0.001
                requiresDecodeForCut = requiresDecodeForCut || !whole
            }
        }
        guard let first = formats.first else { throw RenderTimelineError.emptyAlbum }
        let rates = Set(formats.map(\.rate)), channelCounts = Set(formats.map(\.channels))
        let maxChannels = formats.map(\.channels).max()!
        // Mono/stereo can be unified without dropping channels. Do not guess a
        // surround downmix or reinterpret different multichannel speaker layouts.
        guard maxChannels <= 2 || (channelCounts.count == 1 && formats.allSatisfy({ $0.layout == first.layout })) else {
            throw AudioAssemblyError.incompatibleChannels
        }
        let homogeneous = formats.allSatisfy { $0 == first }
        let losslessPackets = first.codec == kAudioFormatLinearPCM ||
            (first.codec == kAudioFormatAppleLossless && first.integerDepth != nil)
        let copyableLossy = [kAudioFormatMPEGLayer3, kAudioFormatMPEG4AAC].contains(first.codec)
        let canCopy = homogeneous && !requiresDecodeForCut &&
            (losslessPackets || (copyableLossy && !hasWaits))
        let integers = formats.compactMap(\.integerDepth)
        let method: Method = canCopy ? .passthrough : (integers.count == formats.count ? .decodedALAC : .decodedPCM)
        if destination.pathExtension.lowercased() != "mov" && (method == .decodedPCM || first.codec == kAudioFormatLinearPCM) {
            throw AudioMuxError.originalAudioNotSupported
        }
        // Float PCM preserves decoded lossy samples, including peaks above 0 dBFS.
        // Use 64-bit when mixed with 32-bit integers or an existing float64 source.
        let needs64 = formats.contains { ($0.integerDepth ?? 0) > 24 || ($0.codec == kAudioFormatLinearPCM && $0.bits > 32) ||
            (!$0.isLossy && $0.codec != kAudioFormatLinearPCM && $0.integerDepth == nil) }
        let depth = method == .decodedPCM ? (needs64 ? 64 : 32) : max(16, integers.max() ?? 16)
        let plan = Self(method: method, sampleRate: formats.map(\.rate).max()!, channels: maxChannels, bitDepth: depth,
                    channelLayout: maxChannels > 2 ? first.layout : nil,
                    containsLossySources: formats.contains(where: \.isLossy),
                    resamples: rates.count > 1, expandsMono: channelCounts.count > 1)
        if let commonFormat = plan.decodingFormat {
            for path in sources.keys.sorted() {
                try Task.checkCancellation()
                do {
                    let source = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: commonFormat, interleaved: false)
                    guard source.length > 0 else { throw AssemblerError.audioInputFailed }
                } catch {
                    throw AssemblerError.trackNotFound(URL(fileURLWithPath: path).lastPathComponent)
                }
            }
        }
        return plan
    }
}

enum AudioAssemblyError: LocalizedError {
    case incompatibleChannels
    var errorDescription: String? {
        L10n.text("The album contains incompatible surround channel layouts. No channels were downmixed and no source files were changed.")
    }
}
