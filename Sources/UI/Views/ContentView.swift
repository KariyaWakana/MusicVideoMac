import SwiftUI
import UniformTypeIdentifiers

extension View {
    @ViewBuilder
    func appPrimaryActionStyle() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder
    func appSecondaryActionStyle() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    func appDropPromptMaterial() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: Capsule())
        } else {
            self.background(.regularMaterial, in: Capsule())
        }
    }
}

struct ContentView: View {
    @Environment(AppViewModel.self) var viewModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.meta.tracks.isEmpty {
                    // Empty State (macOS 14 native ContentUnavailableView)
                    ContentUnavailableView {
                        Label("No Album Loaded", systemImage: "music.note.list")
                    } description: {
                        Text("Drag and drop an audio folder here, or click to browse.")
                    } actions: {
                        VStack(spacing: 15) {
                            HStack(spacing: 15) {
                                Button("Select Folder") {
                                    viewModel.selectFolderWithNSOpenPanel()
                                }
                                .controlSize(.large)
                                .appPrimaryActionStyle()

                                Button("Scan Optical Drive") {
                                    viewModel.loadAlbum(from: nil)
                                }
                                .controlSize(.large)
                                .appSecondaryActionStyle()

                            }

                            @Bindable var bindableViewModel = viewModel
                            Toggle("Multi-CD Album (Scan Subfolders)", isOn: $bindableViewModel.scanSubfolders)
                                .font(.callout)
                                .foregroundColor(.secondary)
                        }
                        .disabled(viewModel.isProcessing)
                        .padding(.top, 10)

                        if viewModel.isProcessing {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text(viewModel.statusMessage).foregroundColor(.secondary)
                            }
                            .padding(.top, 20)
                        }
                    }
                } else {
                    // Apple Music Style Album View
                    AlbumView()
                        .id(viewModel.sessionID)
                }
            }
            .navigationTitle(viewModel.meta.tracks.isEmpty ? "Music Video Generator" : viewModel.meta.title)
            .navigationSubtitle(viewModel.hasUnsavedChanges ? L10n.text("Unsaved Changes") : "")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button(action: {
                        openWindow(id: "RenderQueue")
                    }) {
                        Label("Render Queue", systemImage: "list.and.film")
                    }
                    .help("View active and queued rendering jobs")

                    if !viewModel.meta.tracks.isEmpty {
                        Button(action: {
                            viewModel.saveAlbumSettings()
                        }) {
                            Label("Save Settings", systemImage: "square.and.arrow.down")
                        }
                        .help("Save current layout and metadata to album folder")
                        .keyboardShortcut("s", modifiers: .command)
                    }
                }
            }
        }
        .dropDestination(for: URL.self) { items, location in
            if let url = items.first {
                let origin = viewModel.sessionID
                Task { @MainActor in
                    guard viewModel.sessionID == origin else { return }
                    viewModel.loadAlbum(from: url)
                }
                return true
            }
            return false
        } isTargeted: { targeted in
            viewModel.isHovering = targeted
        }
        .overlay {
            if viewModel.isHovering {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    }
                    .overlay {
                        Label("Drop Audio Folder or File", systemImage: "arrow.down.doc.fill")
                            .font(.title2.bold())
                            .padding(.horizontal, 22)
                            .padding(.vertical, 14)
                            .appDropPromptMaterial()
                    }
                    .padding(12)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: viewModel.isHovering)
        .safeAreaInset(edge: .bottom) {
            if viewModel.isPreparingAlbum || viewModel.hasPendingOpticalAlbum {
                VStack(alignment: .leading, spacing: 8) {
                    Text(viewModel.statusMessage).font(.callout)
                    HStack {
                        if viewModel.isPreparingAlbum {
                            ProgressView().controlSize(.small)
                            Button("Cancel Loading") { viewModel.cancelAlbumLoading() }
                        } else {
                            Button("Rip CD to Local Drive") { viewModel.ripPendingOpticalDisc() }
                                .disabled(viewModel.isProcessing || viewModel.hasActiveRip)
                            if viewModel.hasActiveRip {
                                Button("Cancel Rip") { viewModel.cancelPendingRip() }
                            }
                            if viewModel.canReadOpticalDiscDirectly {
                                Button("Read Directly") { viewModel.readOpticalDiscDirectly() }
                                    .disabled(viewModel.isProcessing)
                            }
                            Button("Keep Current Album") { viewModel.cancelAlbumLoading() }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(.regularMaterial)
            } else if let report = viewModel.lastRipReport, !report.isComplete {
                VStack(alignment: .leading, spacing: 8) {
                    Text(report.message).font(.callout).textSelection(.enabled)
                    HStack {
                        if report.directoryURL != nil { Button("Reveal Rip Folder") { viewModel.openLastRipFolder() } }
                        if !report.completedFiles.isEmpty { Button("Open Verified Tracks") { viewModel.openPartialRip() } }
                        Button("Dismiss") { viewModel.dismissRipReport() }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial)
            }
        }
        .sheet(item: viewModel.transitionConfirmationBinding) { request in
            AlbumTransitionConfirmation(viewModel: viewModel, request: request)
        }
        .frame(minWidth: 800, minHeight: 600)
    }
}

private struct AlbumTransitionConfirmation: View {
    let viewModel: AppViewModel
    let request: AlbumTransitionRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Save Changes to This Album?").font(.headline)
            Text("Metadata, chapters, covers, colors, layout and export settings have unsaved changes. You can save them before continuing. Audio files will not be changed.")
                .font(.callout)
            Text(viewModel.statusMessage).font(.caption).foregroundStyle(.secondary)
                .textSelection(.enabled)
            HStack {
                Button("Cancel") { viewModel.resolveTransition(id: request.id, decision: .cancel) }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(LocalizedStringKey(request.isClosing ? "Close Without Saving" : "Continue Without Saving"), role: .destructive) {
                    viewModel.resolveTransition(id: request.id, decision: .discard)
                }
                Button(LocalizedStringKey(request.isClosing ? "Save and Close" : "Save and Continue")) {
                    viewModel.resolveTransition(id: request.id, decision: .save)
                }
                .keyboardShortcut(.defaultAction)
                .appPrimaryActionStyle()
            }
        }
        .padding(24)
        .frame(width: 540)
    }
}

struct AlbumView: View {
    @Environment(AppViewModel.self) var viewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                AlbumHeaderView()
                    .padding(.horizontal, 40)
                    .padding(.top, 40)

                Divider().padding(.horizontal, 40)

                AlbumTracklistView()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2), lineWidth: 1))
                    .padding(.horizontal, 40)
                    .padding(.bottom, 40)
            }
        }
        .searchable(text: Bindable(viewModel).searchTerm, prompt: "Search Online Metadata")
        .onSubmit(of: .search) {
            viewModel.searchOnlineMetadata()
        }
        .autocorrectionDisabled(true)
    }
}

struct AlbumHeaderView: View {
    @Environment(AppViewModel.self) var viewModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("isCompilation") var isCompilation: Bool = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 30) {
            // Cover Art & Buttons
            VStack {
                if let cover = viewModel.coverImage {
                    Image(nsImage: cover)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 260, height: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(color: .black.opacity(0.3), radius: 10, x: 0, y: 5)
                } else {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color(NSColor.windowBackgroundColor).opacity(0.5))
                        .frame(width: 260, height: 260)
                        .overlay(Image(systemName: "music.quarternote.3").font(.system(size: 60)).foregroundStyle(.secondary))
                        .shadow(color: .black.opacity(0.1), radius: 10, x: 0, y: 5)
                }

                HStack(spacing: 12) {
                    Button(action: {
                        viewModel.searchOnlineMetadata()
                    }) {
                        Label("Search Online", systemImage: "magnifyingglass")
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Fill missing information from MusicBrainz, then Bandcamp when a source link exists. Local information is preserved.")
                    .disabled(viewModel.isProcessing)

                    Button(action: {
                        viewModel.revertToLocalMetadata()
                    }) {
                        Label("Revert to Local", systemImage: "arrow.uturn.backward")
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Restore metadata inferred from local folder names")
                }
                .padding(.top, 4)
            }

            // Metadata & Controls
            VStack(alignment: .leading, spacing: 12) {
                Text(viewModel.meta.title)
                    .font(.system(size: 36, weight: .bold)) // Large Title
                    .lineLimit(2)

                Text(isCompilation ? L10n.text("Various Artists") : viewModel.meta.artist)
                    .font(.title)
                    .foregroundStyle(.secondary)

                Text("\(viewModel.meta.genre) • \(viewModel.meta.year)")
                    .font(.title3)
                    .foregroundStyle(.tertiary)

                Spacer().frame(height: 10)

                HStack(spacing: 15) {
                    Button(action: { openWindow(id: "RenderPreview") }) {
                        Label("Render Options...", systemImage: "slider.horizontal.3")
                            .padding(.horizontal, 10)
                    }
                    .tint(.accentColor)
                    .controlSize(.large)
                    .appPrimaryActionStyle()
                    .disabled(viewModel.isProcessing)

                    Button(action: { openWindow(id: "EditInfo") }) {
                        Label("Edit Info", systemImage: "pencil")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button(role: .destructive, action: {
                        viewModel.requestCloseAlbum()
                    }) {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .accessibilityLabel("Close Album")
                    .accessibilityHint("Offers options to save or discard changes before closing the album")
                    .help("Close Album")

                    let uniqueDiscs = Array(Set(viewModel.meta.tracks.compactMap { $0.discNumber })).sorted()
                    if uniqueDiscs.count > 1 {
                        Picker("", selection: Bindable(viewModel).activeDisc) {
                            Text("All Discs (Batch Render)").tag(Int?.none)
                            ForEach(uniqueDiscs, id: \.self) { disc in
                                Text("Disc \(disc)").tag(Int?.some(disc))
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(width: 160)
                        .padding(.leading, 10)
                        .accessibilityLabel("Disc to Render")
                    }
                }

                if viewModel.isProcessing {
                    HStack {
                        if let progress = viewModel.renderProgress {
                            ProgressView(value: progress).controlSize(.small).frame(width: 100)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Text(viewModel.statusMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 5)
                }
            }
        }
    }
}

struct AlbumTracklistView: View {
    @Environment(AppViewModel.self) var viewModel

    var body: some View {
        VStack(spacing: 0) {
            // Header Row
            HStack {
                Text("#").frame(width: 30, alignment: .leading)
                Text("Title").frame(minWidth: 100, idealWidth: 200, maxWidth: .infinity, alignment: .leading)
                Text("Artist").frame(minWidth: 80, idealWidth: 150, maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline.bold())
            .foregroundColor(.secondary)
            .padding(.vertical, 8)
            .padding(.horizontal, 10)

            Divider()

            // Track Rows
            let filteredTracks = viewModel.activeDisc != nil ? viewModel.meta.tracks.filter { ($0.discNumber ?? 1) == viewModel.activeDisc } : viewModel.meta.tracks

            ForEach(Array(filteredTracks.enumerated()), id: \.element.id) { index, track in
                let tracks = filteredTracks
                let currentDisc = track.discNumber ?? 1
                let safePrevIndex = index - 1
                let previousDisc = (safePrevIndex >= 0 && safePrevIndex < tracks.count) ? (tracks[safePrevIndex].discNumber ?? 1) : -1

                let sourceIndex = viewModel.meta.tracks.firstIndex(where: { $0.id == track.id }) ?? 0
                VStack(alignment: .leading, spacing: 0) {
                    if currentDisc != previousDisc {
                        HStack {
                            Text("Disc \(currentDisc)")
                                .font(.subheadline.bold())
                                .foregroundColor(.accentColor)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, index == 0 ? 8 : 16)
                        .padding(.bottom, 6)
                    }

                    if viewModel.meta.startsHiddenSection(at: sourceIndex) {
                        Text("[Hidden Tracks]").font(.subheadline.bold()).foregroundStyle(.secondary)
                            .padding(10)
                    }
                    if track.isCoverOnly {
                        if index == 0 || !tracks[index - 1].isCoverOnly || currentDisc != previousDisc {
                            Label(viewModel.meta.blankSummary(at: sourceIndex), systemImage: "pause")
                                .font(.caption).foregroundStyle(.secondary).padding(10)
                        }
                    } else {
                    let safeCurrentIndex = min(index, tracks.count)
                    let trackIndexInDisc = tracks.prefix(upTo: safeCurrentIndex).filter { ($0.discNumber ?? 1) == currentDisc }.count + 1

                    HStack {
                        Text(String(format: "%02d", trackIndexInDisc))
                            .frame(width: 30, alignment: .leading)
                            .foregroundColor(.secondary)

                        Text(track.title)
                            .font(.system(size: 14))
                            .frame(minWidth: 100, idealWidth: 200, maxWidth: .infinity, alignment: .leading)

                        if let artist = track.artist, !artist.isEmpty, artist != viewModel.meta.artist {
                            Text(artist)
                                .font(.system(size: 13))
                                .foregroundColor(.secondary)
                                .frame(minWidth: 80, idealWidth: 150, maxWidth: .infinity, alignment: .leading)
                        } else {
                            Spacer().frame(minWidth: 80, idealWidth: 150, maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .background(index % 2 == 0 ? Color(NSColor.alternatingContentBackgroundColors[0]) : Color(NSColor.alternatingContentBackgroundColors[1]))
                    }
                }
            }
        }
    }
}
