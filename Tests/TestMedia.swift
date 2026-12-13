import Foundation

enum TestMedia {
    private final class BundleMarker {}

    // Xcode packages the track in the test bundle. Standalone runners read the checkout.
    static var neonPulse: URL {
        let bundle = Bundle(for: BundleMarker.self)
        if let track = bundle.url(forResource: "01_Neon_Pulse", withExtension: "mp3") {
            return track
        }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Standard_MP3_Album/01_Neon_Pulse.mp3")
    }
}
