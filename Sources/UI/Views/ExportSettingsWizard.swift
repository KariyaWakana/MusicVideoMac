import SwiftUI

struct ExportSettingsForm: View {
    @AlbumSetting(raw: \.export.resolution) private var videoResolution: String
    @AlbumSetting(\.export.frameRate) private var videoFramerate: Int
    @AlbumSetting(raw: \.export.container) private var outputFormat: String
    @AlbumSetting(raw: \.export.audioQuality) private var audioQuality: String
    
    var body: some View {
        Form {
            Section {
                Picker("Resolution:", selection: $videoResolution) {
                    Text("480p (854x480)").tag("480p")
                    Text("1080p (1920x1080)").tag("1080p")
                    Text("4K (3840x2160)").tag("4K")
                }
                Picker("Framerate:", selection: $videoFramerate) {
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                Picker("Output Format:", selection: $outputFormat) {
                    Text("MP4 (.mp4)").tag("mp4")
                    Text("QuickTime (.mov)").tag("mov")
                }
            } header: { Text("Video Profile").font(.headline) }

            Section {
                Picker("Audio Quality:", selection: $audioQuality) {
                    Text("Standard (AAC)").tag("AAC")
                    Text("Preserve Audio Quality (Automatic)").tag("Lossless")
                }
                .onChange(of: audioQuality) { _, newQuality in
                    if newQuality == "Lossless" {
                        outputFormat = "mov"
                    }
                }
                if audioQuality == "Lossless" {
                    Text("Compatible audio passes through. When decoding is needed, PCM or ALAC avoids another lossy encode. Mixed rates use the highest source rate; mono may be duplicated to stereo. MOV is recommended. Source files are never changed.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } header: { Text("Audio Profile").font(.headline) }
        }
        .formStyle(.grouped)
    }
}
