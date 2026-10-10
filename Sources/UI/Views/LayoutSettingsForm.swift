import SwiftUI

struct LayoutSettingsForm: View {
    @Environment(AppViewModel.self) var viewModel
    @Environment(\.finishTextEditing) private var finishTextEditing
    private let scope: AlbumPreferenceScope
    private let previewTrackID: UUID?

    @AppStorage private var layoutMode: String
    @AppStorage private var verticalAlignment: String
    @AppStorage private var metadataPosition: String
    @AppStorage private var isCompilation: Bool
    @AppStorage private var trackNumberStyle: Int
    @AppStorage private var coverScale: Double
    @AppStorage private var discLabelPosition: String
    @AppStorage private var fontFamily: String
    @AppStorage private var customFontName: String
    @AppStorage private var titleFontSize: Double
    @AppStorage private var subtitleFontSize: Double
    @AppStorage private var trackFontSize: Double
    @AppStorage private var useCustomColors: Bool
    @AppStorage private var separateDiscColors: Bool
    @AppStorage private var bgR: Double
    @AppStorage private var bgG: Double
    @AppStorage private var bgB: Double
    @AppStorage private var textR: Double
    @AppStorage private var textG: Double
    @AppStorage private var textB: Double
    @AppStorage private var discTransitionDuration: Double

    @State private var fontPickerDelegate = FontPickerDelegate()
    @State private var isFactoryResetConfirmationPresented = false

    init(scope: AlbumPreferenceScope = .current, previewTrackID: UUID? = nil) {
        self.scope = scope
        self.previewTrackID = previewTrackID
        _layoutMode = AppStorage(wrappedValue: "Left", scope.storageKey("layoutMode"))
        _verticalAlignment = AppStorage(wrappedValue: "Center", scope.storageKey("verticalAlignment"))
        _metadataPosition = AppStorage(wrappedValue: "Top", scope.storageKey("metadataPosition"))
        _isCompilation = AppStorage(wrappedValue: false, scope.storageKey("isCompilation"))
        _trackNumberStyle = AppStorage(wrappedValue: 0, scope.storageKey("trackNumberStyle"))
        _coverScale = AppStorage(wrappedValue: 1.0, scope.storageKey("coverScale"))
        _discLabelPosition = AppStorage(wrappedValue: "Right of Title", scope.storageKey("discLabelPosition"))
        _fontFamily = AppStorage(wrappedValue: "Lexend", scope.storageKey("fontFamily"))
        _customFontName = AppStorage(wrappedValue: "", scope.storageKey("customFontName"))
        _titleFontSize = AppStorage(wrappedValue: 64.0, scope.storageKey("titleFontSize"))
        _subtitleFontSize = AppStorage(wrappedValue: 20.0, scope.storageKey("subtitleFontSize"))
        _trackFontSize = AppStorage(wrappedValue: 24.0, scope.storageKey("trackFontSize"))
        _useCustomColors = AppStorage(wrappedValue: false, scope.storageKey("useCustomColors"))
        _separateDiscColors = AppStorage(wrappedValue: false, scope.storageKey("separateDiscColors"))
        _bgR = AppStorage(wrappedValue: 0.2, scope.storageKey("customBgColorR"))
        _bgG = AppStorage(wrappedValue: 0.2, scope.storageKey("customBgColorG"))
        _bgB = AppStorage(wrappedValue: 0.2, scope.storageKey("customBgColorB"))
        _textR = AppStorage(wrappedValue: 1.0, scope.storageKey("customTextColorR"))
        _textG = AppStorage(wrappedValue: 1.0, scope.storageKey("customTextColorG"))
        _textB = AppStorage(wrappedValue: 1.0, scope.storageKey("customTextColorB"))
        _discTransitionDuration = AppStorage(wrappedValue: 3.0, scope.storageKey("discTransitionDuration"))
    }

    var body: some View {
        // Explicitly read observable dictionaries to ensure the form invalidates when they change
        let _ = viewModel.discBgColors
        let _ = viewModel.discTextColors

        Form {
            Section {
                Picker("Cover Position:", selection: guarded($layoutMode)) {
                    Text("Cover Left").tag("Left")
                    Text("Cover Center (Triptych)").tag("Center")
                    Text("Cover Right").tag("Right")
                }

                Picker("Vertical Alignment:", selection: guarded($verticalAlignment)) {
                    Text("Top").tag("Top")
                    Text("Center").tag("Center")
                    Text("Bottom").tag("Bottom")
                    if layoutMode != "Center" {
                        Text("Split (Space Between)").tag("Split")
                    }
                }
                .onChange(of: layoutMode) { _, newMode in
                    if newMode == "Center" && verticalAlignment == "Split" {
                        verticalAlignment = "Center" // Fallback if Center mode hides Split
                    }
                }

                Picker("Title Position:", selection: guarded($metadataPosition)) {
                    Text(LocalizedStringKey(layoutMode == "Center" ? "Title Above Cover" : "Title Above Tracks")).tag("Top")
                    Text(LocalizedStringKey(layoutMode == "Center" ? "Title Below Cover" : "Title Below Tracks")).tag("Bottom")
                }

                let uniqueDiscs = scope == .current
                    ? Array(Set(viewModel.meta.tracks.map { $0.discNumber ?? 1 })).sorted()
                    : []
                if uniqueDiscs.count > 1 {
                    Picker("Disc Label Position:", selection: guarded($discLabelPosition)) {
                        Text("Right of Title").tag("Right of Title")
                        Text("Left of Title").tag("Left of Title")
                        Text("Subtitle").tag("Subtitle")
                        Text("Above Tracks").tag("Above Tracks")
                        Text("Hidden").tag("Hidden")
                    }
                }
                Toggle("Compilation Album (Show Track Artists)", isOn: guarded($isCompilation))

                Picker("Track Numbers:", selection: guarded($trackNumberStyle)) {
                    Text("None").tag(0)
                    Text("01 02 03").tag(1)
                    Text("1. 2. 3.").tag(2)
                    Text("I II III").tag(3)
                }

                HStack {
                    Label("Cover Scale", systemImage: "photo")
                    Slider(value: guarded($coverScale), in: 0.5...1.5, step: 0.1)
                    Text(L10n.format("%.1fx", coverScale)).frame(width: 40)
                }
            } header: { Text("Layout & Alignment").font(.headline) }

            Section {
                Picker("Font Family:", selection: guarded($fontFamily)) {
                    Text("Lexend").tag("Lexend")
                    Text("System (San Francisco)").tag("System")
                    Text("Helvetica").tag("Helvetica")
                    Text("PingFang SC").tag("PingFang SC")
                    Text("Toppan Bunkyu Gothic").tag("ToppanBunkyuGothic-Regular")
                    Text("Custom...").tag("Custom")
                }

                if fontFamily == "Custom" {
                    HStack {
                        Text(customFontName.isEmpty ? L10n.text("No Font Selected") : customFontName)
                            .foregroundColor(customFontName.isEmpty ? .secondary : .primary)
                        Spacer()
                        Button("Choose Font...") {
                            openFontPanel()
                        }
                    }
                }

                VStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        NumericSlider(title: "Title Size", systemImage: "textformat.size.larger", value: guarded($titleFontSize), range: 20...120, appStorageKey: scope.storageKey("titleFontSize"), defaultValue: 64.0, viewModel: viewModel)
                        if scope == .current && viewModel.isTitleOverflowing(titleFontSize: titleFontSize, subtitleFontSize: subtitleFontSize, trackFontSize: trackFontSize, fontFamily: fontFamily, layoutMode: layoutMode, trackNumberStyle: trackNumberStyle, isCompilation: isCompilation, coverScale: coverScale) {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.yellow)
                                Text("Title may be truncated").font(.caption).foregroundColor(.secondary)
                                Spacer()
                                Button("Auto Fit") {
                                    titleFontSize = viewModel.autoFitTitle(currentSize: titleFontSize, subtitleFontSize: subtitleFontSize, trackFontSize: trackFontSize, fontFamily: fontFamily, layoutMode: layoutMode, trackNumberStyle: trackNumberStyle, isCompilation: isCompilation, coverScale: coverScale)
                                }.font(.caption).buttonStyle(.plain).foregroundColor(.accentColor)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        NumericSlider(title: "Artist Size", systemImage: "textformat.size", value: guarded($subtitleFontSize), range: 20...80, appStorageKey: scope.storageKey("subtitleFontSize"), defaultValue: 20.0, viewModel: viewModel)
                        if scope == .current && viewModel.isSubtitleOverflowing(titleFontSize: titleFontSize, subtitleFontSize: subtitleFontSize, trackFontSize: trackFontSize, fontFamily: fontFamily, layoutMode: layoutMode, trackNumberStyle: trackNumberStyle, isCompilation: isCompilation, coverScale: coverScale) {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.yellow)
                                Text("Artist/Date may be truncated").font(.caption).foregroundColor(.secondary)
                                Spacer()
                                Button("Auto Fit") {
                                    subtitleFontSize = viewModel.autoFitSubtitle(currentSize: subtitleFontSize, titleFontSize: titleFontSize, trackFontSize: trackFontSize, fontFamily: fontFamily, layoutMode: layoutMode, trackNumberStyle: trackNumberStyle, isCompilation: isCompilation, coverScale: coverScale)
                                }.font(.caption).buttonStyle(.plain).foregroundColor(.accentColor)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        NumericSlider(title: "Track Size", systemImage: "textformat.size.smaller", value: guarded($trackFontSize), range: 15...60, appStorageKey: scope.storageKey("trackFontSize"), defaultValue: 24.0, viewModel: viewModel)
                        if scope == .current && viewModel.isTrackOverflowing(titleFontSize: titleFontSize, subtitleFontSize: subtitleFontSize, trackFontSize: trackFontSize, fontFamily: fontFamily, layoutMode: layoutMode, trackNumberStyle: trackNumberStyle, isCompilation: isCompilation, coverScale: coverScale) {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.yellow)
                                Text("Some tracks may be truncated").font(.caption).foregroundColor(.secondary)
                                Spacer()
                                Button("Auto Fit") {
                                    trackFontSize = viewModel.autoFitTracks(currentSize: trackFontSize, titleFontSize: titleFontSize, subtitleFontSize: subtitleFontSize, fontFamily: fontFamily, layoutMode: layoutMode, trackNumberStyle: trackNumberStyle, isCompilation: isCompilation, coverScale: coverScale)
                                }.font(.caption).buttonStyle(.plain).foregroundColor(.accentColor)
                            }
                        }
                    }
                }
            } header: { Text("Typography").font(.headline) }

            Section {
                Toggle("Override Auto Colors", isOn: guarded($useCustomColors))
                if scope == .current {
                    Text(paletteContext).font(.caption).foregroundStyle(.secondary)
                }
                if useCustomColors {
                    let uniqueDiscs = scope == .current
                        ? Array(Set(viewModel.meta.tracks.map { $0.discNumber ?? 1 })).sorted()
                        : []
                    if uniqueDiscs.count > 1 && !viewModel.meta.hasChapterGrouping {
                        Toggle("Separate Colors per Disc", isOn: guarded($separateDiscColors))
                            .padding(.bottom, 8)

                        if separateDiscColors {
                            let targetDisc = viewModel.previewDisc ?? viewModel.activeDisc ?? uniqueDiscs.first ?? 1
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Disc \(targetDisc) Colors").font(.subheadline).foregroundColor(.secondary)
                                discColorControls(disc: targetDisc)
                            }.padding(.leading, 10).padding(.top, 5)
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Global Colors").font(.subheadline).foregroundColor(.secondary)
                                globalColorControls
                            }.padding(.leading, 10).padding(.top, 5)
                        }

                    } else {
                        globalColorControls
                            .padding(.leading, 20).padding(.top, 5)
                    }

                    if scope == .current && viewModel.meta.hasChapterGrouping {
                        Toggle("Separate Colors per Chapter", isOn: Binding(
                            get: { viewModel.meta.separateChapterColors },
                            set: { viewModel.meta.separateChapterColors = $0 }))
                        Text("Chapter mode uses album colors as its parent palette. Disc colors are retained but inactive; chapter overrides take priority.")
                            .font(.caption).foregroundStyle(.secondary)
                        if viewModel.meta.separateChapterColors, let chapter = previewChapter, let trackID = previewTrackID {
                            chapterColorControls(chapter: chapter, trackID: trackID)
                        }
                    }

                }
                if useCustomColors && currentPaletteContrast < 4.5 {
                    Label("This palette has low text contrast. Adjust the colors if needed; track highlighting keeps its opacity difference.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if scope == .current, let cover = viewModel.coverImage {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Recommended cover palettes").font(.subheadline)
                        HStack(spacing: 8) {
                            ForEach(ColorExtractor.recommendedSchemes(from: cover)) { scheme in
                                Button {
                                    if useCustomColors, viewModel.meta.separateChapterColors,
                                       let chapter = previewChapter, let trackID = previewTrackID {
                                        viewModel.chapterColorBinding(chapterID: chapter.id, anchorTrackID: trackID, text: false, requireEnabled: true).wrappedValue = scheme.background.components
                                        viewModel.chapterColorBinding(chapterID: chapter.id, anchorTrackID: trackID, text: true, requireEnabled: true).wrappedValue = scheme.text.components
                                    } else {
                                        let discs = Set(viewModel.meta.tracks.map { $0.discNumber ?? 1 })
                                        let disc = !viewModel.meta.hasChapterGrouping && separateDiscColors && discs.count > 1
                                            ? (viewModel.previewDisc ?? viewModel.activeDisc ?? discs.sorted().first) : nil
                                        viewModel.applyCoverScheme(scheme, disc: disc)
                                    }
                                } label: {
                                    VStack(spacing: 5) {
                                        Text("Aa").font(.title2.bold())
                                        Text(LocalizedStringKey(scheme.id)).font(.caption)
                                            .lineLimit(2).multilineTextAlignment(.center)
                                    }
                                    .foregroundStyle(Color(cgColor: scheme.text.cgColor))
                                    .frame(maxWidth: .infinity, minHeight: 70)
                                    .background(Color(cgColor: scheme.background.cgColor), in: RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary.opacity(0.3)))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text(LocalizedStringKey(scheme.id)))
                            }
                        }
                        Text("Choose a palette to apply it. Your saved and manual colors stay unchanged until you choose.")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.top, 6)
                }
            } header: { Text("Colors").font(.headline) }

            if scope == .defaults || Set(viewModel.meta.tracks.map { $0.discNumber ?? 1 }).count > 1 {
                Section {
                    HStack {
                        Label("Disc Transition Duration", systemImage: "clock.arrow.circlepath")
                        Spacer()
                        Text(L10n.format("%.1f s", discTransitionDuration)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: guarded($discTransitionDuration), in: 0...10, step: 0.5)
                    Text("The disc animation plays during this added silence. 0 adds no silence. Work gaps are edited in Metadata.")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("Transition").font(.headline) }
            }

            Section {
                if scope == .current {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 15) { presetActions }
                            .fixedSize(horizontal: true, vertical: false)
                        VStack(spacing: 10) { presetActions }
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.bottom, 5)
                }

                Button(LocalizedStringKey(scope == .current ? "Factory Reset Current Album" : "Restore Factory Defaults"), role: .destructive) {
                    isFactoryResetConfirmationPresented = true
                }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity, alignment: .center)
            } header: { Text("Presets").font(.headline) }
        }
        .formStyle(.grouped)
        .background(EditingFocusBackground(finishEditing: finishTextEditing))
        .onAppear {
            migrateLegacySettings()
        }
        .onDisappear {
            fontPickerDelegate.onFontSelected = nil
        }
        .confirmationDialog(
            "Restore Factory Settings?",
            isPresented: $isFactoryResetConfirmationPresented
        ) {
            Button("Restore Factory Settings", role: .destructive) {
                restoreFactoryDefaults()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(LocalizedStringKey(scope == .current
                 ? "This replaces the current album's layout, typography, and color settings with factory defaults."
                 : "This replaces the defaults used for newly loaded albums. Existing albums are not changed."))
        }
    }

    private func migrateLegacySettings() {
        if metadataPosition == "Split" {
            verticalAlignment = "Split"
            metadataPosition = "Top"
        }
    }

    @ViewBuilder
    private var presetActions: some View {
        Button("Save Current as Default") { saveAsDefault() }
        Button("Restore Default") { restoreUserDefault() }
    }

    private var previewChapter: AlbumChapter? {
        guard scope == .current, let trackID = previewTrackID,
              let index = viewModel.meta.tracks.firstIndex(where: { $0.id == trackID }) else { return nil }
        return viewModel.meta.chapter(at: index)
    }

    private var paletteContext: String {
        guard useCustomColors else { return L10n.text("Preview palette: automatic from the album cover.") }
        if viewModel.meta.hasChapterGrouping {
            guard let chapter = previewChapter else { return L10n.text("Preview palette: ungrouped tracks inherit album colors. Disc palettes are inactive.") }
            let bg = viewModel.meta.separateChapterColors && chapter.backgroundColor != nil ? L10n.text("chapter override") : L10n.text("album")
            let text = viewModel.meta.separateChapterColors && chapter.textColor != nil ? L10n.text("chapter override") : L10n.text("album")
            return L10n.format("Preview: %@ · Background: %@ · Text: %@. Disc palettes are inactive.", chapter.title, bg, text)
        }
        let discs = Set(viewModel.meta.tracks.map { $0.discNumber ?? 1 })
        if separateDiscColors, discs.count > 1 {
            let disc = viewModel.previewDisc ?? viewModel.activeDisc ?? discs.min() ?? 1
            return L10n.format("Editing Disc %lld. Unset disc colors inherit the album palette.", Int64(disc))
        }
        return L10n.text("Editing the album palette, shared by all tracks.")
    }

    private var currentPaletteContrast: Double {
        var background = [bgR, bgG, bgB]
        var foreground = [textR, textG, textB]
        if scope == .current {
            let discs = Set(viewModel.meta.tracks.map { $0.discNumber ?? 1 })
            if !viewModel.meta.hasChapterGrouping, separateDiscColors, discs.count > 1 {
                background = ColorExtractor.RGB(inheritedAlbumColor(text: false).cgColor)?.components ?? background
                foreground = ColorExtractor.RGB(inheritedAlbumColor(text: true).cgColor)?.components ?? foreground
            }
            if viewModel.meta.separateChapterColors, let chapter = previewChapter {
                background = AlbumMetadata.validColor(chapter.backgroundColor) ?? background
                foreground = AlbumMetadata.validColor(chapter.textColor) ?? foreground
            }
        }
        return ColorExtractor.contrast(.init(background[0], background[1], background[2]), .init(foreground[0], foreground[1], foreground[2]))
    }

    private func chapterColorControls(chapter: AlbumChapter, trackID: UUID) -> some View {
        let background = viewModel.chapterColorBinding(chapterID: chapter.id, anchorTrackID: trackID, text: false, requireEnabled: true)
        let text = viewModel.chapterColorBinding(chapterID: chapter.id, anchorTrackID: trackID, text: true, requireEnabled: true)
        let bg = inheritedAlbumColor(text: false)
        let fg = inheritedAlbumColor(text: true)
        let fallbackBG = [bg.redComponent, bg.greenComponent, bg.blueComponent].map { Double($0) }
        let fallbackFG = [fg.redComponent, fg.greenComponent, fg.blueComponent].map { Double($0) }
        let inheritanceActions = Group {
            Button("Inherit Parent Background") { background.wrappedValue = nil }
                .disabled(background.wrappedValue == nil)
            Button("Inherit Parent Text Color") { text.wrappedValue = nil }
                .disabled(text.wrappedValue == nil)
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text(chapter.title).font(.subheadline).foregroundStyle(.secondary)
            ColorPairView(bgR: colorComponent(background, fallback: fallbackBG, index: 0), bgG: colorComponent(background, fallback: fallbackBG, index: 1), bgB: colorComponent(background, fallback: fallbackBG, index: 2),
                          textR: colorComponent(text, fallback: fallbackFG, index: 0), textG: colorComponent(text, fallback: fallbackFG, index: 1), textB: colorComponent(text, fallback: fallbackFG, index: 2), coverImage: viewModel.coverImage)
            ViewThatFits(in: .horizontal) {
                HStack { inheritanceActions }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { inheritanceActions }
            }.font(.caption)
        }
        .padding(.leading, 10).padding(.top, 5)
        .id("chapter-\(chapter.id)-\(trackID)")
    }

    private func inheritedAlbumColor(text: Bool) -> NSColor {
        if useCustomColors {
            let discs = Set(viewModel.meta.tracks.map { $0.discNumber ?? 1 })
            if !viewModel.meta.hasChapterGrouping, separateDiscColors, discs.count > 1 {
                let disc = viewModel.previewDisc ?? viewModel.activeDisc ?? discs.min() ?? 1
                let colors = text ? viewModel.discTextColors : viewModel.discBgColors
                if let rgb = AlbumMetadata.validColor(colors[String(disc)]) {
                    return NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
                }
            }
            return NSColor(srgbRed: text ? textR : bgR, green: text ? textG : bgG, blue: text ? textB : bgB, alpha: 1)
        }
        let scheme = ColorExtractor.recommendedSchemes(from: viewModel.coverImage).first ?? ColorExtractor.fallback
        return NSColor(cgColor: (text ? scheme.text : scheme.background).cgColor)?.usingColorSpace(.sRGB) ?? (text ? .white : .black)
    }

    private func openFontPanel() {
        let origin = viewModel.sessionID
        fontPickerDelegate.onFontSelected = { fontName in
            guard scope == .defaults || viewModel.sessionID == origin else { return }
            customFontName = fontName
        }
        NSFontManager.shared.target = fontPickerDelegate
        NSFontManager.shared.orderFrontFontPanel(nil)
    }

    private func colorComponent(_ binding: Binding<[Double]?>, fallback: [Double], index: Int) -> Binding<Double> {
        Binding(get: { (AlbumMetadata.validColor(binding.wrappedValue) ?? fallback)[index] }, set: { value in
            var rgb = AlbumMetadata.validColor(binding.wrappedValue) ?? fallback
            rgb[index] = value
            binding.wrappedValue = rgb
        })
    }

    private func discColorControls(disc: Int) -> some View {
        let background = viewModel.discColorBinding(disc: disc, text: false)
        let text = viewModel.discColorBinding(disc: disc, text: true)
        let fallbackBG = [bgR, bgG, bgB]
        let fallbackFG = [textR, textG, textB]
        return ColorPairView(
            bgR: colorComponent(background, fallback: fallbackBG, index: 0), bgG: colorComponent(background, fallback: fallbackBG, index: 1), bgB: colorComponent(background, fallback: fallbackBG, index: 2),
            textR: colorComponent(text, fallback: fallbackFG, index: 0), textG: colorComponent(text, fallback: fallbackFG, index: 1), textB: colorComponent(text, fallback: fallbackFG, index: 2), coverImage: viewModel.coverImage)
            .id("disc-\(disc)")
    }

    private func guarded<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        scope == .current ? viewModel.sessionBinding(binding) : binding
    }

    private var globalColorControls: some View {
        ColorPairView(bgR: guarded($bgR), bgG: guarded($bgG), bgB: guarded($bgB),
                      textR: guarded($textR), textG: guarded($textG), textB: guarded($textB),
                      coverImage: scope == .current ? viewModel.coverImage : nil)
    }


    private func saveAsDefault() {
        AlbumPreferenceStore.saveCurrentAppearanceAsGlobalDefaults()
    }

    private func restoreUserDefault() {
        AlbumPreferenceStore.resetCurrentFromGlobalDefaults()
    }

    private func restoreFactoryDefaults() {
        if scope == .current {
            AlbumPreferenceStore.restoreCurrentFactoryDefaults()
            viewModel.discBgColors.removeAll()
            viewModel.discTextColors.removeAll()
            viewModel.meta.separateChapterColors = false
        } else {
            AlbumPreferenceStore.restoreGlobalFactoryDefaults()
        }
    }
}

class FontPickerDelegate: NSObject {
    var onFontSelected: ((String) -> Void)?

    @objc func changeFont(_ sender: NSFontManager) {
        let newFont = sender.convert(NSFont.systemFont(ofSize: 12))
        // We use fontName (PostScript name) since SwiftUI's Font.custom prefers it.
        onFontSelected?(newFont.fontName)
    }
}

struct ChapterColorControl: View {
    let title: LocalizedStringKey
    @Binding var components: [Double]?
    let inherited: NSColor
    let coverImage: NSImage?

    var body: some View {
        let selection = Binding<NSColor>(get: {
            guard let rgb = AlbumMetadata.validColor(components) else { return inherited }
            return NSColor(srgbRed: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1)
        }, set: { color in
            guard let rgb = color.usingColorSpace(.sRGB), components != nil else { return }
            components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        })
        HStack {
            Toggle(title, isOn: Binding(get: { components != nil }, set: { enabled in
                components = enabled ? [inherited.redComponent, inherited.greenComponent, inherited.blueComponent] : nil
            }))
            Spacer()
            if components != nil {
                if let coverImage {
                    CoverColorPickerButton(image: coverImage) { selection.wrappedValue = $0 }
                }
                MacColorPicker(selection: selection).frame(width: 50, height: 25)
            }
        }
    }
}

struct MacColorPicker: NSViewRepresentable {
    @Binding var selection: NSColor

    func makeNSView(context: Context) -> NSColorWell {
        let colorWell = NSColorWell()
        colorWell.color = selection
        colorWell.target = context.coordinator
        colorWell.action = #selector(Coordinator.colorChanged(_:))
        return colorWell
    }

    func updateNSView(_ nsView: NSColorWell, context: Context) {
        // MUST update coordinator's parent to avoid stale bindings when View is recreated
        context.coordinator.parent = self

        context.coordinator.updateColorWell(nsView)
    }

    static func dismantleNSView(_ nsView: NSColorWell, coordinator: Coordinator) {
        // A removed well must no longer receive changes from the shared panel.
        // Do not close/reorder the panel: another window may now be using it.
        coordinator.invalidate()
        nsView.target = nil
        nsView.action = nil
        nsView.deactivate()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    @MainActor
    class Coordinator: NSObject {
        var parent: MacColorPicker
        private var isApplyingModel = false
        private var isDeliveringSelection = false
        private var isValid = true
        private var pendingSelection: (color: NSColor, binding: Binding<NSColor>)?

        init(_ parent: MacColorPicker) {
            self.parent = parent
        }

        func updateColorWell(_ well: NSColorWell) {
            // RGB bindings write three properties. Never echo an intermediate
            // model value back into an active color panel during its callback.
            guard isValid, !isDeliveringSelection, pendingSelection == nil else { return }
            let color = parent.selection
            guard !well.color.isEqual(color) else { return }
            isApplyingModel = true
            defer { isApplyingModel = false }
            well.color = color
        }

        @objc func colorChanged(_ sender: NSColorWell) {
            guard isValid, !isApplyingModel else { return }
            let wasScheduled = pendingSelection != nil
            // Capture the destination at the time of the action, so a subsequent
            // view update cannot redirect this edit to another album/disc.
            pendingSelection = (sender.color, parent.$selection)
            guard !wasScheduled else { return }
            DispatchQueue.main.async { [weak self] in
                self?.deliverPendingSelection()
            }
        }

        private func deliverPendingSelection() {
            guard isValid, let pending = pendingSelection else { return }
            pendingSelection = nil
            isDeliveringSelection = true
            defer { isDeliveringSelection = false }
            pending.binding.wrappedValue = pending.color
        }

        func invalidate() {
            isValid = false
            pendingSelection = nil
        }
    }
}

struct ColorPairView: View {
    @Binding var bgR: Double
    @Binding var bgG: Double
    @Binding var bgB: Double
    @Binding var textR: Double
    @Binding var textG: Double
    @Binding var textB: Double
    var coverImage: NSImage? = nil

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Background Color")
                Spacer()
                if let coverImage {
                    CoverColorPickerButton(image: coverImage) { color in
                        bgR = color.redComponent
                        bgG = color.greenComponent
                        bgB = color.blueComponent
                    }
                }
                MacColorPicker(selection: Binding(get: {
                    NSColor(red: bgR, green: bgG, blue: bgB, alpha: 1.0)
                }, set: { newColor in
                    if let nsColor = newColor.usingColorSpace(.sRGB) {
                        bgR = Double(nsColor.redComponent)
                        bgG = Double(nsColor.greenComponent)
                        bgB = Double(nsColor.blueComponent)
                    }
                }))
                .frame(width: 50, height: 25)
            }

            Button(action: swapColors) {
                Image(systemName: "arrow.up.arrow.down")
            }
            .buttonStyle(.plain)
            .foregroundColor(.accentColor)
            .help("Swap Background and Text Colors")
            .accessibilityLabel("Swap Background and Text Colors")

            HStack {
                Text("Text Color")
                Spacer()
                if let coverImage {
                    CoverColorPickerButton(image: coverImage) { color in
                        textR = color.redComponent
                        textG = color.greenComponent
                        textB = color.blueComponent
                    }
                }
                MacColorPicker(selection: Binding(get: {
                    NSColor(red: textR, green: textG, blue: textB, alpha: 1.0)
                }, set: { newColor in
                    if let nsColor = newColor.usingColorSpace(.sRGB) {
                        textR = Double(nsColor.redComponent)
                        textG = Double(nsColor.greenComponent)
                        textB = Double(nsColor.blueComponent)
                    }
                }))
                .frame(width: 50, height: 25)
            }
        }
    }

    private func swapColors() {
        let tempR = bgR, tempG = bgG, tempB = bgB
        bgR = textR; bgG = textG; bgB = textB
        textR = tempR; textG = tempG; textB = tempB
    }
}

/// Samples the source image locally; it never starts the system screen magnifier.
struct CoverColorPickerButton: View {
    let image: NSImage
    let onSelect: (NSColor) -> Void
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: "eyedropper")
        }
        .buttonStyle(.borderless)
        .help("Pick Color from Cover")
        .accessibilityLabel("Pick Color from Cover")
        .popover(isPresented: $isPresented) {
            if let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let ratio = min(360.0 / CGFloat(source.width), 360.0 / CGFloat(source.height))
                let displaySize = CGSize(width: CGFloat(source.width) * ratio, height: CGFloat(source.height) * ratio)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Pick Color from Cover").font(.headline)
                    Text("Click a point on the cover to use its color.")
                        .font(.caption).foregroundStyle(.secondary)
                    Image(decorative: source, scale: 1)
                        .resizable()
                        .frame(width: displaySize.width, height: displaySize.height)
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { point in
                            if let color = CoverPixelSampler.color(in: source, at: point, displayedSize: displaySize) {
                                onSelect(color)
                                isPresented = false
                            }
                        }
                    HStack {
                        Spacer()
                        Button("Cancel") { isPresented = false }
                            .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(16)
            }
        }
    }
}

enum CoverPixelSampler {
    static func color(in image: CGImage, at point: CGPoint, displayedSize: CGSize) -> NSColor? {
        guard displayedSize.width > 0, displayedSize.height > 0,
              point.x.isFinite, point.y.isFinite,
              point.x >= 0, point.y >= 0,
              point.x <= displayedSize.width, point.y <= displayedSize.height else { return nil }
        let x = min(image.width - 1, Int(point.x / displayedSize.width * CGFloat(image.width)))
        let y = min(image.height - 1, Int(point.y / displayedSize.height * CGFloat(image.height)))
        guard let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        let rendered = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard rendered, bytes[3] > 0 else { return nil }
        let alpha = CGFloat(bytes[3])
        return NSColor(srgbRed: CGFloat(bytes[0]) / alpha,
                       green: CGFloat(bytes[1]) / alpha,
                       blue: CGFloat(bytes[2]) / alpha, alpha: 1)
    }
}
