import SwiftUI

// A picker can keep its bindings and menu rows alive after the source album
// changes. Keep values and selection in one immutable snapshot, never live indices.
struct PreviewTrackChoices {
    struct Entry: Identifiable {
        let id: UUID
        let index: Int
        let title: String
    }
    let entries: [Entry]
    let availablePhases: [Int]
    let phase: Int

    init(meta: AlbumMetadata, phase requestedPhase: Int, fallbackToAvailablePhase: Bool = false) {
        let classified = meta.tracks.indices.map { index -> (Int, Entry) in
            let track = meta.tracks[index]
            let phase = track.isCoverOnly ? 1 : (meta.isHiddenTrack(at: index) || meta.isRevealSection(at: index) ? 2 : 0)
            let title = meta.chapter(at: index).map { $0.title + " · " + track.title } ?? track.title
            return (phase, Entry(id: track.id, index: index, title: title))
        }
        availablePhases = Array(Set(classified.map { $0.0 })).sorted()
        let resolvedPhase = fallbackToAvailablePhase && !availablePhases.contains(requestedPhase)
            ? availablePhases.first ?? 0 : requestedPhase
        phase = resolvedPhase
        entries = classified.filter { $0.0 == resolvedPhase }.map { $0.1 }
    }

    func selected(_ id: UUID?) -> Entry? {
        entries.first { $0.id == id } ?? entries.first
    }

    func binding(to selection: Binding<UUID?>) -> Binding<UUID?> {
        Binding(get: { selected(selection.wrappedValue)?.id }, set: { selection.wrappedValue = $0 })
    }
}

struct PreviewChapterChoices {
    struct Entry: Identifiable {
        let id: UUID?
        let title: String
        let firstTrackID: UUID
    }
    let entries: [Entry]

    init(meta: AlbumMetadata, tracks: PreviewTrackChoices) {
        var result = [Entry]()
        for track in tracks.entries {
            let chapter = meta.chapter(at: track.index)
            if !result.contains(where: { $0.id == chapter?.id }) {
                result.append(Entry(id: chapter?.id, title: chapter?.title ?? L10n.text("Ungrouped tracks"), firstTrackID: track.id))
            }
        }
        entries = result
    }
}

struct RenderPreviewView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.dismiss) var dismiss

    private enum Step {
        case design
        case export
    }

    @State private var step: Step = .design
    @State private var previewPhase = 0
    @State private var selectedPreviewTrackID: UUID?
    @FocusState private var isPreviewFocused: Bool

    @AppStorage("useCustomColors") private var useCustomColors: Bool = false
    @AppStorage("separateDiscColors") private var separateDiscColors: Bool = false

    var previewMeta: AlbumMetadata {
        if viewModel.meta.tracks.isEmpty { return viewModel.meta }
        let meta = viewModel.meta

        let uniqueDiscs = Set(meta.tracks.map { $0.discNumber ?? 1 })
        let requestedDisc = viewModel.previewDisc ?? viewModel.activeDisc
        let targetDisc = requestedDisc.map { uniqueDiscs.contains($0) ? $0 : (uniqueDiscs.min() ?? 1) }
        let _ = useCustomColors
        let _ = separateDiscColors
        return viewModel.renderMetadata(for: targetDisc)
    }

    var body: some View {
        // Explicitly read observable dictionaries in body to force dependency tracking
        let _ = viewModel.discBgColors
        let _ = viewModel.discTextColors

        VStack(spacing: 0) {
            VStack(spacing: 4) {
                Text(LocalizedStringKey(step == .design ? "Render Options" : "Export Settings"))
                    .font(.title2)
                    .bold()
                Text(LocalizedStringKey(step == .design ? "Step 1 of 2 · Design" : "Step 2 of 2 · Output"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 16)
            .padding(.bottom, 10)

            Divider()

            Group {
                if step == .design {
                    designWorkspace
                } else {
                    ExportSettingsForm()
                        .frame(maxWidth: 620)
                        .padding(32)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 1000, minHeight: 700)
        // Use a real, non-text focus destination. Setting focus to nil lets
        // AppKit select another text field automatically in this form.
        .defaultFocus($isPreviewFocused, true)
        .environment(\.finishTextEditing, { isPreviewFocused = true })
        .background(EditingFocusBackground { isPreviewFocused = true })
        .toolbar {
            if step == .export {
                ToolbarItem(placement: .navigation) {
                    Button {
                        step = .design
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .help("Return to Render Options")
                }
            }

            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }

            ToolbarItem(placement: .confirmationAction) {
                if step == .design {
                    Button("Continue") {
                        step = .export
                    }
                    .keyboardShortcut(.defaultAction)
                    .appPrimaryActionStyle()
                } else {
                    Button("Save Video...") {
                        let origin = viewModel.sessionID
                        dismiss()
                        Task { @MainActor in
                            await Task.yield()
                            guard viewModel.sessionID == origin else { return }
                            viewModel.renderVideo()
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .appPrimaryActionStyle()
                }
            }
        }
    }

    private var designWorkspace: some View {
        let meta = previewMeta
        let choices = PreviewTrackChoices(meta: meta, phase: previewPhase, fallbackToAvailablePhase: true)
        let trackIndex = choices.selected(selectedPreviewTrackID)?.index ?? 0
        let chapters = PreviewChapterChoices(meta: meta, tracks: choices)
        return HSplitView {
            VStack {
                Text("Live Preview")
                    .font(.headline)
                    .foregroundColor(.secondary)
                    .padding(.top, 10)

                let uniqueDiscs = Array(Set(viewModel.meta.tracks.map { $0.discNumber ?? 1 })).sorted()
                if uniqueDiscs.count > 1 && viewModel.activeDisc == nil {
                    let currentDisc = meta.tracks.first?.discNumber ?? 1
                    let currentDiscIndex = uniqueDiscs.firstIndex(of: currentDisc) ?? 0
                    HStack(spacing: 16) {
                        Button(action: {
                            if currentDiscIndex > 0 {
                                viewModel.previewDisc = uniqueDiscs[currentDiscIndex - 1]
                            }
                        }) {
                            Image(systemName: "chevron.left").font(.body.bold())
                        }
                        .buttonStyle(.plain)
                        .foregroundColor(.secondary)
                        .disabled(currentDiscIndex == 0)
                        .help("Preview Previous Disc")
                        .accessibilityLabel("Preview Previous Disc")

                        Text("Previewing Disc \(currentDisc)")
                            .font(.subheadline.bold())
                            .foregroundColor(.primary)
                            .frame(width: 140, alignment: .center)

                        Button(action: {
                            if currentDiscIndex < uniqueDiscs.count - 1 {
                                viewModel.previewDisc = uniqueDiscs[currentDiscIndex + 1]
                            }
                        }) {
                            Image(systemName: "chevron.right").font(.body.bold())
                        }
                        .buttonStyle(.plain)
                        .foregroundColor(.secondary)
                        .disabled(currentDiscIndex == uniqueDiscs.count - 1)
                        .help("Preview Next Disc")
                        .accessibilityLabel("Preview Next Disc")
                    }
                    .padding(.top, 5)
                    .onAppear {
                        if viewModel.previewDisc == nil {
                            viewModel.previewDisc = uniqueDiscs.first
                        }
                    }
                }

                if choices.availablePhases.count > 1 {
                    Picker("Preview", selection: Binding(get: { choices.phase }, set: { previewPhase = $0 })) {
                        if choices.availablePhases.contains(0) { Text("Normal tracks").tag(0) }
                        if choices.availablePhases.contains(1) { Text("Blank interval").tag(1) }
                        if choices.availablePhases.contains(2) { Text("Hidden track preview").tag(2) }
                    }.pickerStyle(.segmented).padding(.horizontal, 20)
                }

                if meta.hasChapterGrouping, !chapters.entries.isEmpty {
                    Picker("Preview Work / Chapter", selection: Binding<UUID?>(
                        get: { meta.chapter(at: trackIndex)?.id },
                        set: { id in
                            if let entry = chapters.entries.first(where: { $0.id == id }) {
                                selectedPreviewTrackID = entry.firstTrackID
                            }
                        })) {
                        ForEach(chapters.entries) { entry in
                            Text(entry.title).tag(entry.id)
                        }
                    }.padding(.horizontal, 20)
                }

                if choices.entries.count > 1 {
                    Picker("Preview Track", selection: choices.binding(to: $selectedPreviewTrackID)) {
                        ForEach(choices.entries) { entry in
                            Text("\(entry.index + 1). \(entry.title)")
                                .tag(Optional(entry.id))
                        }
                    }
                    .padding(.horizontal, 20)
                }

                GeometryReader { geometry in
                    let availableWidth = max(0, geometry.size.width - 40)
                    let availableHeight = max(0, geometry.size.height - 40)
                    let scaleByWidth = availableWidth / 1920.0
                    let scaleByHeight = availableHeight / 1080.0
                    let scale = min(scaleByWidth, scaleByHeight)

                    LiveFrameView(meta: meta, coverImage: viewModel.coverImage, currentTrackIndex: trackIndex, bgColor: Color(NSColor.controlBackgroundColor), scale: scale)
                        .frame(width: 1920 * scale, height: 1080 * scale)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.3), radius: 15, x: 0, y: 10)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
                .contentShape(Rectangle())
                .focusable(true, interactions: .edit)
                .focused($isPreviewFocused)
                .focusEffectDisabled()
                .onTapGesture { isPreviewFocused = true }
                .accessibilityLabel("Preview canvas")
                .help("Click the preview to finish text editing.")
                .shadow(color: .black.opacity(0.3), radius: 15, x: 0, y: 10)
            }
            .frame(minWidth: 500, maxWidth: .infinity)
            .background(Color.black)
            .environment(\.colorScheme, .dark)

            ScrollView {
                LayoutSettingsForm(previewTrackID: choices.selected(selectedPreviewTrackID)?.id)
                    .padding(20)
            }
            .frame(minWidth: 350, idealWidth: 400, maxWidth: 500)
        }
    }
}
