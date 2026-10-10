import SwiftUI

struct SettingsView: View {
    @Environment(AppViewModel.self) private var viewModel

    // Defaults copied into each newly loaded album session.
    @AppStorage("albumDefault.videoResolution") private var videoResolution = "1080p"
    @AppStorage("albumDefault.videoFramerate") private var videoFramerate = 30
    @AppStorage("albumDefault.outputFormat") private var outputFormat = "mp4"
    @AppStorage("albumDefault.audioQuality") private var audioQuality = "AAC"

    @AppStorage("albumDefault.layoutMode") private var layoutMode = "Left"
    @AppStorage("albumDefault.verticalAlignment") private var verticalAlignment = "Center"
    @AppStorage("albumDefault.metadataPosition") private var metadataPosition = "Top"
    @AppStorage("albumDefault.isCompilation") private var isCompilation = false
    @AppStorage("albumDefault.trackNumberStyle") private var trackNumberStyle = 0
    @AppStorage("albumDefault.coverScale") private var coverScale = 1.0
    @AppStorage("albumDefault.fontFamily") private var fontFamily = "Lexend"
    @AppStorage("albumDefault.customFontName") private var customFontName = ""
    @AppStorage("albumDefault.titleFontSize") private var titleFontSize = 64.0
    @AppStorage("albumDefault.subtitleFontSize") private var subtitleFontSize = 20.0
    @AppStorage("albumDefault.trackFontSize") private var trackFontSize = 24.0
    @AppStorage("albumDefault.useCustomColors") private var useCustomColors = false
    @AppStorage("albumDefault.customBgColorR") private var bgR = 0.2
    @AppStorage("albumDefault.customBgColorG") private var bgG = 0.2
    @AppStorage("albumDefault.customBgColorB") private var bgB = 0.2
    @AppStorage("albumDefault.customTextColorR") private var textR = 1.0
    @AppStorage("albumDefault.customTextColorG") private var textG = 1.0
    @AppStorage("albumDefault.customTextColorB") private var textB = 1.0
    @AppStorage("albumDefault.discLabelPosition") private var discLabelPosition = "Right of Title"

    // Application-wide performance and hardware settings.
    @AppStorage("hardwareAcceleration") private var hardwareAcceleration = true
    @AppStorage("allowDirectCDReading") private var allowDirectCDReading = false
    @AppStorage("useConstantFrameRate") private var useConstantFrameRate = true
    @AppStorage("vfrBaselineFPS") private var vfrBaselineFPS = 15.0
    @AppStorage("useSegmentAssembly") private var useSegmentAssembly = false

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
                            Text("Original Audio (Passthrough)").tag("Lossless")
                        }
                        .onChange(of: audioQuality) { _, newQuality in
                            if newQuality == "Lossless" {
                                outputFormat = "mov"
                            }
                        }
                    }

                    Section("Performance") {
                        Toggle("Hardware Acceleration (VideoToolbox)", isOn: $hardwareAcceleration)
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
