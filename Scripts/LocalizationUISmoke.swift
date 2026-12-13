import AppKit
import SwiftUI

/// Isolated, off-screen smoke renders. No panels, real albums, network or standard preferences.
@main
struct LocalizationUISmoke {
    @MainActor
    static func main() async throws {
        try registerTestFontIfProvided()
        _ = NSApplication.shared
        let language = CommandLine.arguments[2]
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let suiteName = "LocalizationUISmoke-\(UUID())"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "useCustomColors")
        let model = AppViewModel(defaults: defaults)
        model.meta.title = "雫・痕 オリジナルサウンドトラック"
        model.meta.artist = "LEAF"
        let chapter = AlbumChapter(title: "雫", backgroundColor: [0.04, 0.12, 0.23])
        model.meta.chapters = [chapter]
        model.meta.separateChapterColors = true
        model.meta.tracks = [Track(title: "オープニング", filePath: "", duration: 1, chapterID: chapter.id)]
        guard L10n.text("Cancel") != "Cancel" || language == "en" else {
            fatalError("Main-bundle runtime localization was not loaded: \(language)")
        }
        let views: [(String, AnyView, NSSize)] = [
            ("render", AnyView(LayoutSettingsForm(previewTrackID: model.meta.tracks[0].id)), NSSize(width: 540, height: 2200)),
            ("render-narrow", AnyView(LayoutSettingsForm(previewTrackID: model.meta.tracks[0].id)), NSSize(width: 310, height: 2200)),
            ("settings", AnyView(SettingsView()), NSSize(width: 1100, height: 900)),
            ("library", AnyView(ContentView()), NSSize(width: 1200, height: 900))
        ]
        for (name, view, size) in views {
            let host = NSHostingView(rootView: view.environment(model).defaultAppStorage(defaults)
                .environment(\.locale, Locale(identifier: language)))
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                fatalError("No layout bitmap: \(name) \(language)")
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = bitmap.representation(using: .png, properties: [:])!
            try png.write(to: directory.appendingPathComponent("\(name)-\(language).png"))
            window.contentView = nil
        }
        print("PASS: \(language) runtime localization and four off-screen layouts, including the narrow Render sidebar")
    }
}
