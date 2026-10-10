import Foundation
import CoreMedia

enum RenderTimelineError: LocalizedError {
    case invalidTrack(Int), emptyAlbum, excessiveDuration
    var errorDescription: String? {
        switch self {
        case .invalidTrack(let index): return L10n.format("Track %lld has an invalid audio range.", Int64(index + 1))
        case .emptyAlbum: return L10n.text("There are no tracks to render.")
        case .excessiveDuration: return L10n.text("The album timeline is too long to render safely.")
        }
    }
}

/// One authoritative audio clock and frame-grid budget for both render engines.
/// Audio is never rounded to video frames; only cumulative visual edit points are.
struct RenderTimelinePlan {
    static let timeScale: CMTimeScale = 600_000
    struct Item {
        let index: Int
        let audioStart: CMTime
        let audioDuration: CMTime
        let audioEnd: CMTime
        let gapDuration: CMTime
        let afterGap: CMTime
        let videoStartFrame: Int64
        let videoEndFrame: Int64
        let afterGapFrame: Int64
        let entryFrames: Int
        let crossfadeFrames: Int
        let gapUsesReveal: Bool
        var gapFrames: Int { Int(afterGapFrame - videoEndFrame) }
        var staticFrames: Int { max(0, Int(videoEndFrame - videoStartFrame) - entryFrames - crossfadeFrames) }
    }
    let items: [Item]
    let frameRate: Double
    let audioDuration: CMTime
    let videoFrameCount: Int64
    var videoDuration: CMTime { time(frame: videoFrameCount) }
    func time(frame: Int64) -> CMTime { CMTime(value: frame, timescale: CMTimeScale(frameRate)) }

    init(meta: AlbumMetadata, configuration: RenderConfiguration) throws {
        guard !meta.tracks.isEmpty else { throw RenderTimelineError.emptyAlbum }
        let fps = configuration.frameRate
        frameRate = fps
        var clock = CMTime.zero
        var prepared: [Item] = []
        for (index, track) in meta.tracks.enumerated() {
            guard track.duration.isFinite, track.duration > 0,
                  track.audioStartTime.isFinite, track.audioStartTime >= 0 else { throw RenderTimelineError.invalidTrack(index) }
            let duration = CMTime(seconds: track.duration, preferredTimescale: Self.timeScale)
            guard duration.isNumeric, duration.value > 0 else { throw RenderTimelineError.invalidTrack(index) }
            let end = CMTimeAdd(clock, duration)
            let gap = CMTime(seconds: meta.gap(after: index, discGap: configuration.discTransitionDuration), preferredTimescale: Self.timeScale)
            let after = CMTimeAdd(end, gap)
            // Bound conversions and allocations, not ordinary long musical waits.
            guard after.isNumeric, after.seconds.isFinite, after.seconds < 10 * 365 * 86_400 else { throw RenderTimelineError.excessiveDuration }
            let startFrame = Int64((clock.seconds * fps).rounded())
            let endFrame = Int64((end.seconds * fps).rounded())
            let afterFrame = Int64((after.seconds * fps).rounded())
            let next = index + 1
            let hasNext = next < meta.tracks.count
            let entersBlank = hasNext && !track.isCoverOnly && meta.tracks[next].isCoverOnly
            let beginsBlank = index > 0 && track.isCoverOnly && !meta.tracks[index - 1].isCoverOnly
            let budget = Int(endFrame - startFrame)
            let entry = beginsBlank ? min(budget, Int((min(1, track.duration / 2) * fps).rounded())) : 0
            let crossfade = hasNext && gap.value == 0 && !entersBlank && !meta.sharesBlankInterval(index, next)
                ? min(max(0, budget - entry), Int((min(1, track.duration / 2) * fps).rounded())) : 0
            // For long waits, only the edges move; colors change on the incoming
            // fade. Explicit fade-through-blank uses the same rule even if short.
            let reveal = hasNext && gap.value > 0 && (gap.seconds > 3 ||
                (meta.boundary(after: index) != .disc && meta.entryTransition(at: next).style == .fadeThroughBlank))
            prepared.append(Item(index: index, audioStart: clock, audioDuration: duration, audioEnd: end,
                                 gapDuration: gap, afterGap: after, videoStartFrame: startFrame,
                                 videoEndFrame: endFrame, afterGapFrame: afterFrame, entryFrames: entry,
                                 crossfadeFrames: crossfade, gapUsesReveal: reveal))
            clock = after
        }
        items = prepared
        audioDuration = clock
        videoFrameCount = Int64((clock.seconds * fps).rounded(.up))
    }
}
