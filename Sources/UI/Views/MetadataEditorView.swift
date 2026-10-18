import SwiftUI
import UniformTypeIdentifiers
import PDFKit

private struct ChapterEditorRequest: Identifiable {
    var id: UUID { chapter.id }
    let chapter: AlbumChapter
    let anchorTrackID: UUID
    let isNew: Bool
}

private struct EntryEditorRequest: Identifiable {
    let id: UUID
}

struct EntryTransitionControls: View {
    @Binding var entry: TrackEntryTransition
    let meta: AlbumMetadata
    let anchorTrackID: UUID?
    let coverImage: NSImage?
    var frameConfig = FrameViewConfig(appearance: AlbumPreferences.factory.appearance)
    @State private var previewSeconds = 0.0
    @State var showPreview = false

    private var index: Int? { meta.tracks.firstIndex { $0.id == anchorTrackID } }
    private var blankRange: Range<Int> { index.map { meta.precedingBlankInterval(before: $0) } ?? 0..<0 }
    private var discBoundary: Bool { index.map { $0 > 0 && meta.boundary(after: $0 - 1) == .disc } ?? false }
    private var available: Bool { index.map { $0 > 0 && !meta.tracks[$0].isCoverOnly } ?? false }
    private var blankDuration: Double { blankRange.reduce(0) { $0 + meta.tracks[$1].duration } }
    private var addedSilence: Double {
        guard available, blankRange.isEmpty, !discBoundary else { return 0 }
        return AlbumMetadata.safeChapterGap(entry.addedSilence)
    }
    private var duration: Double { blankDuration + addedSilence }
    private var secondsBinding: Binding<Double> {
        Binding(get: { AlbumMetadata.safeChapterGap(entry.addedSilence) },
                set: { entry.addedSilence = AlbumMetadata.safeChapterGap($0); previewSeconds = 0 })
    }

    var body: some View {
        Section("Enter This Section") {
            Picker("Visual Effect", selection: $entry.style) {
                Text("Standard Transition").tag(TrackEntryTransition.Style.standard)
                Text("Fade Out, Wait, Reveal").tag(TrackEntryTransition.Style.fadeThroughBlank)
            }.disabled(!available || discBoundary)
            if !available {
                Text("There is no preceding interval at this position. No silence will be added.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if discBoundary {
                Text("This position uses the disc transition. No extra section silence will be added.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !blankRange.isEmpty {
                LabeledContent("Wait Source") {
                    if blankRange.allSatisfy({ meta.tracks[$0].detectedBlank }) { Text("Preceding Blank Interval") }
                    else { Text("Preceding Track-List-Hidden Interval") }
                }
                Text("\(blankRange.count) tracks · \(blankDuration, specifier: "%.2f") seconds").monospacedDigit()
                Text("Original audio is preserved. The track list stays hidden during this interval.")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Show Interval Tracks") {
                    ForEach(Array(blankRange), id: \.self) { i in
                        Text("\(physicalTrackNumber(i)). \(meta.tracks[i].title) · \(meta.tracks[i].duration, specifier: "%.2f") s")
                            .font(.caption)
                    }
                }
            } else {
                HStack {
                    Text("Add Silence")
                    Spacer()
                    TextField("Seconds", value: secondsBinding, format: .number.precision(.fractionLength(0...2)))
                        .labelsHidden().textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing).frame(width: 85).monospacedDigit()
                    Text("s").foregroundStyle(.secondary)
                }
                Slider(value: Binding(get: { min(AlbumMetadata.chapterGapSliderRange.upperBound, secondsBinding.wrappedValue) },
                                      set: { secondsBinding.wrappedValue = $0 }),
                       in: AlbumMetadata.chapterGapSliderRange, step: 0.5)
                if entry.style == .fadeThroughBlank && duration == 0 {
                    Text("Enter a positive duration to create a wait. Zero keeps audio continuous.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if available && !discBoundary {
                LabeledContent("Actual Wait") { Text("\(duration, specifier: "%.2f") s").monospacedDigit() }
                LabeledContent("Added Silence") { Text("\(addedSilence, specifier: "%.2f") s").monospacedDigit() }
                if entry.style == .fadeThroughBlank || !blankRange.isEmpty {
                    Text("Fades fit inside the wait, up to one second at each end. Cover and album information remain visible.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if duration > 0 {
                    DisclosureGroup("Preview Transition", isExpanded: $showPreview) {
                        transitionPreview
                        Slider(value: $previewSeconds, in: 0...duration).accessibilityLabel("Transition preview position")
                        HStack {
                            Text("\(min(previewSeconds, duration), specifier: "%.2f") / \(duration, specifier: "%.2f") s")
                                .monospacedDigit()
                            Spacer()
                            Button("Start") { previewSeconds = 0 }
                            Button("End") { previewSeconds = duration }
                        }.font(.caption)
                    }
                }
            }
            Text("Applies only at this track. Continuing the same chapter on another disc does not repeat this entrance.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var previewMeta: AlbumMetadata {
        var result = meta
        if let index { result.tracks[index].entryTransition = entry }
        return result
    }

    private func physicalTrackNumber(_ index: Int) -> Int {
        let disc = meta.tracks[index].discNumber ?? 1
        return meta.tracks.prefix(index).filter { ($0.discNumber ?? 1) == disc }.count + 1
    }

    @ViewBuilder private var transitionPreview: some View {
        if let index {
            previewFrame(for: index).frame(width: 460.8, height: 259.2).clipped()
        }
    }

    private func previewFrame(for index: Int) -> FrameView {
        let source = max(0, (blankRange.isEmpty ? index : blankRange.lowerBound) - 1)
        let seconds = min(duration, max(0, previewSeconds))
        if entry.style == .standard, let first = blankRange.first, let last = blankRange.last {
            let fadeOut = min(1, meta.tracks[first].duration / 2)
            let fadeIn = min(1, meta.tracks[last].duration / 2)
            let current: Int
            let next: Int?
            let progress: Double
            if fadeOut > 0 && seconds < fadeOut {
                current = source; next = first; progress = seconds / fadeOut
            } else if fadeIn > 0 && seconds > duration - fadeIn {
                current = last; next = index; progress = (seconds - duration + fadeIn) / fadeIn
            } else {
                var remaining = seconds
                var blank = first
                while blank < last && remaining >= meta.tracks[blank].duration {
                    remaining -= meta.tracks[blank].duration
                    blank += 1
                }
                current = blank; next = nil; progress = 0
            }
            return FrameView(meta: previewMeta, coverImage: coverImage, currentTrackIndex: current,
                nextTrackIndex: next, transitionProgress: progress, bgColor: .black, scale: 0.24, config: frameConfig)
        }
        let hasOutgoing = (blankRange.isEmpty || blankRange.lowerBound > 0)
            && (meta.tracks[source].discNumber ?? 1) == (meta.tracks[index].discNumber ?? 1)
        let outgoing = hasOutgoing ? source : index
        let reveal = entry.style == .fadeThroughBlank
            ? TrackRevealFrame(outgoing: outgoing, incoming: index, elapsed: seconds, duration: duration,
                fadeOut: hasOutgoing ? blankRange.first.map { min(1, meta.tracks[$0].duration / 2) } : 0,
                fadeIn: blankRange.last.map { min(1, meta.tracks[$0].duration / 2) }) : nil
        return FrameView(meta: previewMeta, coverImage: coverImage, currentTrackIndex: source, nextTrackIndex: index,
            transitionProgress: seconds / duration, isDiscTransition: reveal == nil,
            bgColor: .black, scale: 0.24, config: frameConfig, revealFrame: reveal)
    }

}

private struct TrackEntryEditor: View {
    @State var entry: TrackEntryTransition
    let meta: AlbumMetadata
    let trackID: UUID
    let coverImage: NSImage?
    let frameConfig: FrameViewConfig
    let onSave: (TrackEntryTransition) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack {
            Text("Enter This Section").font(.title2.bold()).padding(.top)
            Form {
                EntryTransitionControls(entry: $entry, meta: meta, anchorTrackID: trackID, coverImage: coverImage, frameConfig: frameConfig)
            }.formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { onSave(entry); dismiss() }.keyboardShortcut(.defaultAction)
            }.padding()
        }.frame(width: 550, height: 650)
    }
}

// Edit a value snapshot. Color-panel callbacks can mutate only this draft;
// the parent validates album/track identity before applying it.
struct ChapterSettingsEditor: View {
    @State var chapter: AlbumChapter
    @State var entry = TrackEntryTransition()
    var context = AlbumMetadata()
    var frameConfig = FrameViewConfig(appearance: AlbumPreferences.factory.appearance)
    var anchorTrackID: UUID? = nil
    var onSaveEntry: ((TrackEntryTransition) -> Void)? = nil
    let coverImage: NSImage?
    let inheritedBackground: NSColor
    let inheritedText: NSColor
    let canDelete: Bool
    let onSave: (AlbumChapter) -> Void
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Text("Work / Chapter").font(.title2.bold()).padding()
            Form {
                Section {
                    TextField("Work / Chapter Title", text: $chapter.title, axis: .vertical).lineLimit(1...3)
                    TextField("Composer / Description (Optional)", text: Binding(
                        get: { chapter.subtitle ?? "" }, set: { chapter.subtitle = $0.isEmpty ? nil : $0 }), axis: .vertical).lineLimit(1...3)
                    Text("A work can span discs. Movements remain tracks; numbering follows the physical disc.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                EntryTransitionControls(entry: $entry, meta: previewContext, anchorTrackID: anchorTrackID, coverImage: coverImage, frameConfig: frameConfig)
                Section("Colors") {
                    chapterColorControl("Override Work Background", components: $chapter.backgroundColor, inherited: inheritedBackground)
                    chapterColorControl("Override Work Text Color", components: $chapter.textColor, inherited: inheritedText)
                    Text("Chapters inherit album colors. Disc palettes are retained but inactive while chapter grouping is used.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.formStyle(.grouped)
            HStack {
                if canDelete {
                    Button("Remove Work Grouping", role: .destructive) { onDelete(); dismiss() }
                        .help("Removes this group across all discs, without deleting audio or tracks.")
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    chapter.title = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    onSave(chapter); onSaveEntry?(entry); dismiss()
                }.keyboardShortcut(.defaultAction).appPrimaryActionStyle()
                    .disabled(chapter.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding()
        }.frame(width: 550, height: 700)
    }

    private var previewContext: AlbumMetadata {
        var meta = context
        if let i = meta.chapters.firstIndex(where: { $0.id == chapter.id }) { meta.chapters[i] = chapter }
        else { meta.chapters.append(chapter) }
        if let anchorTrackID { meta.assignChapter(from: anchorTrackID, to: chapter.id) }
        return meta
    }

    private func chapterColorControl(_ title: LocalizedStringKey, components: Binding<[Double]?>, inherited: NSColor) -> some View {
        ChapterColorControl(title: title, components: components, inherited: inherited, coverImage: coverImage)
    }
}

struct MetadataEditorView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.undoManager) var undoManager
    @Environment(\.dismiss) var dismiss
    @AlbumSetting(\.appearance.isCompilation) private var isCompilation: Bool

    @State private var showingVirtualTrackPopover: UUID? = nil
    @State private var showBlankTracks = false
    @State private var virtualTrackText: String = ""
    @State private var chapterEditor: ChapterEditorRequest?
    @State private var entryEditor: EntryEditorRequest?

    private var visibleTrackIDs: Set<UUID> {
        Set(viewModel.meta.tracks.indices.filter { index in
            let tracks = viewModel.meta.tracks
            return showBlankTracks || !tracks[index].isCoverOnly || index == 0 ||
                !tracks[index - 1].isCoverOnly || !viewModel.meta.sharesBlankInterval(index - 1, index)
        }.map { viewModel.meta.tracks[$0].id })
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Edit Metadata")
                .font(.title2)
                .bold()
                .padding()

            HStack(spacing: 20) {
                // Cover Image Picker
                VStack(spacing: 10) {
                    Group {
                        if let image = viewModel.coverImage {
                            Image(nsImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 140, height: 140)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .shadow(radius: 2)
                        } else {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.secondary.opacity(0.2))
                                .frame(width: 140, height: 140)
                                .overlay(
                                    VStack {
                                        Image(systemName: "photo")
                                            .font(.largeTitle)
                                        Text("No Cover")
                                            .font(.caption)
                                            .padding(.top, 4)
                                    }
                                    .foregroundColor(.secondary)
                                )
                        }
                    }
                    .help("Right-click to Scan Document with iPhone")
                    .importsItemProviders([.image, .pdf]) { providers in
                        guard let provider = providers.first else { return false }

                        if provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                            provider.loadDataRepresentation(forTypeIdentifier: UTType.pdf.identifier) { data, _ in
                                if let data = data, let pdf = PDFDocument(data: data), let page = pdf.page(at: 0) {
                                    let imgRect = page.bounds(for: .mediaBox)
                                    let image = page.thumbnail(of: imgRect.size, for: .mediaBox)
                                    DispatchQueue.main.async {
                                        self.openCropper(with: image)
                                    }
                                }
                            }
                            return true
                        } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                                if let data = data, let image = NSImage(data: data) {
                                    DispatchQueue.main.async {
                                        self.openCropper(with: image)
                                    }
                                }
                            }
                            return true
                        }
                        return false
                    }

                    Button("Select Cover...") {
                        selectCoverImage()
                    }
                    .controlSize(.small)

                    if viewModel.coverImage != nil {
                        Button("Save Cover...") {
                            exportCoverImage()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.leading, 10)

                Form {
                    Section("Album Information") {
                        TextField("Album Title", text: viewModel.metadataFieldBinding("title", \.title), axis: .vertical)
                            .lineLimit(1...3)
                            .disableAutocorrection(true)
                        TextField("Album Artist", text: viewModel.metadataFieldBinding("artist", \.artist), axis: .vertical)
                            .lineLimit(1...6)
                            .disabled(isCompilation)
                            .disableAutocorrection(true)
                        TextField("Year", text: viewModel.metadataFieldBinding("year", \.year))
                            .disableAutocorrection(true)
                        TextField("Genre", text: viewModel.metadataFieldBinding("genre", \.genre))
                            .disableAutocorrection(true)

                        Picker("Album Language (CJK Variant)", selection: $viewModel.meta.cjkVariant) {
                            Text("Auto (System Default)").tag("Auto")
                            Text("Simplified Chinese").tag("SC")
                            Text("Traditional Chinese").tag("TC")
                            Text("Japanese").tag("JP")
                            Text("Korean").tag("KR")
                        }

                        Toggle("Compilation Album (Various Artists)", isOn: $isCompilation)
                    }
                }
            }
            .padding()
            .frame(height: 240)

            Divider()

            List {
                Section {
                    DisclosureGroup("Information Sources") {
                        ForEach(["title", "artist", "year", "genre", "cover"], id: \.self) { field in
                            HStack {
                                Text(L10n.fieldName(field))
                                Spacer()
                                Text(viewModel.meta.fieldOrigins[field]?.displayName ?? L10n.text("Not recorded"))
                                    .foregroundStyle(.secondary)
                            }.font(.caption)
                        }
                        Text("Sources describe the current import or edit. Saved overrides are identified as local configuration when reopened.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !viewModel.settingsWarnings.isEmpty {
                    Section("Settings Warnings") {
                        ForEach(Array(viewModel.settingsWarnings.enumerated()), id: \.offset) { _, warning in
                            Label(warning, systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                ForEach($viewModel.meta.tracks.filter { visibleTrackIDs.contains($0.wrappedValue.id) }) { $track in
                    VStack(alignment: .leading, spacing: 0) {
                        let indexInArray = viewModel.meta.tracks.firstIndex(where: { $0.id == track.id }) ?? 0
                        let currentDisc = track.discNumber ?? 1
                        let previousDisc = indexInArray > 0 ? (viewModel.meta.tracks[indexInArray - 1].discNumber ?? 1) : -1

                        if currentDisc != previousDisc {
                            HStack {
                                Text("Disc \(currentDisc)")
                                    .font(.headline)
                                    .foregroundColor(.accentColor)
                                TextField("Disc name (optional)", text: viewModel.discNameBinding(disc: currentDisc, anchorTrackID: track.id))
                                    .textFieldStyle(.roundedBorder)
                                    .help("Shown in smaller type beside the disc number above tracks. Leave empty to use the default disc label.")
                            }
                            .padding(.top, indexInArray == 0 ? 0 : 16)
                            .padding(.bottom, 8)
                        }

                        if let chapter = viewModel.meta.chapter(at: indexInArray),
                           indexInArray == 0 || !viewModel.meta.sameVisualContext(indexInArray - 1, indexInArray) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(chapter.title).font(.headline)
                                    if let subtitle = chapter.subtitle, !subtitle.isEmpty {
                                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button("Edit Work / Chapter…") {
                                    chapterEditor = ChapterEditorRequest(chapter: chapter, anchorTrackID: chapterAnchor(for: track.id), isNew: false)
                                }.controlSize(.small)
                            }.padding(.vertical, 8)
                        }
                        if viewModel.meta.startsHiddenSection(at: indexInArray) {
                            Text("[Hidden Tracks]").font(.headline).foregroundStyle(.secondary)
                                .padding(.vertical, 10)
                        }
                        if track.isCoverOnly && (indexInArray == 0 || !viewModel.meta.tracks[indexInArray - 1].isCoverOnly || !viewModel.meta.sharesBlankInterval(indexInArray - 1, indexInArray)) {
                            Button { showBlankTracks.toggle() } label: {
                                Label(viewModel.meta.blankSummary(at: indexInArray), systemImage: showBlankTracks ? "chevron.down" : "chevron.right")
                                    .font(.callout).foregroundStyle(.secondary)
                            }.buttonStyle(.plain).padding(.vertical, 8)
                        }
                        if !track.isCoverOnly || showBlankTracks {
                        HStack {
                            Image(systemName: "line.3.horizontal")
                                .foregroundColor(.secondary)
                                .padding(.trailing, 4)
                                .help("Drag to reorder")
                                .accessibilityHidden(true)

                            let trackIndexInDisc = viewModel.meta.tracks.prefix(upTo: indexInArray).filter { ($0.discNumber ?? 1) == currentDisc }.count + 1
                            Text(String(format: "%02d.", trackIndexInDisc))
                                .foregroundColor(.secondary)
                                .frame(width: 30, alignment: .leading)

                            TextField("Track Title", text: Binding(get: { track.title }, set: {
                                track.title = $0
                                if track.importInfo == nil { track.importInfo = TrackImportInfo() }
                                track.importInfo?.origins["title"] = .user
                            }), axis: .vertical)
                                .lineLimit(1...4)
                                .disableAutocorrection(true)

                            TextField("Track Artist (Optional)", text: Binding(
                                get: { track.artist ?? "" },
                                set: {
                                    track.artist = $0.isEmpty ? nil : $0
                                    if track.importInfo == nil { track.importInfo = TrackImportInfo() }
                                    track.importInfo?.origins["artist"] = .user
                                }
                            ), axis: .vertical)
                            .lineLimit(1...6)
                            .disableAutocorrection(true)

                            Picker("Visual", selection: $track.coverOnlyOverride) {
                                Text("Auto").tag(nil as Bool?)
                                Text("Normal").tag(false as Bool?)
                                Text("Hide track list").tag(true as Bool?)
                            }
                            .labelsHidden().frame(width: 105)
                            .help("Blank intervals retain their audio and duration; only the picture changes.")

                            VStack(spacing: 2) {
                                Text("Disc").font(.caption2).foregroundColor(.secondary)
                                TextField("", value: Binding(
                                    get: { track.discNumber ?? 1 },
                                    set: { track.discNumber = $0 }
                                ), format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 35)
                                .multilineTextAlignment(.center)
                                .accessibilityLabel("Disc Number")
                            }

                            Menu {
                                Button("Edit Section Entrance…") { entryEditor = EntryEditorRequest(id: track.id) }
                                Divider()
                                Button("Start New Work / Chapter Here…") {
                                    chapterEditor = ChapterEditorRequest(chapter: AlbumChapter(title: ""), anchorTrackID: track.id, isNew: true)
                                }
                                if let chapter = viewModel.meta.chapter(at: indexInArray) {
                                    Button("Edit Work / Chapter…") {
                                        chapterEditor = ChapterEditorRequest(chapter: chapter, anchorTrackID: chapterAnchor(for: track.id), isNew: false)
                                    }
                                }
                                if !viewModel.meta.chapters.isEmpty {
                                    Menu("Continue Existing Work from Here") {
                                        ForEach(viewModel.meta.chapters) { chapter in
                                            Button(chapter.title) { viewModel.meta.assignChapter(from: track.id, to: chapter.id) }
                                        }
                                    }
                                    Button("Ungroup from Here") { viewModel.meta.assignChapter(from: track.id, to: nil) }
                                }
                            } label: { Image(systemName: "books.vertical") }
                            .menuStyle(.borderlessButton).frame(width: 26)
                            .help("Work / Chapter: applies from this track to the next group or disc boundary.")
                            .accessibilityLabel("Work / Chapter")

                            Button(action: {
                                showVirtualTrackEditor(for: track.id)
                            }) {
                                Image(systemName: "scissors")
                                    .foregroundColor(.accentColor)
                            }
                            .buttonStyle(.plain)
                            .help("Virtual Split with Timestamps")
                            .accessibilityLabel("Split \(track.title) at Timestamps")
                            .popover(isPresented: Binding(
                                get: { showingVirtualTrackPopover == track.id },
                                set: { if !$0 { showingVirtualTrackPopover = nil } }
                            ), arrowEdge: .trailing) {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("Virtual Tracks (Timestamps)")
                                        .font(.headline)
                                    Text("Enter one timestamp and title per line.\nExample:\n00:00 Movement 1\n05:30 Movement 2")
                                        .font(.caption)
                                        .foregroundColor(.secondary)

                                    TextEditor(text: $virtualTrackText)
                                        .frame(width: 250, height: 150)
                                        .font(.system(.body, design: .monospaced))
                                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.2)))

                                    HStack {
                                        Spacer()
                                        Button("Cancel") { showingVirtualTrackPopover = nil }
                                        Button("Apply Split") {
                                            if let index = viewModel.meta.tracks.firstIndex(where: { $0.id == track.id }) {
                                                let virtualTracks = AudioScanner.parseVirtualTracks(from: virtualTrackText, originalTrack: track)
                                                if !virtualTracks.isEmpty {
                                                    viewModel.meta.tracks.remove(at: index)
                                                    viewModel.meta.tracks.insert(contentsOf: virtualTracks, at: index)
                                                }
                                            }
                                            showingVirtualTrackPopover = nil
                                        }
                                        .appPrimaryActionStyle()
                                    }
                                }
                                .padding()
                            }
                        } // HStack
                        .padding(.vertical, 4)
                        .contextMenu {
                            Button("Move Up", systemImage: "arrow.up") {
                                moveTrack(track.id, direction: -1)
                            }
                            .disabled(!canMoveTrack(track.id, direction: -1))

                            Button("Move Down", systemImage: "arrow.down") {
                                moveTrack(track.id, direction: 1)
                            }
                            .disabled(!canMoveTrack(track.id, direction: 1))

                            Divider()

                            Button("Split at Timestamps...", systemImage: "scissors") {
                                showVirtualTrackEditor(for: track.id)
                            }
                        }
                        .accessibilityAction(named: "Move Track Up") {
                            moveTrack(track.id, direction: -1)
                        }
                        .accessibilityAction(named: "Move Track Down") {
                            moveTrack(track.id, direction: 1)
                        }
                        } // Expanded track
                } // VStack
                } // ForEach
                .onMove { indices, newOffset in
                    if !AlbumTrackEditor.move(&viewModel.meta, rows: indices, to: newOffset, showBlankTracks: showBlankTracks) {
                        viewModel.statusMessage = L10n.text("Reorder within the same disc. Change the Disc field explicitly to reassign a track.")
                    }
                }
            }

            Divider()

            HStack {
                Text(viewModel.statusMessage).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("Save to Album folder") {
                    guard viewModel.saveAlbumSettings() else { return }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .appPrimaryActionStyle()
                .padding()
            }
        }
        .frame(width: 880, height: 700)
        .onChange(of: viewModel.meta) { oldMeta, newMeta in
            if oldMeta != newMeta {
                viewModel.registerPropertyUndo(undoManager: undoManager, keyPath: \.meta, oldValue: oldMeta, newValue: newMeta)
            }
        }
        .onChange(of: isCompilation) { oldVal, newVal in
            if oldVal != newVal {
                viewModel.registerPreferenceUndo(undoManager: undoManager, key: "isCompilation", oldValue: oldVal, newValue: newVal)
            }
        }
        .sheet(isPresented: viewModel.sessionBinding(Binding(
            get: { viewModel.imageToCrop != nil },
            set: { isPresented in
                if !isPresented {
                    viewModel.imageToCrop = nil
                }
            }
        ))) {
            ImageCropperView(viewModel: viewModel)
                .environment(viewModel)
        }
        .sheet(item: $entryEditor) { request in
            if let i = viewModel.meta.tracks.firstIndex(where: { $0.id == request.id }) {
                TrackEntryEditor(entry: viewModel.meta.entryTransition(at: i), meta: viewModel.renderMetadata(),
                    trackID: request.id, coverImage: viewModel.coverImage, frameConfig: viewModel.frameConfig) { entry in
                        guard let current = viewModel.meta.tracks.firstIndex(where: { $0.id == request.id }) else { return }
                        viewModel.meta.tracks[current].entryTransition = entry
                    }
            }
        }
        .sheet(item: $chapterEditor) { request in
            ChapterSettingsEditor(chapter: request.chapter,
                entry: viewModel.meta.tracks.firstIndex(where: { $0.id == request.anchorTrackID }).map { viewModel.meta.entryTransition(at: $0) } ?? TrackEntryTransition(),
                context: viewModel.renderMetadata(), frameConfig: viewModel.frameConfig, anchorTrackID: request.anchorTrackID,
                onSaveEntry: { entry in
                    guard let i = viewModel.meta.tracks.firstIndex(where: { $0.id == request.anchorTrackID }) else { return }
                    viewModel.meta.tracks[i].entryTransition = entry
                }, coverImage: viewModel.coverImage,
                inheritedBackground: inheritedChapterColor(request, text: false),
                inheritedText: inheritedChapterColor(request, text: true),
                canDelete: !request.isNew,
                onSave: { chapter in
                    // A sheet or deferred color callback must never edit a new
                    // album loaded while this editor was open.
                    guard viewModel.meta.tracks.contains(where: { $0.id == request.anchorTrackID }) else { return }
                    let old = viewModel.meta.chapters.first { $0.id == chapter.id }
                    let explicitlyChangedColors = (chapter.backgroundColor != nil && chapter.backgroundColor != old?.backgroundColor)
                        || (chapter.textColor != nil && chapter.textColor != old?.textColor)
                    if request.isNew {
                        viewModel.meta.chapters.append(chapter)
                        viewModel.meta.assignChapter(from: request.anchorTrackID, to: chapter.id)
                    } else if let i = viewModel.meta.chapters.firstIndex(where: { $0.id == chapter.id }) {
                        viewModel.meta.chapters[i] = chapter
                    }
                    // Explicitly choosing a color here enables the same controls
                    // as Render; merely renaming a chapter does not change modes.
                    if explicitlyChangedColors {
                        viewModel.enableChapterColors()
                    }
                }, onDelete: {
                    guard viewModel.meta.tracks.contains(where: { $0.id == request.anchorTrackID }) else { return }
                    viewModel.meta.removeChapter(request.chapter.id)
                })
        }
    }

    private func chapterAnchor(for trackID: UUID) -> UUID {
        guard var i = viewModel.meta.tracks.firstIndex(where: { $0.id == trackID }) else { return trackID }
        while i > 0 && viewModel.meta.sameVisualContext(i - 1, i) { i -= 1 }
        return viewModel.meta.tracks[i].id
    }

    private func showVirtualTrackEditor(for trackID: UUID) {
        virtualTrackText = ""
        showingVirtualTrackPopover = trackID
    }

    private func inheritedChapterColor(_ request: ChapterEditorRequest, text: Bool) -> NSColor {
        var meta = viewModel.renderMetadata()
        guard let index = meta.tracks.firstIndex(where: { $0.id == request.anchorTrackID }) else { return text ? .white : .black }
        meta.tracks[index].chapterID = nil
        let frame = FrameView(meta: meta, coverImage: viewModel.coverImage, currentTrackIndex: index,
            bgColor: .black, scale: 1, config: viewModel.frameConfig)
        return NSColor(frame.colorForTrack(index, text: text)).usingColorSpace(.sRGB) ?? (text ? .white : .black)
    }

    private func canMoveTrack(_ trackID: UUID, direction: Int) -> Bool {
        AlbumTrackEditor.adjacentMove(viewModel.meta, trackID: trackID, direction: direction, showBlankTracks: showBlankTracks) != nil
    }

    private func moveTrack(_ trackID: UUID, direction: Int) {
        guard let move = AlbumTrackEditor.adjacentMove(viewModel.meta, trackID: trackID, direction: direction, showBlankTracks: showBlankTracks) else { return }
        AlbumTrackEditor.move(&viewModel.meta, rows: move.rows, to: move.destination, showBlankTracks: showBlankTracks)
    }

    private func selectCoverImage() {
        let origin = viewModel.sessionID
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]

        let handler: (NSApplication.ModalResponse) -> Void = { response in
            guard viewModel.sessionID == origin else { return }
            if response == .OK, let url = panel.url {
                if let image = NSImage(contentsOf: url) {
                    openCropper(with: image)
                }
            }
        }

        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            panel.begin(completionHandler: handler)
        }
    }

    private func openCropper(with image: NSImage) {
        viewModel.imageToCrop = image
    }

    private func exportCoverImage() {
        guard let image = viewModel.coverImage,
              let tiffData = image.tiffRepresentation,
              let bitmapImage = NSBitmapImageRep(data: tiffData),
              let pngData = bitmapImage.representation(using: .png, properties: [:]) else {
            return
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "cover.png"

        // Default directory to active album directory if available
        if let defaultURL = viewModel.activeAlbumDirectory {
            panel.directoryURL = defaultURL
        }

        panel.begin { response in
            if response == .OK, let url = panel.url {
                do {
                    try pngData.write(to: url)
                } catch {
                    print("Error saving cover image: \(error.localizedDescription) \nDetails: \(String(describing: error))")
                }
            }
        }
    }
}

extension NSImage {
    func squareCropped() -> NSImage {
        let size = self.size
        let side = min(size.width, size.height)
        let xOffset = (size.width - side) / 2.0
        let yOffset = (size.height - side) / 2.0

        let croppedRect = NSRect(x: xOffset, y: yOffset, width: side, height: side)
        let newImage = NSImage(size: NSSize(width: side, height: side))

        newImage.lockFocus()
        self.draw(in: NSRect(origin: .zero, size: NSSize(width: side, height: side)),
                  from: croppedRect,
                  operation: .copy,
                  fraction: 1.0)
        newImage.unlockFocus()

        return newImage
    }
}
