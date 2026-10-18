import Foundation

/// The UI and auto-fit use the same complete input as frame rendering. No global
/// preference reads, caches or model mutation occur during a measurement.
@MainActor
enum FrameLayoutMeasurement {
    struct Result: Equatable {
        let titleOverflow: Bool
        let subtitleOverflow: Bool
        let trackOverflow: Bool
    }
    enum Component {
        case title, subtitle, tracks
        var sizeKey: WritableKeyPath<FrameViewConfig, Double> {
            switch self {
            case .title: return \.titleFontSize
            case .subtitle: return \.subtitleFontSize
            case .tracks: return \.trackFontSize
            }
        }
        func overflows(_ result: Result) -> Bool {
            switch self {
            case .title: return result.titleOverflow
            case .subtitle: return result.subtitleOverflow
            case .tracks: return result.trackOverflow
            }
        }
    }

    static func measure(meta: AlbumMetadata, config: FrameViewConfig) -> Result {
        let layout = FrameTextLayout(meta: meta, config: config)
        return Result(titleOverflow: layout.titleOverflow, subtitleOverflow: layout.subtitleOverflow,
                      trackOverflow: layout.trackOverflow)
    }

    /// Preserve the existing two-point search and minimum-size behavior.
    static func autoFit(_ component: Component, meta: AlbumMetadata, config: FrameViewConfig) -> Double {
        var candidate = config
        while candidate[keyPath: component.sizeKey] > 10 {
            if !component.overflows(measure(meta: meta, config: candidate)) { break }
            candidate[keyPath: component.sizeKey] -= 2
        }
        return candidate[keyPath: component.sizeKey]
    }
}
