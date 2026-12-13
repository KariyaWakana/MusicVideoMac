import SwiftUI

struct SettingsView: View {
    @Environment(AppViewModel.self) private var viewModel

    // Defaults copied into each newly loaded album session.
    @AlbumSetting(raw: \.export.resolution, scope: .defaults) private var videoResolution: String
    @AlbumSetting(\.export.frameRate, scope: .defaults) private var videoFramerate: Int
    @AlbumSetting(raw: \.export.container, scope: .defaults) private var outputFormat: String
    @AlbumSetting(raw: \.export.audioQuality, scope: .defaults) private var audioQuality: String

    @AlbumSetting(raw: \.appearance.layout, scope: .defaults) private var layoutMode: String
    @AlbumSetting(raw: \.appearance.verticalAlignment, scope: .defaults) private var verticalAlignment: String
    @AlbumSetting(raw: \.appearance.metadataPosition, scope: .defaults) private var metadataPosition: String
    @AlbumSetting(\.appearance.isCompilation, scope: .defaults) private var isCompilation: Bool
    @AlbumSetting(raw: \.appearance.trackNumbers, scope: .defaults) private var trackNumberStyle: Int
    @AlbumSetting(\.appearance.coverScale, scope: .defaults) private var coverScale: Double
    @AlbumSetting(\.appearance.fontFamily, scope: .defaults) private var fontFamily: String
    @AlbumSetting(\.appearance.customFontName, scope: .defaults) private var customFontName: String
    @AlbumSetting(\.appearance.titleFontSize, scope: .defaults) private var titleFontSize: Double
    @AlbumSetting(\.appearance.subtitleFontSize, scope: .defaults) private var subtitleFontSize: Double
    @AlbumSetting(\.appearance.trackFontSize, scope: .defaults) private var trackFontSize: Double
    @AlbumSetting(\.appearance.useCustomColors, scope: .defaults) private var useCustomColors: Bool
    @AlbumSetting(\.appearance.background.red, scope: .defaults) private var bgR: Double
    @AlbumSetting(\.appearance.background.green, scope: .defaults) private var bgG: Double
    @AlbumSetting(\.appearance.background.blue, scope: .defaults) private var bgB: Double
    @AlbumSetting(\.appearance.text.red, scope: .defaults) private var textR: Double
    @AlbumSetting(\.appearance.text.green, scope: .defaults) private var textG: Double
    @AlbumSetting(\.appearance.text.blue, scope: .defaults) private var textB: Double
    @AlbumSetting(raw: \.appearance.discLabelPosition, scope: .defaults) private var discLabelPosition: String

    // Application-wide performance and hardware settings.
    @AppStorage("hardwareAcceleration") private var hardwareAcceleration = true
    @AppStorage("allowDirectCDReading") private var allowDirectCDReading = false
    @AppStorage("useConstantFrameRate") private var useConstantFrameRate = true
    @AppStorage("vfrBaselineFPS") private var vfrBaselineFPS = 15.0
    @AppStorage("useSegmentAssembly") private var useSegmentAssembly = false
    @AppStorage("useVideoDither") private var useVideoDither = true

    private var previewMeta: AlbumMetadata {
        var metadata = AlbumMetadata()
        metadata.title = L10n.text("Preview Album")
        metadata.artist = L10n.text("Album Artist")
        metadata.year = "2026"
        metadata.genre = L10n.text("Electronic")
        metadata.tracks = [
            Track(title: L10n.text("First Track"), artist: L10n.text("Artist"), filePath: "", duration: 180),
            Track(title: L10n.text("Second Track"), artist: L10n.text("Artist"), filePath: "", duration: 180),
            Track(title: L10n.text("Third Track"), artist: L10n.text("Artist"), filePath: "", duration: 180)
        ]
        return metadata
    }

    private var previewConfig: FrameViewConfig {
        FrameViewConfig(
            layoutMode: layoutMode,
            verticalAlignment: verticalAlignment,
            metadataPosition: metadataPosition,
            isCompilation: isCompilation,
            trackNumberStyle: trackNumberStyle,
            coverScale: coverScale,
            fontFamily: fontFamily,
            customFontName: customFontName,
            titleFontSize: titleFontSize,
            subtitleFontSize: subtitleFontSize,
            trackFontSize: trackFontSize,
            useCustomColors: useCustomColors,
            bgR: bgR,
            bgG: bgG,
            bgB: bgB,
            textR: textR,
            textG: textG,
            textB: textB,
            discLabelPosition: discLabelPosition
        )
    }

    var body: some View {
        TabView {
            ScrollView {
                Form {
                    Section {
                        Text("These defaults are copied into newly loaded albums. A saved .mv_settings.json file overrides them for that album.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Section("Default Video Profile") {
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
                        Picker("Audio Quality:", selection: $audioQuality) {
                            Text("Standard (AAC)").tag("AAC")
                            Text("Preserve Audio Quality (Automatic)").tag("Lossless")
                        }
                        .onChange(of: audioQuality) { _, newQuality in
                            if newQuality == "Lossless" {
                                outputFormat = "mov"
                            }
                        }
                    }

                    Section("Performance") {
                        Toggle("Hardware Acceleration (VideoToolbox)", isOn: $hardwareAcceleration)
                        Toggle("Video Dither", isOn: $useVideoDither)
                        Text("Adds fine noise before encoding to reduce color banding in gradients. Disable to save bitrate; banding may appear after platform recompression.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Toggle("Constant Frame Rate (CFR)", isOn: $useConstantFrameRate)
                        if !useConstantFrameRate {
                            HStack {
                                Text("VFR Static FPS:")
                                Slider(value: $vfrBaselineFPS, in: 1...30, step: 1)
                                Text("\(Int(vfrBaselineFPS))")
                                    .monospacedDigit()
                                    .frame(width: 30, alignment: .trailing)
                            }
                        } else {
                            Toggle("Experimental: Fast Segment Assembly (CFR)", isOn: $useSegmentAssembly)
                        }
                    }

                    Section("Advanced Hardware") {
                        Toggle("Allow Direct CD Reading", isOn: $allowDirectCDReading)
                        Text("Direct rendering from a physical disc is extremely slow and can overheat or lock slot-loading optical drives.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .formStyle(.grouped)
                .padding(20)
            }
            .tabItem {
                Label("General", systemImage: "gearshape")
            }

            VStack(spacing: 0) {
                VStack(spacing: 8) {
                    Text("Default Appearance Preview")
                        .font(.headline)
                        .foregroundStyle(.secondary)

                    FrameView(
                        meta: previewMeta,
                        coverImage: nil,
                        currentTrackIndex: 0,
                        bgColor: Color(NSColor.controlBackgroundColor),
                        scale: 0.24,
                        config: previewConfig
                    )
                    .frame(width: 1920 * 0.24, height: 1080 * 0.24)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .shadow(radius: 8)
                }
                .padding(.top, 16)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
                .background(Color(NSColor.windowBackgroundColor))

                Divider()

                ScrollView {
                    LayoutSettingsForm(scope: .defaults)
                        .environment(viewModel)
                        .padding(20)
                }
            }
            .tabItem {
                Label("Appearance Defaults", systemImage: "paintbrush")
            }
        }
        .frame(minWidth: 600, idealWidth: 640, minHeight: 700, idealHeight: 760)
    }
}
