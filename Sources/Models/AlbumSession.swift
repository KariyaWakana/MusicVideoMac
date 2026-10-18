import AppKit

/// One album's editable state. Replacing the value starts a new identity; no reset checklist.
/// App-wide defaults, windows and the independent render queue are deliberately not owned here.
struct AlbumSession {
    let id = UUID()
    var meta = AlbumMetadata()
    var preferences = AlbumPreferences()
    var coverImage: NSImage?
    var imageToCrop: NSImage?
    var searchTerm = ""
    var statusMessage = L10n.text("Ready to scan CDs or drop a folder.")
    var isProcessing = false
    var renderProgress: Double?
    var directory: URL?
    var sourceAccess: AlbumResourceAccess?
    var localInferredMeta: AlbumMetadata?
    var localInferredCover: NSImage?
    var hasOnlineOverride = false
    var savedMetadataFields: Set<String> = []
    var settingsWarnings: [String] = []
    var activeDisc: Int?
    var previewDisc: Int?
    var discBgColors: [String: [Double]] = [:]
    var discTextColors: [String: [Double]] = [:]
    var savedEdits: AlbumEditSnapshot?
}

/// Balanced access with shared ownership. A cancelled scan can retain its lease until
/// outstanding I/O actually finishes, even after its album has left the UI.
final class AlbumResourceAccess {
    let url: URL
    private let stop: (URL) -> Void

    init?(url: URL, start: (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
          stop: @escaping (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }) {
        guard start(url) else { return nil }
        self.url = url
        self.stop = stop
    }

    deinit { stop(url) }
}
