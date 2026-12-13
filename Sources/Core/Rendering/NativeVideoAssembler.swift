import Foundation
import AVFoundation
import CoreGraphics
import AppKit
import SwiftUI
import VideoToolbox
import CoreImage.CIFilterBuiltins

enum AssemblerError: Error, LocalizedError {
    case writerInitializationFailed
    case videoInputFailed
    case audioInputFailed
    case trackNotFound(String)
    case imageRendererFailed
    case pixelBufferPoolNil
    case cvPixelBufferCreationFailed
    case pixelBufferAppendFailed

    var errorDescription: String? {
        switch self {
        case .writerInitializationFailed: return L10n.text("Failed to initialize AVAssetWriter.")
        case .videoInputFailed: return L10n.text("Failed to setup Video Input.")
        case .audioInputFailed: return L10n.text("Failed to setup Audio Input.")
        case .trackNotFound(let filename): return L10n.format("The audio track ‘%@’ could not be read.", filename)
        case .imageRendererFailed: return L10n.text("ImageRenderer failed to create CGImage.")
        case .pixelBufferPoolNil: return L10n.text("AVAssetWriter pixel buffer pool is nil.")
        case .cvPixelBufferCreationFailed: return L10n.text("CVPixelBufferPoolCreatePixelBuffer failed.")
        case .pixelBufferAppendFailed: return L10n.text("AVAssetWriter rejected a video frame.")
        }
    }
}

class NativeVideoAssembler {

    private static let videoColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let videoDitherContext = CIContext(options: [
        .workingColorSpace: videoColorSpace,
        .outputColorSpace: videoColorSpace
    ])

    static func assemble(meta: AlbumMetadata, coverImage: NSImage?, resolution: String, outputURL: URL, defaultsSuite: String, progress: @escaping @MainActor @Sendable (String, Double?) -> Void, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        // Compatibility entry point for existing callers. Queue callers capture the
        // destination earlier, when the output was approved, and use assembleResult.
        do {
            let destination = try VideoExportDestination(url: outputURL, sourceURLs: meta.tracks.map { URL(fileURLWithPath: $0.filePath) })
            assembleResult(meta: meta, coverImage: coverImage, resolution: resolution, destination: destination,
                           defaultsSuite: defaultsSuite, progress: progress) { result in
                switch result {
                case .success: completion(true)
                case .failure(let error): progress(L10n.format("Error: %@", error.localizedDescription), nil); completion(false)
                }
            }
        } catch {
            Task { @MainActor in progress(L10n.format("Error: %@", error.localizedDescription), nil); completion(false) }
        }
    }

    static func assembleResult(meta: AlbumMetadata, coverImage: NSImage?, resolution: String,
                               destination: VideoExportDestination, defaultsSuite: String,
                               cancellation: RenderCancellation = RenderCancellation(),
                               progress: @escaping @MainActor @Sendable (String, Double?) -> Void,
                               completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void) {
        let defaults = UserDefaults(suiteName: defaultsSuite) ?? .standard
        assembleResult(meta: meta, coverImage: coverImage,
                       configuration: RenderConfiguration(defaults: defaults, resolution: resolution),
                       destination: destination, cancellation: cancellation, progress: progress, completion: completion)
    }

    static func assembleResult(meta: AlbumMetadata, coverImage: NSImage?, configuration: RenderConfiguration,
                               destination: VideoExportDestination,
                               cancellation: RenderCancellation = RenderCancellation(),
                               report: @escaping @MainActor @Sendable (RenderOutputReport) -> Void = { _ in },
                               progress: @escaping @MainActor @Sendable (String, Double?) -> Void,
                               completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void) {
        let task = Task.detached {
            defer { cancellation.finish() }
            do {
                try Task.checkCancellation()
                let transaction = try VideoExportTransaction(destination: destination)
                let renderSize = configuration.resolution.size
                let scale = configuration.resolution.scale

                let timeline = try RenderTimelinePlan(meta: meta, configuration: configuration)
                let audioPlan = try await AudioAssemblyPlan.inspect(meta: meta, timeline: timeline,
                    quality: configuration.audioQuality, destination: destination.url)
                await MainActor.run { progress(audioPlan.description, 0.02) }

                try await performAssembly(meta: meta, coverImage: coverImage, renderSize: renderSize, scale: scale, timeline: timeline, audioPlan: audioPlan, outputURL: transaction.stagedURL, configuration: configuration, progress: progress)
                await MainActor.run { progress(L10n.text("Validating and saving video..."), 0.99) }
                try await transaction.validateVideo()
                let outputReport = try await RenderOutputReport.inspect(url: transaction.stagedURL, configuration: configuration, timeline: timeline, audioPlan: audioPlan)
                try Task.checkCancellation()
                try cancellation.beginCommit()
                try transaction.commit()
                await MainActor.run { report(outputReport); completion(.success(())) }
            } catch {
                print("Native Assembly Error: \(error)")
                await MainActor.run {
                    progress(L10n.format("Error: %@", error.localizedDescription), nil)
                    completion(.failure(error))
                }
            }
        }
        cancellation.attach(task)
    }

    private static func performAssembly(meta: AlbumMetadata, coverImage: NSImage?, renderSize: CGSize, scale: CGFloat, timeline: RenderTimelinePlan, audioPlan: AudioAssemblyPlan, outputURL: URL, configuration: RenderConfiguration, progress: @escaping @MainActor @Sendable (String, Double?) -> Void) async throws {

        let fps = configuration.frameRate
        let useSegmentAssembly = configuration.segmented
        let useCFR = configuration.constantFrameRate

        // Decide the rendering strategy before creating a writer. The segment
        // path owns its own writer and must not leave an unused writer session open.
        if useSegmentAssembly && useCFR {
            try await assembleWithSegments(meta: meta, coverImage: coverImage, destinationURL: outputURL, renderSize: renderSize, scale: scale, fps: fps, configuration: configuration, timeline: timeline, audioPlan: audioPlan, progress: progress)
            return
        }

        let frameConfig = configuration.frame
        let textLayout = await MainActor.run { FrameTextLayout(meta: meta, config: frameConfig) }

        // --- PHASE 1: VIDEO ONLY GENERATION ---
        await MainActor.run { progress(L10n.text("Rendering VFR Video Frames (No Audio)..."), 0.1) }

        let tempVideoURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "_video.mp4")
        defer { try? FileManager.default.removeItem(at: tempVideoURL) }

        let writer = try AVAssetWriter(outputURL: tempVideoURL, fileType: .mp4)
        defer { if writer.status == .writing { writer.cancelWriting() } }

        // Setup Video Input
        let videoSettings = makeVideoSettings(renderSize: renderSize, fps: fps, configuration: configuration)

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false

        let sourcePixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: Int(renderSize.width),
            kCVPixelBufferHeightKey as String: Int(renderSize.height),
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: sourcePixelBufferAttributes)

        guard writer.canAdd(videoInput) else { throw AssemblerError.videoInputFailed }
        writer.add(videoInput)

        guard writer.startWriting() else { throw writer.error ?? AssemblerError.writerInitializationFailed }
        writer.startSession(atSourceTime: .zero)

        let timeScale = RenderTimelinePlan.timeScale

        var currentSeconds: Double = 0.0
        var lastAppendedSeconds: Double = -1.0
        var finalStaticBuffer: CVPixelBuffer?

        for index in meta.tracks.indices {
            try Task.checkCancellation()
            let isLastTrack = (index == meta.tracks.count - 1)
            let item = timeline.items[index]
            let gapSeconds = item.gapDuration.seconds
            let hasGap = gapSeconds > 0
            let entryFrames = item.entryFrames
            let crossfadeFrames = item.crossfadeFrames
            let staticDuration = Double(item.staticFrames) / fps

            // Fade the previous list only after the blank audio has begun.
            for frame in 0..<entryFrames {
                let t = Double(frame) / Double(max(1, entryFrames - 1))
                let image = try await generateCGImage(for: index - 1, nextTrackIndex: index, transitionProgress: t, meta: meta, coverImage: coverImage, size: renderSize, scale: scale, configuration: configuration, textLayout: textLayout)
                let buffer = try createPixelBuffer(for: image, adaptor: adaptor, renderSize: renderSize)
                let pts = CMTime(seconds: currentSeconds, preferredTimescale: timeScale)
                try await appendPixelBuffer(buffer, at: pts, adaptor: adaptor, input: videoInput, writer: writer)
                lastAppendedSeconds = currentSeconds
                currentSeconds += 1.0 / fps
            }

            let staticImage = try await generateCGImage(for: index, meta: meta, coverImage: coverImage, size: renderSize, scale: scale, configuration: configuration, textLayout: textLayout)
            let staticBuffer = try createPixelBuffer(for: staticImage, adaptor: adaptor, renderSize: renderSize)
            finalStaticBuffer = staticBuffer

            let vfrBaselineFPS = configuration.vfrBaselineFPS

            if useCFR {
                // Constant Frame Rate (CFR): use the frame rate selected by the user.
                // Fast approach: We reuse the EXACT SAME static pixel buffer in memory.
                // This skips all rendering/drawing CPU cost and pushes frames straight to the hardware encoder.
                let staticStartFrame = item.videoStartFrame + Int64(entryFrames)
                for frame in 0..<item.staticFrames {
                    // Use the integer frame plan. Floating-point while bounds can
                    // emit an extra frame just before a fractional transition.
                    let pts = timeline.time(frame: staticStartFrame + Int64(frame))
                    let lastPts = CMTime(seconds: lastAppendedSeconds, preferredTimescale: timeScale)

                    if CMTimeCompare(pts, lastPts) > 0 {
                        // INLINE append logic to bypass async/await context switching overhead on the hot path
                        try await waitUntilReady(input: videoInput, writer: writer)
                        guard adaptor.append(staticBuffer, withPresentationTime: pts) else {
                            throw writer.error ?? AssemblerError.pixelBufferAppendFailed
                        }
                        lastAppendedSeconds = pts.seconds
                    }
                }
                currentSeconds = timeline.time(frame: staticStartFrame + Int64(item.staticFrames)).seconds
            } else {
                // Adaptive VFR with baseline FPS to trick platforms into keeping 60fps transitions
                var remainingStatic = staticDuration
                let frameStep = 1.0 / max(1.0, vfrBaselineFPS)
                while remainingStatic > 0 {
                    let step = min(frameStep, remainingStatic)
                    let pts = CMTime(seconds: currentSeconds, preferredTimescale: timeScale)
                    let lastPts = CMTime(seconds: lastAppendedSeconds, preferredTimescale: timeScale)

                    if CMTimeCompare(pts, lastPts) > 0 {
                        // INLINE append logic to bypass async/await context switching overhead
                        try await waitUntilReady(input: videoInput, writer: writer)
                        guard adaptor.append(staticBuffer, withPresentationTime: pts) else {
                            throw writer.error ?? AssemblerError.pixelBufferAppendFailed
                        }
                        lastAppendedSeconds = currentSeconds
                    }
                    currentSeconds += step
                    remainingStatic -= step
                }
            }

            if !isLastTrack {
                let nextIndex = index + 1
                if hasGap {
                    let transitionFrames = item.gapFrames
                    var holdBuffer: CVPixelBuffer?

                    if transitionFrames > 0 {
                        for f in 0..<transitionFrames {
                            await Task.yield()

                            let t = Double(f) / Double(max(1, transitionFrames - 1))
                            let reveal = item.gapUsesReveal
                                ? TrackRevealFrame(outgoing: index, incoming: nextIndex, elapsed: t * gapSeconds, duration: gapSeconds) : nil
                            let buffer: CVPixelBuffer
                            let isHold = reveal.map { $0.elapsed >= $0.fadeOutDuration && $0.elapsed <= $0.duration - $0.fadeInDuration } ?? false
                            if isHold, let cached = holdBuffer { buffer = cached }
                            else {
                                let morphedCG = try await generateCGImage(for: index, nextTrackIndex: nextIndex, transitionProgress: t, isDiscTransition: reveal == nil, meta: meta, coverImage: coverImage, size: renderSize, scale: scale, configuration: configuration, textLayout: textLayout, revealFrame: reveal)
                                buffer = try createPixelBuffer(for: morphedCG, adaptor: adaptor, renderSize: renderSize)
                                if isHold { holdBuffer = buffer }
                            }

                            let pts = CMTime(seconds: currentSeconds, preferredTimescale: timeScale)
                            let lastPts = CMTime(seconds: lastAppendedSeconds, preferredTimescale: timeScale)
                            if CMTimeCompare(pts, lastPts) > 0 {
                                try await appendPixelBuffer(buffer, at: pts, adaptor: adaptor, input: videoInput, writer: writer)
                                lastAppendedSeconds = currentSeconds
                            }
                            currentSeconds += 1.0 / fps
                        }
                    }
                } else if crossfadeFrames > 0 {
                    for f in 0..<crossfadeFrames {
                        // Yield to the main runloop and allow autorelease pools to drain, preventing memory bloat
                        await Task.yield()

                        // Temporal Anti-Aliasing (Motion Blur): Render 2 subframes at 120fps and blend to 60fps
                        let t1 = (Double(f) + 0.0) / Double(crossfadeFrames)
                        let t2 = (Double(f) + 0.5) / Double(crossfadeFrames)

                        let morphedCG1 = try await generateCGImage(for: index, nextTrackIndex: nextIndex, transitionProgress: t1, meta: meta, coverImage: coverImage, size: renderSize, scale: scale, configuration: configuration, textLayout: textLayout)
                        let morphedCG2 = try await generateCGImage(for: index, nextTrackIndex: nextIndex, transitionProgress: t2, meta: meta, coverImage: coverImage, size: renderSize, scale: scale, configuration: configuration, textLayout: textLayout)

                        let blendedBuffer = try createBlendedPixelBuffer(cgImage1: morphedCG1, cgImage2: morphedCG2, adaptor: adaptor, renderSize: renderSize)

                        let pts = CMTime(seconds: currentSeconds, preferredTimescale: timeScale)
                        let lastPts = CMTime(seconds: lastAppendedSeconds, preferredTimescale: timeScale)

                        if CMTimeCompare(pts, lastPts) > 0 {
                            try await appendPixelBuffer(blendedBuffer, at: pts, adaptor: adaptor, input: videoInput, writer: writer)
                            lastAppendedSeconds = currentSeconds
                        }
                        currentSeconds += 1.0 / fps
                    }
                }
            }

            currentSeconds = timeline.time(frame: item.afterGapFrame).seconds

            await MainActor.run {
                progress(L10n.text("Rendering Adaptive VFR Frames..."), 0.1 + 0.6 * (Double(index) / Double(meta.tracks.count)))
            }
        }

        // Even a sub-frame album needs a decodable first sample; include the
        // fractional final audio tail in a complete video frame.
        if currentSeconds < timeline.videoDuration.seconds, let finalStaticBuffer,
           currentSeconds > lastAppendedSeconds {
            try await appendPixelBuffer(finalStaticBuffer, at: CMTime(seconds: currentSeconds, preferredTimescale: timeScale), adaptor: adaptor, input: videoInput, writer: writer)
        }
        writer.endSession(atSourceTime: timeline.videoDuration)
        videoInput.markAsFinished()
        await writer.finishWriting()
        if writer.status == .failed {
            throw writer.error ?? AssemblerError.writerInitializationFailed
        }

        // --- PHASE 2: COMPOSITION ---
        await MainActor.run { progress(L10n.text("Multiplexing Native Audio..."), 0.75) }

        let composition = AVMutableComposition()
        guard let compVideoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let compAudioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw AssemblerError.writerInitializationFailed
        }

        // Load the generated temp video
        let videoAsset = AVURLAsset(url: tempVideoURL)
        if let videoAssetTrack = try await videoAsset.loadTracks(withMediaType: .video).first {
            let vDuration = try await videoAsset.load(.duration)
            try compVideoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: vDuration), of: videoAssetTrack, at: .zero)
        }

        // Sequentially insert all original audio tracks
        for (index, track) in meta.tracks.enumerated() {
            try Task.checkCancellation()
            let audioAsset = AVURLAsset(url: URL(fileURLWithPath: track.filePath))
            guard let audioAssetTrack = try await audioAsset.loadTracks(withMediaType: .audio).first else {
                throw AssemblerError.trackNotFound(URL(fileURLWithPath: track.filePath).lastPathComponent)
            }

            let start = CMTime(seconds: track.audioStartTime, preferredTimescale: timeScale)
            let item = timeline.items[index]
            try await AudioVideoMuxer.insertAudio(from: audioAssetTrack, sourceStart: start,
                duration: item.audioDuration, at: item.audioStart, into: compAudioTrack)
        }

        // --- PHASE 3: EXPORT ---
        await MainActor.run { progress(L10n.text("Exporting Final Video Container..."), 0.85) }

        let muxDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("MVMux-\(UUID())")
        try FileManager.default.createDirectory(at: muxDirectory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: muxDirectory) }
        try await AudioVideoMuxer.export(composition: composition, video: compVideoTrack, audio: compAudioTrack,
                                        videoDuration: timeline.videoDuration, audioDuration: timeline.audioDuration,
                                        destinationURL: outputURL, plan: audioPlan,
                                        temporaryDirectory: muxDirectory, progress: progress)
    }

    // MARK: - Pixel Buffer Helpers

    private static func createPixelBuffer(for cgImage: CGImage, adaptor: AVAssetWriterInputPixelBufferAdaptor, renderSize: CGSize) throws -> CVPixelBuffer {
        return try autoreleasepool {
            guard let pixelBufferPool = adaptor.pixelBufferPool else {
                throw AssemblerError.pixelBufferPoolNil
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pixelBufferPool, &pixelBuffer)

            guard let buffer = pixelBuffer else {
                throw AssemblerError.cvPixelBufferCreationFailed
            }

            CVPixelBufferLockBaseAddress(buffer, [])
            let data = CVPixelBufferGetBaseAddress(buffer)
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

            if let context = CGContext(data: data, width: Int(renderSize.width), height: Int(renderSize.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: colorSpace, bitmapInfo: bitmapInfo) {
                let rect = CGRect(origin: .zero, size: renderSize)
                context.clear(rect)
                context.draw(cgImage, in: rect)
            }
            applyRec709Attachments(to: buffer)
            CVPixelBufferUnlockBaseAddress(buffer, [])

            return buffer
        }
    }

    private static func createBlendedPixelBuffer(cgImage1: CGImage, cgImage2: CGImage, adaptor: AVAssetWriterInputPixelBufferAdaptor, renderSize: CGSize) throws -> CVPixelBuffer {
        return try autoreleasepool {
            guard let pixelBufferPool = adaptor.pixelBufferPool else {
                throw AssemblerError.pixelBufferPoolNil
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pixelBufferPool, &pixelBuffer)

            guard let buffer = pixelBuffer else {
                throw AssemblerError.cvPixelBufferCreationFailed
            }

            CVPixelBufferLockBaseAddress(buffer, [])
            let data = CVPixelBufferGetBaseAddress(buffer)
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

            if let context = CGContext(data: data, width: Int(renderSize.width), height: Int(renderSize.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: colorSpace, bitmapInfo: bitmapInfo) {
                let rect = CGRect(origin: .zero, size: renderSize)
                context.clear(rect)

                // Draw first frame at 100% opacity
                context.draw(cgImage1, in: rect)

                // Draw second frame at 50% opacity to create motion blur / temporal AA
                context.setAlpha(0.5)
                context.draw(cgImage2, in: rect)
            }
            applyRec709Attachments(to: buffer)
            CVPixelBufferUnlockBaseAddress(buffer, [])

            return buffer
        }
    }

    static func makeVideoSettings(renderSize: CGSize, fps: Double, defaults: UserDefaults, independentSegment: Bool = false) -> [String: Any] {
        makeVideoSettings(renderSize: renderSize, fps: fps,
                          configuration: RenderConfiguration(defaults: defaults, resolution: "1080p"), independentSegment: independentSegment)
    }

    static func makeVideoSettings(renderSize: CGSize, fps: Double, configuration: RenderConfiguration, independentSegment: Bool = false) -> [String: Any] {
        let hardwareAcceleration = configuration.hardwareAcceleration
        let pixels = renderSize.width * renderSize.height
        let basePixels = 1920.0 * 1080.0
        let bitrate = Int((pixels / basePixels) * 8_000_000.0)

        var compressionProperties: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: max(1, Int(fps.rounded())),
            AVVideoMaxKeyFrameIntervalKey: max(1, Int(fps.rounded())),
            AVVideoMaxKeyFrameIntervalDurationKey: 1.0,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
        ]

        if independentSegment {
            // Every reusable segment must be independently decodable. Otherwise a
            // passthrough export may carry B-frame preroll from an adjacent animation
            // and expose it to web transcoders as discard samples.
            compressionProperties[AVVideoAllowFrameReorderingKey] = false
            compressionProperties[kVTCompressionPropertyKey_AllowOpenGOP as String] = false
        }

        return [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(renderSize.width),
            AVVideoHeightKey: Int(renderSize.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: compressionProperties,
            AVVideoEncoderSpecificationKey: [
                kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: hardwareAcceleration
            ]
        ]
    }

    private static func applyRec709Attachments(to buffer: CVPixelBuffer) {
        CVBufferSetAttachment(
            buffer,
            kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_ITU_R_709_2,
            .shouldPropagate
        )
        CVBufferSetAttachment(
            buffer,
            kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_ITU_R_709_2,
            .shouldPropagate
        )
        CVBufferSetAttachment(
            buffer,
            kCVImageBufferYCbCrMatrixKey,
            kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            .shouldPropagate
        )
    }

    private static func waitUntilReady(input: AVAssetWriterInput, writer: AVAssetWriter) async throws {
        try Task.checkCancellation()
        while !input.isReadyForMoreMediaData {
            try Task.checkCancellation()
            if writer.status == .failed || writer.status == .cancelled {
                throw writer.error ?? AssemblerError.writerInitializationFailed
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    private static func appendPixelBuffer(_ buffer: CVPixelBuffer, at time: CMTime, adaptor: AVAssetWriterInputPixelBufferAdaptor, input: AVAssetWriterInput, writer: AVAssetWriter) async throws {
        try await waitUntilReady(input: input, writer: writer)
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw writer.error ?? AssemblerError.pixelBufferAppendFailed
        }
    }

    @MainActor
    private static func generateCGImage(for trackIndex: Int, nextTrackIndex: Int? = nil, transitionProgress: Double = 0.0, isDiscTransition: Bool = false, meta: AlbumMetadata, coverImage: NSImage?, size: CGSize, scale: CGFloat, configuration: RenderConfiguration, textLayout: FrameTextLayout, revealFrame: TrackRevealFrame? = nil) throws -> CGImage {
        return try autoreleasepool {
            let frame = configuration.frame
            let bgColor = frame.useCustomColors
                ? Color(red: frame.bgR, green: frame.bgG, blue: frame.bgB)
                : Color(NSColor.windowBackgroundColor)

            let view = FrameView(meta: meta, coverImage: coverImage, currentTrackIndex: trackIndex, nextTrackIndex: nextTrackIndex, transitionProgress: transitionProgress, isDiscTransition: isDiscTransition, bgColor: bgColor, scale: scale, config: textLayout.config, textLayout: textLayout, revealFrame: revealFrame)
                .frame(width: size.width, height: size.height)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1.0 // Real pixel size

            guard let cgImage = renderer.cgImage else {
                throw AssemblerError.imageRendererFailed
            }

            return applyVideoDither(to: cgImage, intensity: Float(configuration.ditherIntensity))
        }
    }

    private static func applyVideoDither(to image: CGImage, intensity: Float) -> CGImage {
        guard intensity > 0 else { return image }

        let input = CIImage(cgImage: image)
        let filter = CIFilter.dither()
        filter.inputImage = input
        filter.intensity = intensity

        guard let output = filter.outputImage?.cropped(to: input.extent),
              let result = videoDitherContext.createCGImage(
                output,
                from: input.extent,
                format: .RGBA8,
                colorSpace: videoColorSpace
              ) else {
            return image
        }
        return result
    }
}
import Foundation
import AVFoundation
import AppKit
import CoreImage

extension NativeVideoAssembler {

    private struct EncodedVideoSegment {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let duration: CMTime
    }

    static func assembleWithSegments(
        meta: AlbumMetadata,
        coverImage: NSImage?,
        destinationURL: URL,
        renderSize: CGSize,
        scale: CGFloat,
        fps: Double,
        configuration: RenderConfiguration,
        timeline: RenderTimelinePlan,
        audioPlan: AudioAssemblyPlan,
        progress: @escaping @MainActor @Sendable (String, Double) -> Void
    ) async throws {

        let timeScale = RenderTimelinePlan.timeScale

        // 1. Each reusable block is encoded into its own closed segment. Keeping a
        // static block physically separate from its following animation prevents a
        // passthrough export from carrying animation preroll into every loop.
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true, attributes: nil)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        await MainActor.run { progress(L10n.text("Generating Independent Video Segments..."), 0.0) }

        let frameConfig = configuration.frame
        let textLayout = await MainActor.run { FrameTextLayout(meta: meta, config: frameConfig) }
        var staticSegments: [Int: EncodedVideoSegment] = [:]
        var trackTransitionSegments: [Int: EncodedVideoSegment] = [:]
        var blankEntrySegments: [Int: EncodedVideoSegment] = [:]
        var discTransitionSegments: [Int: EncodedVideoSegment] = [:]
        var revealGapSegments: [Int: (out: EncodedVideoSegment, hold: EncodedVideoSegment, incoming: EncodedVideoSegment)] = [:]
        let totalSegmentCount = max(1, meta.tracks.count + max(0, meta.tracks.count - 1))
        var completedSegmentCount = 0

        for (index, _) in meta.tracks.enumerated() {
            try Task.checkCancellation()
            let nextIndex = index + 1
            let hasNextTrack = nextIndex < meta.tracks.count
            let item = timeline.items[index]
            let gapSeconds = item.gapDuration.seconds
            let gapFrames = item.gapFrames

            // Adjacent verified blank tracks share one picture and one encoded segment.
            if index > 0, meta.tracks[index].isCoverOnly, meta.tracks[index - 1].isCoverOnly,
               meta.sharesBlankInterval(index, index - 1) {
                staticSegments[index] = staticSegments[index - 1]
            } else {
                let staticImage = try await generateCGImage(
                    for: index,
                    meta: meta,
                    coverImage: coverImage,
                    size: renderSize,
                    scale: scale,
                    configuration: configuration,
                    textLayout: textLayout
                )
                let staticURL = tempDir.appendingPathComponent("track-\(index)-static.mp4")
                staticSegments[index] = try await encodeIndependentSegment(
                    at: staticURL,
                    frameCount: max(1, Int(fps.rounded())),
                    fps: fps,
                    renderSize: renderSize,
                    configuration: configuration
                ) { _, _ in
                    staticImage
                }
            }
            completedSegmentCount += 1
            let staticProgress = 0.5 * Double(completedSegmentCount) / Double(totalSegmentCount)
            await MainActor.run {
                progress(L10n.text("Building Independent Video Segments..."), staticProgress)
            }

            if hasNextTrack, gapFrames > 0, item.gapUsesReveal {
                // Encode only the two short fades and one reusable still second.
                // A long wait must not become minutes of independently rendered frames.
                let fadeFrames = min(max(1, Int(fps.rounded())), gapFrames / 2)
                func encodeReveal(_ name: String, frames: Int, start: Double, end: Double) async throws -> EncodedVideoSegment {
                    try await encodeIndependentSegment(at: tempDir.appendingPathComponent("reveal-\(index)-\(name).mp4"),
                        frameCount: max(1, frames), fps: fps, renderSize: renderSize, configuration: configuration) { _, t in
                        let reveal = TrackRevealFrame(outgoing: index, incoming: nextIndex,
                            elapsed: start + (end - start) * t, duration: gapSeconds)
                        return try await generateCGImage(for: index, meta: meta, coverImage: coverImage,
                            size: renderSize, scale: scale, configuration: configuration, textLayout: textLayout, revealFrame: reveal)
                    }
                }
                let fade = min(1, gapSeconds / 2)
                let out = try await encodeReveal("out", frames: fadeFrames, start: 0, end: fade)
                let hold = try await encodeReveal("hold", frames: max(1, Int(fps.rounded())), start: gapSeconds / 2, end: gapSeconds / 2)
                let incoming = try await encodeReveal("in", frames: fadeFrames, start: gapSeconds - fade, end: gapSeconds)
                revealGapSegments[index] = (out, hold, incoming)
                continue
            }

            if hasNextTrack && !(meta.sharesBlankInterval(index, nextIndex)) {
                let hasGap = gapSeconds > 0
                let entersBlank = !meta.tracks[index].isCoverOnly && meta.tracks[nextIndex].isCoverOnly
                let transitionFrames = hasGap ? gapFrames
                    : (entersBlank ? timeline.items[nextIndex].entryFrames : item.crossfadeFrames)
                guard transitionFrames > 0 else { continue }
                let transitionURL = tempDir.appendingPathComponent("track-\(index)-transition.mp4")
                let transition = try await encodeIndependentSegment(
                    at: transitionURL,
                    frameCount: transitionFrames,
                    fps: fps,
                    renderSize: renderSize,
                    configuration: configuration
                ) { _, t in
                    try await generateCGImage(
                        for: index,
                        nextTrackIndex: nextIndex,
                        transitionProgress: t,
                        isDiscTransition: hasGap,
                        meta: meta,
                        coverImage: coverImage,
                        size: renderSize,
                        scale: scale,
                        configuration: configuration,
                        textLayout: textLayout
                    )
                }
                if hasGap {
                    discTransitionSegments[index] = transition
                } else if entersBlank {
                    blankEntrySegments[nextIndex] = transition
                } else {
                    trackTransitionSegments[index] = transition
                }
                completedSegmentCount += 1
                let transitionProgress = 0.5 * Double(completedSegmentCount) / Double(totalSegmentCount)
                await MainActor.run {
                    progress(L10n.text("Building Independent Video Segments..."), transitionProgress)
                }
            }
        }

        // 2. Assemble Composition
        await MainActor.run { progress(L10n.text("Assembling Segments Losslessly..."), 0.6) }

        let composition = AVMutableComposition()
        guard let compVideoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let compAudioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw AssemblerError.writerInitializationFailed
        }

        var currentVideoTime = CMTime.zero
        func append(_ segment: EncodedVideoSegment, duration requestedDuration: CMTime? = nil) throws {
            let duration = requestedDuration ?? segment.duration
            guard CMTimeCompare(duration, .zero) > 0 else { return }
            try compVideoTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: duration),
                of: segment.track,
                at: currentVideoTime
            )
            currentVideoTime = CMTimeAdd(currentVideoTime, duration)
        }

        for (index, track) in meta.tracks.enumerated() {
            try Task.checkCancellation()
            let nextIndex = index + 1
            let hasNextTrack = nextIndex < meta.tracks.count
            let item = timeline.items[index]
            let gapSeconds = item.gapDuration.seconds
            let hasGap = gapSeconds > 0
            let audioDuration = item.audioDuration
            let targetTrackVideoEnd = timeline.time(frame: item.videoEndFrame)

            // Keep every internal edit point on the selected frame grid. Arbitrary
            // sub-frame cuts cause nominal 30 fps output to contain 1/60-second
            // packets, which makes web transcoders treat the stream as VFR.
            var transition: EncodedVideoSegment?
            if hasNextTrack {
                transition = hasGap
                    ? discTransitionSegments[index]
                    : trackTransitionSegments[index]
            }

            var visualBudget = CMTimeSubtract(targetTrackVideoEnd, currentVideoTime)
            if CMTimeCompare(visualBudget, .zero) < 0 {
                visualBudget = .zero
            }

            if let entry = blankEntrySegments[index] {
                let entryDuration = CMTimeMinimum(entry.duration, visualBudget)
                if CMTimeCompare(entryDuration, .zero) > 0 {
                    try append(entry, duration: entryDuration)
                    visualBudget = CMTimeSubtract(visualBudget, entryDuration)
                }
            }

            var transitionDuration = CMTime.zero
            if !hasGap, let transition {
                transitionDuration = CMTimeMinimum(transition.duration, visualBudget)
            }
            var staticDuration = CMTimeSubtract(visualBudget, transitionDuration)

            if let staticSegment = staticSegments[index] {
                while CMTimeCompare(staticDuration, staticSegment.duration) >= 0 {
                    try Task.checkCancellation()
                    try append(staticSegment)
                    staticDuration = CMTimeSubtract(staticDuration, staticSegment.duration)
                }
                if CMTimeCompare(staticDuration, .zero) > 0 {
                    try append(staticSegment, duration: staticDuration)
                }
            }

            if let transition, CMTimeCompare(transitionDuration, .zero) > 0 {
                try append(transition, duration: transitionDuration)
            }

            // Audio is authoritative. Round the cumulative END of the gap, not
            // its length independently; otherwise non-frame-aligned gaps drift.
            // The closed encoded segment is merely a source, not an audio clock.
            if hasGap, let reveal = revealGapSegments[index] {
                let visualGap = CMTimeSubtract(timeline.time(frame: item.afterGapFrame), currentVideoTime)
                let frames = max(0, Int((visualGap.seconds * fps).rounded()))
                let edge = CMTime(value: Int64(min(max(1, Int(fps.rounded())), frames / 2)), timescale: CMTimeScale(fps))
                if CMTimeCompare(edge, .zero) > 0 { try append(reveal.out, duration: edge) }
                var hold = CMTimeSubtract(visualGap, CMTimeMultiply(edge, multiplier: 2))
                while CMTimeCompare(hold, reveal.hold.duration) >= 0 {
                    try Task.checkCancellation()
                    try append(reveal.hold)
                    hold = CMTimeSubtract(hold, reveal.hold.duration)
                }
                if CMTimeCompare(hold, .zero) > 0 { try append(reveal.hold, duration: hold) }
                if CMTimeCompare(edge, .zero) > 0 { try append(reveal.incoming, duration: edge) }
            } else if hasGap, let transition {
                let visualGap = CMTimeSubtract(timeline.time(frame: item.afterGapFrame), currentVideoTime)
                try append(transition, duration: visualGap)
            }

            // Insert Audio
            let audioAsset = AVURLAsset(url: URL(fileURLWithPath: track.filePath))
            guard let audioAssetTrack = try await audioAsset.loadTracks(withMediaType: .audio).first else {
                throw AssemblerError.trackNotFound(URL(fileURLWithPath: track.filePath).lastPathComponent)
            }
            let start = CMTime(seconds: track.audioStartTime, preferredTimescale: timeScale)
            if audioDuration.value > 0 {
                try await AudioVideoMuxer.insertAudio(from: audioAssetTrack, sourceStart: start,
                    duration: audioDuration, at: item.audioStart, into: compAudioTrack)
            }

        }

        // End on a complete frame at or just after the audio. The mismatch is always
        // less than one frame, while avoiding a truncated final packet and ensuring
        // the video can never end seconds before the audio.
        let targetVideoDuration = timeline.videoDuration
        let durationComparison = CMTimeCompare(currentVideoTime, targetVideoDuration)
        if durationComparison < 0,
           let finalStaticSegment = staticSegments[meta.tracks.indices.last ?? 0] {
            var remaining = CMTimeSubtract(targetVideoDuration, currentVideoTime)
            while CMTimeCompare(remaining, finalStaticSegment.duration) >= 0 {
                try Task.checkCancellation()
                try append(finalStaticSegment)
                remaining = CMTimeSubtract(remaining, finalStaticSegment.duration)
            }
            if CMTimeCompare(remaining, .zero) > 0 {
                try append(finalStaticSegment, duration: remaining)
            }
        } else if durationComparison > 0 {
            compVideoTrack.removeTimeRange(
                CMTimeRange(
                    start: targetVideoDuration,
                    duration: CMTimeSubtract(currentVideoTime, targetVideoDuration)
                )
            )
            currentVideoTime = targetVideoDuration
        }

        // 3. Export
        await MainActor.run { progress(L10n.text("Exporting Final Video Container..."), 0.8) }

        try await AudioVideoMuxer.export(composition: composition, video: compVideoTrack, audio: compAudioTrack,
                                        videoDuration: currentVideoTime, audioDuration: timeline.audioDuration,
                                        destinationURL: destinationURL, plan: audioPlan,
                                        temporaryDirectory: tempDir, progress: { message, percent in
                                            progress(message, percent ?? 0.8)
                                        })
    }

    private static func encodeIndependentSegment(
        at url: URL,
        frameCount: Int,
        fps: Double,
        renderSize: CGSize,
        configuration: RenderConfiguration,
        frameGenerator: (Int, Double) async throws -> CGImage
    ) async throws -> EncodedVideoSegment {
        try? FileManager.default.removeItem(at: url)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        let frameRateScale = CMTimeScale(max(1, Int(fps.rounded())))
        writer.movieTimeScale = max(600, frameRateScale)

        let videoInput = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: makeVideoSettings(
                renderSize: renderSize,
                fps: fps,
                configuration: configuration,
                independentSegment: true
            )
        )
        videoInput.expectsMediaDataInRealTime = false
        videoInput.mediaTimeScale = frameRateScale

        let sourcePixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: Int(renderSize.width),
            kCVPixelBufferHeightKey as String: Int(renderSize.height),
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVImageBufferColorPrimariesKey as String: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCVImageBufferTransferFunctionKey as String: kCVImageBufferTransferFunction_ITU_R_709_2,
            kCVImageBufferYCbCrMatrixKey as String: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: sourcePixelBufferAttributes
        )

        guard writer.canAdd(videoInput) else { throw AssemblerError.videoInputFailed }
        writer.add(videoInput)
        guard writer.startWriting() else {
            throw writer.error ?? AssemblerError.writerInitializationFailed
        }
        writer.startSession(atSourceTime: .zero)

        let safeFrameCount = max(1, frameCount)
        for frameIndex in 0..<safeFrameCount {
            try Task.checkCancellation()
            await Task.yield()

            let progress = Double(frameIndex) / Double(safeFrameCount)
            let image = try await frameGenerator(frameIndex, progress)
            let buffer = try createPixelBuffer(for: image, adaptor: adaptor, renderSize: renderSize)
            let presentationTime = CMTime(value: Int64(frameIndex), timescale: frameRateScale)
            try await appendPixelBuffer(
                buffer,
                at: presentationTime,
                adaptor: adaptor,
                input: videoInput,
                writer: writer
            )
        }

        videoInput.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? AssemblerError.writerInitializationFailed
        }

        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw AssemblerError.writerInitializationFailed
        }
        let intendedDuration = CMTime(value: Int64(safeFrameCount), timescale: frameRateScale)
        let availableDuration = try await asset.load(.duration)
        guard CMTimeCompare(availableDuration, intendedDuration) >= 0 else {
            throw AssemblerError.writerInitializationFailed
        }

        return EncodedVideoSegment(asset: asset, track: track, duration: intendedDuration)
    }
}
