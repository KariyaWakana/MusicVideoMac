import SwiftUI

@main
struct MusicVideoMacApp: App {
    @State private var viewModel: AppViewModel
    @State private var lifecycle: ApplicationLifecycle
    @NSApplicationDelegateAdaptor(ApplicationWindowCoordinator.self) private var windowCoordinator

    init() {
        let model = AppViewModel()
        _viewModel = State(initialValue: model)
        _lifecycle = State(initialValue: ApplicationLifecycle(model: model, queue: .shared))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(viewModel)
                .disabled(lifecycle.isStopping)
                .background(AlbumWindowCloseGuard(coordinator: windowCoordinator))
                .onAppear { windowCoordinator.lifecycle = lifecycle }
        }
        .windowToolbarStyle(.unified)
        .commands {
            MusicVideoCommands(viewModel: viewModel, lifecycle: lifecycle)
        }

        Window("Render Settings", id: "RenderPreview") {
            RenderPreviewView(viewModel: viewModel)
                .id(viewModel.sessionID)
                .environment(viewModel)
                .disabled(lifecycle.isStopping)
        }
        .windowToolbarStyle(.unified)

        Window("Edit Album Info", id: "EditInfo") {
            MetadataEditorView(viewModel: viewModel)
                .id(viewModel.sessionID)
                .environment(viewModel)
                .disabled(lifecycle.isStopping)
        }

        Window("Render Queue", id: "RenderQueue") {
            RenderQueueView()
                .environment(viewModel)
        }
        .windowToolbarStyle(.unified)

        Settings {
            SettingsView()
                .environment(viewModel)
        }
    }
}

@MainActor
private struct MusicVideoCommands: Commands {
    @Bindable var viewModel: AppViewModel
    let lifecycle: ApplicationLifecycle
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button {
                viewModel.selectFolderWithNSOpenPanel()
            } label: {
                Label("Open Album...", systemImage: "folder")
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(lifecycle.isStopping)
        }

        CommandGroup(replacing: .saveItem) {
            Button {
                viewModel.saveAlbumSettings()
            } label: {
                Label("Save Album Settings", systemImage: "square.and.arrow.down")
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(viewModel.meta.tracks.isEmpty || lifecycle.isStopping)
        }

        CommandGroup(after: .saveItem) {
            Button("Close Window") {
                NSApp.keyWindow?.performClose(nil)
            }
            .keyboardShortcut("w", modifiers: .command)
            .disabled(lifecycle.isStopping)
        }

        CommandMenu("Album") {
            Button {
                openWindow(id: "EditInfo")
            } label: {
                Label("Edit Album Information...", systemImage: "pencil")
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(viewModel.meta.tracks.isEmpty || lifecycle.isStopping)

            Button {
                viewModel.searchOnlineMetadata()
            } label: {
                Label("Search Online Metadata", systemImage: "magnifyingglass")
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(viewModel.meta.tracks.isEmpty || viewModel.isProcessing || lifecycle.isStopping)

            Button {
                viewModel.revertToLocalMetadata()
            } label: {
                Label("Revert to Local Metadata", systemImage: "arrow.uturn.backward")
            }
            .disabled(viewModel.localInferredMeta == nil || !viewModel.hasOnlineOverride || lifecycle.isStopping)

            Divider()

            Button(role: .destructive) {
                viewModel.requestCloseAlbum()
            } label: {
                Label("Close Album...", systemImage: "xmark.circle")
            }
            .disabled(viewModel.meta.tracks.isEmpty || lifecycle.isStopping)
        }

        CommandMenu("Render") {
            Button {
                openWindow(id: "RenderPreview")
            } label: {
                Label("Export Video...", systemImage: "square.and.arrow.up")
            }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(viewModel.meta.tracks.isEmpty || viewModel.isProcessing || lifecycle.isStopping)

            Button {
                openWindow(id: "RenderQueue")
            } label: {
                Label("Render Queue", systemImage: "list.and.film")
            }
        }
    }
}
