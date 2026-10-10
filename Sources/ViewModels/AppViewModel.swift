import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
class AppViewModel {
    private var loadTask: Task<Void, Never>?
    private var loadOperationID: UUID?
    private var loadingMessage: String?
    private let albumLoader: AlbumLoader
    private(set) var pendingTransition: AlbumTransitionRequest?
    private var pendingOpticalAlbum: PendingOpticalAlbum?
    private var ripOperation: CDRipOperation?
    private var ripRequestID: UUID?
    private(set) var lastRipReport: CDRipReport?
    private var preferenceRevision = 0
    @ObservationIgnored private var preferenceObserver: NSObjectProtocol?
    private(set) var session = AlbumSession()
    var sessionID: UUID { session.id }
    private let preferences: UserDefaults
    private var savedMetadataFields: Set<String> {
        get { session.savedMetadataFields }
        set { session.savedMetadataFields = newValue }
    }
    private let settingsRepository = AlbumSettingsRepository()
    var settingsWarnings: [String] {
        get { session.settingsWarnings }
        set { session.settingsWarnings = newValue }
    }

    init(defaults: UserDefaults = .standard, loader: AlbumLoader? = nil) {
        preferences = defaults
        albumLoader = loader ?? AlbumLoader()
        AlbumPreferenceStore.prepareGlobalDefaults(in: defaults)
        preferenceObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.preferenceRevision &+= 1 }
        }
    }

    deinit { if let preferenceObserver { NotificationCenter.default.removeObserver(preferenceObserver) } }

    // Compatibility surface for existing SwiftUI bindings. Storage has a single owner.
    var meta: AlbumMetadata { get { session.meta } set { session.meta = newValue } }
    var coverImage: NSImage? { get { session.coverImage } set { session.coverImage = newValue } }
    var imageToCrop: NSImage? { get { session.imageToCrop } set { session.imageToCrop = newValue } }
    var searchTerm: String { get { session.searchTerm } set { session.searchTerm = newValue } }
    var statusMessage: String {
        get { loadingMessage ?? session.statusMessage }
        set {
            session.statusMessage = newValue
            if loadOperationID != nil { loadingMessage = newValue }
        }
    }
    var isProcessing: Bool { get { session.isProcessing || loadOperationID != nil || pendingOpticalAlbum?.isRipping == true } set { session.isProcessing = newValue } }
    var renderProgress: Double? { get { session.renderProgress } set { session.renderProgress = newValue } }
    var isHovering: Bool = false
    var showingFileImporter: Bool = false
    var scanSubfolders: Bool = false

    var activeSecurityScopedURL: URL? { session.sourceAccess?.url }
    var activeAlbumDirectory: URL? { get { session.directory } set { session.directory = newValue } }
    var localInferredMeta: AlbumMetadata? { get { session.localInferredMeta } set { session.localInferredMeta = newValue } }
    var hasOnlineOverride: Bool { get { session.hasOnlineOverride } set { session.hasOnlineOverride = newValue } }

    /// Capture at the operation's origin, not when its delayed callback finally runs.
    func sessionBinding<Value>(_ binding: Binding<Value>) -> Binding<Value> {
        let origin = sessionID
        let fallback = binding.wrappedValue
        return Binding(get: { [weak self] in
            self?.sessionID == origin ? binding.wrappedValue : fallback
        }, set: { [weak self] value in
            guard self?.sessionID == origin else { return }
            binding.wrappedValue = value
        })
    }

    // Per-Disc Properties
    func discNameBinding(disc: Int, anchorTrackID: UUID) -> Binding<String> {
        return sessionBinding(Binding(get: { [weak self] in
            guard let self, self.meta.tracks.contains(where: { $0.id == anchorTrackID && ($0.discNumber ?? 1) == disc }) else { return "" }
            return self.meta.discNames[String(disc)] ?? ""
        }, set: { [weak self] value in
            guard let self, self.meta.tracks.contains(where: { $0.id == anchorTrackID && ($0.discNumber ?? 1) == disc }) else { return }
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { self.meta.discNames.removeValue(forKey: String(disc)) }
            else { self.meta.discNames[String(disc)] = value }
        }))
    }

    var activeDisc: Int? { get { session.activeDisc } set { session.activeDisc = newValue } }
    var previewDisc: Int? { get { session.previewDisc } set { session.previewDisc = newValue } }
    var discBgColors: [String: [Double]] { get { session.discBgColors } set { session.discBgColors = newValue } }
    var discTextColors: [String: [Double]] { get { session.discTextColors } set { session.discTextColors = newValue } }

    func discColorBinding(disc: Int, text: Bool) -> Binding<[Double]?> {
        sessionBinding(Binding(get: { [weak self] in
            guard let self else { return nil }
            return (text ? self.discTextColors : self.discBgColors)[String(disc)]
        }, set: { [weak self] value in
            guard let self else { return }
            let discs = Set(self.meta.tracks.map { $0.discNumber ?? 1 })
            guard !self.meta.hasChapterGrouping, discs.count > 1, discs.contains(disc),
                  self.preferences.bool(forKey: "useCustomColors"),
                  self.preferences.bool(forKey: "separateDiscColors"),
                  value == nil || AlbumMetadata.validColor(value) != nil else { return }
            if text { self.discTextColors[String(disc)] = value }
            else { self.discBgColors[String(disc)] = value }
        }))
    }

    // Capture both work identity and a track from this album session. A retained
    // color-panel binding may outlive a preview selection or an album reload.
    func chapterColorBinding(chapterID: UUID, anchorTrackID: UUID, text: Bool, requireEnabled: Bool = false) -> Binding<[Double]?> {
        return sessionBinding(Binding(get: { [weak self] in
            guard let self, self.meta.tracks.contains(where: { $0.id == anchorTrackID }),
                  let chapter = self.meta.chapters.first(where: { $0.id == chapterID }) else { return nil }
            return text ? chapter.textColor : chapter.backgroundColor
        }, set: { [weak self] value in
            guard let self, self.meta.tracks.contains(where: { $0.id == anchorTrackID }),
                  !requireEnabled || (self.meta.hasChapterGrouping && self.meta.separateChapterColors && self.preferences.bool(forKey: "useCustomColors")),
                  let index = self.meta.chapters.firstIndex(where: { $0.id == chapterID }),
                  value == nil || AlbumMetadata.validColor(value) != nil else { return }
            if text { self.meta.chapters[index].textColor = value }
            else { self.meta.chapters[index].backgroundColor = value }
        }))
    }

    func enableChapterColors() {
        guard meta.hasChapterGrouping else { return }
        meta.separateChapterColors = true
        preferences.set(true, forKey: "useCustomColors")
    }

    /// Only an explicit palette selection writes preferences. A late cover load never does.
    func applyCoverScheme(_ scheme: ColorExtractor.Scheme, disc: Int? = nil, defaults: UserDefaults? = nil) {
        let defaults = defaults ?? preferences
        let discs = Set(meta.tracks.map { $0.discNumber ?? 1 })
        if let disc, !meta.hasChapterGrouping, discs.count > 1, discs.contains(disc) {
            discBgColors[String(disc)] = scheme.background.components
            discTextColors[String(disc)] = scheme.text.components
        } else {
            for (key, value) in zip(["customBgColorR", "customBgColorG", "customBgColorB"], scheme.background.components) {
                defaults.set(value, forKey: key)
            }
            for (key, value) in zip(["customTextColorR", "customTextColorG", "customTextColorB"], scheme.text.components) {
                defaults.set(value, forKey: key)
            }
        }
        defaults.set(true, forKey: "useCustomColors")
    }

    // Using UserDefaults directly for @Observable integration, as @AppStorage is View-specific
    var videoResolution: String {
        get { preferences.string(forKey: "videoResolution") ?? "1080p" }
    }

    var outputFormat: String {
        get { preferences.string(forKey: "outputFormat") ?? "mp4" }
    }

    var onlineSearchQuery: String {
        let typedQuery = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        return typedQuery.isEmpty ? meta.title.trimmingCharacters(in: .whitespacesAndNewlines) : typedQuery
    }

    // MARK: - Text Overflow Calculation & Auto-Fit

    // The UI font sizes are relative to a normalized 1920x1080 coordinate system.
    // Therefore, the overflow calculation must always use 1920.0 as the base width,
    // regardless of the final export resolution (4K, 480p), because the font sizes
    // scale proportionally with the resolution during rendering.
    func availableTextWidth(layoutMode: String, coverScale: Double) -> CGFloat {
        let width: CGFloat = 1920.0
        if layoutMode == "Center" {
            // Triptych layout width math:
            // 60 padding on each side (120)
            // Center column is 600 * max(1, coverScale)
            // 40 spacing * 2 = 80
            // Total track width = 1920 - 120 - centerWidth - 80
            let centerWidth = 600.0 * max(1.0, coverScale)
            let totalTrackWidth = width - 200.0 - centerWidth
            return totalTrackWidth / 2.0 // Width available for one column of tracks
        } else {
            // 100 horizontal padding * 2 = 200
            // spacing = 40
            // cover width = 800 * coverScale
            return width - 240.0 - CGFloat(800.0 * coverScale)
        }
    }

    func textWidth(for string: String, fontName: String, fontSize: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
        let actualFontName = fontName == "Custom" ? (preferences.string(forKey: "customFontName") ?? "System") : fontName
        var nsFont: NSFont
        if actualFontName == "System" || actualFontName.isEmpty {
            nsFont = NSFont.systemFont(ofSize: fontSize, weight: weight)
        } else {
            nsFont = NSFont(name: actualFontName, size: fontSize) ?? NSFont.systemFont(ofSize: fontSize, weight: weight)
        }
        let attrString = NSAttributedString(string: string, attributes: [.font: nsFont])
        return attrString.size().width
    }

    func availableTextHeight(layoutMode: String, coverScale: Double) -> CGFloat {
        let height: CGFloat = 1080.0
        if layoutMode == "Center" {
            // Triptych layout track columns have full height except for 60 vertical padding on top and bottom (120 total)
            return height - 120.0
        } else {
            // Left/Right has 80 vertical padding on top and bottom (160 total)
            return height - 160.0
        }
    }

    struct LayoutSimulationResult {
        var titleOverflow: Bool
        var subtitleOverflow: Bool
        var trackOverflow: Bool
    }

    func simulateLayout(titleSize: Double, subtitleSize: Double, trackSize: Double, fontFamily: String, layoutMode: String, trackNumberStyle: Int, isCompilation: Bool, coverScale: Double) -> LayoutSimulationResult {
        var config = FrameViewConfig()
        config.titleFontSize = titleSize
        config.subtitleFontSize = subtitleSize
        config.trackFontSize = trackSize
        config.fontFamily = fontFamily
        config.layoutMode = layoutMode
        config.trackNumberStyle = trackNumberStyle
        config.isCompilation = isCompilation
        config.coverScale = coverScale
        let layout = FrameTextLayout(meta: meta, config: config)
        return LayoutSimulationResult(titleOverflow: layout.titleOverflow,
                                      subtitleOverflow: layout.subtitleOverflow,
                                      trackOverflow: layout.trackOverflow)
    }

    func isTitleOverflowing(titleFontSize: Double, subtitleFontSize: Double, trackFontSize: Double, fontFamily: String, layoutMode: String, trackNumberStyle: Int, isCompilation: Bool, coverScale: Double) -> Bool {
        return simulateLayout(titleSize: titleFontSize, subtitleSize: subtitleFontSize, trackSize: trackFontSize, fontFamily: fontFamily, layoutMode: layoutMode, trackNumberStyle: trackNumberStyle, isCompilation: isCompilation, coverScale: coverScale).titleOverflow
    }

    func isSubtitleOverflowing(titleFontSize: Double, subtitleFontSize: Double, trackFontSize: Double, fontFamily: String, layoutMode: String, trackNumberStyle: Int, isCompilation: Bool, coverScale: Double) -> Bool {
        return simulateLayout(titleSize: titleFontSize, subtitleSize: subtitleFontSize, trackSize: trackFontSize, fontFamily: fontFamily, layoutMode: layoutMode, trackNumberStyle: trackNumberStyle, isCompilation: isCompilation, coverScale: coverScale).subtitleOverflow
    }

    func isTrackOverflowing(titleFontSize: Double, subtitleFontSize: Double, trackFontSize: Double, fontFamily: String, layoutMode: String, trackNumberStyle: Int, isCompilation: Bool, coverScale: Double) -> Bool {
        return simulateLayout(titleSize: titleFontSize, subtitleSize: subtitleFontSize, trackSize: trackFontSize, fontFamily: fontFamily, layoutMode: layoutMode, trackNumberStyle: trackNumberStyle, isCompilation: isCompilation, coverScale: coverScale).trackOverflow
    }

    func autoFitTitle(currentSize: Double, subtitleFontSize: Double, trackFontSize: Double, fontFamily: String, layoutMode: String, trackNumberStyle: Int, isCompilation: Bool, coverScale: Double) -> Double {
        var size = currentSize
        while size > 10 {
            let sim = simulateLayout(titleSize: size, subtitleSize: subtitleFontSize, trackSize: trackFontSize, fontFamily: fontFamily, layoutMode: layoutMode, trackNumberStyle: trackNumberStyle, isCompilation: isCompilation, coverScale: coverScale)
            if !sim.titleOverflow { return size }
            size -= 2
        }
        return size
    }

    func autoFitSubtitle(currentSize: Double, titleFontSize: Double, trackFontSize: Double, fontFamily: String, layoutMode: String, trackNumberStyle: Int, isCompilation: Bool, coverScale: Double) -> Double {
        var size = currentSize
        while size > 10 {
            let sim = simulateLayout(titleSize: titleFontSize, subtitleSize: size, trackSize: trackFontSize, fontFamily: fontFamily, layoutMode: layoutMode, trackNumberStyle: trackNumberStyle, isCompilation: isCompilation, coverScale: coverScale)
            if !sim.subtitleOverflow { return size }
            size -= 2
        }
        return size
    }

    func autoFitTracks(currentSize: Double, titleFontSize: Double, subtitleFontSize: Double, fontFamily: String, layoutMode: String, trackNumberStyle: Int, isCompilation: Bool, coverScale: Double) -> Double {
        var size = currentSize
        while size > 10 {
            let sim = simulateLayout(titleSize: titleFontSize, subtitleSize: subtitleFontSize, trackSize: size, fontFamily: fontFamily, layoutMode: layoutMode, trackNumberStyle: trackNumberStyle, isCompilation: isCompilation, coverScale: coverScale)
            if !sim.trackOverflow { return size }
            size -= 2
        }
        return size
    }

    func resetAll() {
        cancelAlbumLoading()
        session = AlbumSession()
        isHovering = false
    }

    func handleDrop(providers: [NSItemProvider]) {
        guard let provider = providers.first else { return }
        let origin = sessionID

        if provider.canLoadObject(ofClass: URL.self) {
            _ = provider.loadObject(ofClass: URL.self) { item, error in
                if let url = item {
                    Task { @MainActor in
                        guard self.sessionID == origin else { return }
                        self.loadAlbum(from: url)
                    }
                }
            }
        } else {
            // Fallback for older dragging sources
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    Task { @MainActor in
                        guard self.sessionID == origin else { return }
                        self.loadAlbum(from: url)
                    }
                } else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    Task { @MainActor in
                        guard self.sessionID == origin else { return }
                        self.loadAlbum(from: url)
                    }
                }
            }
        }
    }

    func selectFolderWithNSOpenPanel() {
        let origin = sessionID
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true

        let handler: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK, let url = panel.url {
                Task { @MainActor in
                    guard self.sessionID == origin else { return }
                    self.loadAlbum(from: url)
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

    /// Public entry point used by menu, folder picker, drag/drop and optical scan.
    func loadAlbum(from url: URL?) {
        cancelAlbumLoading()
        let action = AlbumTransitionAction.open(AlbumOpenTarget(url: url))
        requestTransition(action)
    }

    func requestCloseAlbum() {
        cancelAlbumLoading()
        requestTransition(.close)
    }

    private var currentEdits: AlbumEditSnapshot {
        AlbumEditSnapshot(session: session, preferences: AlbumPreferenceSnapshot(defaults: preferences))
    }

    var hasUnsavedChanges: Bool {
        let _ = preferenceRevision
        return !meta.tracks.isEmpty && session.savedEdits != currentEdits
    }

    func markCurrentEditsSaved() { session.savedEdits = currentEdits }

    var transitionConfirmationBinding: Binding<AlbumTransitionRequest?> {
        let requestID = pendingTransition?.id
        return Binding(get: { self.pendingTransition }, set: { value in
            if value == nil, self.pendingTransition?.id == requestID { self.pendingTransition = nil }
        })
    }

    private func requestTransition(_ action: AlbumTransitionAction) {
        if hasUnsavedChanges {
            pendingTransition = AlbumTransitionRequest(origin: sessionID, action: action)
        } else {
            performTransition(action)
        }
    }

    func resolveTransition(id: UUID, decision: AlbumTransitionDecision) {
        guard let request = pendingTransition, request.id == id, request.origin == sessionID else { return }
        if decision == .cancel { pendingTransition = nil; return }
        if decision == .save, !saveAlbumSettings() { return }
        pendingTransition = nil
        if decision == .save, case .replace(let prepared) = request.action,
           prepared.session.directory?.standardizedFileURL == activeAlbumDirectory?.standardizedFileURL {
            // A rescan of this same album was prepared before the late save. Read
            // its freshly saved JSON again instead of committing the stale draft.
            performTransition(.open(prepared.target))
            return
        }
        performTransition(request.action)
    }

    private func performTransition(_ action: AlbumTransitionAction) {
        switch action {
        case .close: resetAll()
        case .open(let target): beginLoading(target)
        case .replace(let prepared): commit(prepared)
        }
    }

    private func beginLoading(_ target: AlbumOpenTarget) {
        loadTask?.cancel()
        let operation = UUID()
        let origin = sessionID
        let authorized = currentEdits
        let defaults = AlbumPreferenceSnapshot(defaults: preferences, global: true)
        let includeSubfolders = scanSubfolders
        loadOperationID = operation
        loadingMessage = target.url == nil ? L10n.text("Scanning optical drives...") : L10n.text("Preparing album. Your current album stays open...")
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let prepared = try await self.albumLoader.prepare(target: target, includeSubfolders: includeSubfolders, defaults: defaults)
                guard !Task.isCancelled, self.loadOperationID == operation, self.sessionID == origin else { return }
                self.loadOperationID = nil; self.loadingMessage = nil; self.loadTask = nil
                if prepared.opticalSource != nil {
                    self.pendingOpticalAlbum = PendingOpticalAlbum(origin: origin, prepared: prepared, authorized: authorized)
                    self.statusMessage = L10n.text("Audio CD detected. Choose an import action below; the current album has been kept.")
                } else {
                    self.finishPrepared(prepared, authorized: authorized)
                }
            } catch {
                guard self.loadOperationID == operation, self.sessionID == origin else { return }
                self.loadOperationID = nil; self.loadingMessage = nil; self.loadTask = nil
                self.statusMessage = error is CancellationError ? L10n.text("Loading cancelled. The current album has been kept.") : error.localizedDescription
            }
        }
    }

    private func finishPrepared(_ prepared: PreparedAlbum, authorized: AlbumEditSnapshot) {
        // Edits made while preparing require fresh consent, even if the original request was clean.
        if currentEdits != authorized {
            pendingTransition = AlbumTransitionRequest(origin: sessionID, action: .replace(prepared))
        } else { commit(prepared) }
    }

    private func commit(_ prepared: PreparedAlbum) {
        loadTask?.cancel(); loadTask = nil
        ripOperation?.cancel()
        loadOperationID = nil; loadingMessage = nil
        pendingTransition = nil; pendingOpticalAlbum = nil
        // Both operations are synchronous on MainActor; no intermediate album is exposed across an await.
        prepared.preferences.apply(to: preferences)
        session = prepared.session
        markCurrentEditsSaved()
    }

    @discardableResult
    func cancelAlbumLoading() -> Task<Void, Never>? {
        let cancelledTask = loadTask
        let hadWork = loadOperationID != nil || pendingOpticalAlbum != nil
        loadTask?.cancel(); loadTask = nil
        loadOperationID = nil; loadingMessage = nil
        pendingOpticalAlbum = nil; pendingTransition = nil
        if hadWork { statusMessage = L10n.text("Loading cancelled. The current album has been kept.") }
        return cancelledTask
    }

    func waitForAlbumLoad() async { await loadTask?.value }

    var isPreparingAlbum: Bool { loadOperationID != nil }
    var hasPendingOpticalAlbum: Bool { pendingOpticalAlbum != nil }
    var canReadOpticalDiscDirectly: Bool { preferences.bool(forKey: "allowDirectCDReading") }

    func readOpticalDiscDirectly() {
        guard canReadOpticalDiscDirectly, let pending = pendingOpticalAlbum,
              !pending.isRipping, pending.origin == sessionID else { return }
        pendingOpticalAlbum = nil
        finishPrepared(pending.prepared, authorized: pending.authorized)
    }

    func ripPendingOpticalDisc() {
        guard let pending = pendingOpticalAlbum, !pending.isRipping,
              ripOperation == nil, pending.origin == sessionID, let directory = pending.prepared.opticalSource else { return }
        pendingOpticalAlbum?.isRipping = true
        let requestID = UUID(); ripRequestID = requestID; lastRipReport = nil
        statusMessage = L10n.text("Select destination for ripped tracks...")
        // Only this explicit user action presents the destination picker.
        ripOperation = CDRipManager.shared.ripAudioCD(from: directory, progress: { [weak self] status, fraction in
            guard let self, self.pendingOpticalAlbum?.id == pending.id, self.sessionID == pending.origin else { return }
            self.statusMessage = status + L10n.format(" (%.0f%%)", fraction * 100)
        }) { [weak self] report in
            guard let self, self.ripRequestID == requestID else { return }
            self.ripOperation = nil; self.lastRipReport = report
            guard self.pendingOpticalAlbum?.id == pending.id, self.sessionID == pending.origin else { return }
            self.pendingOpticalAlbum = nil
            if report.isComplete, let url = report.directoryURL {
                if self.currentEdits == pending.authorized { self.beginLoading(AlbumOpenTarget(url: url)) }
                else { self.loadAlbum(from: url) }
            } else { self.statusMessage = report.message + L10n.text(" The current album has been kept.") }
        }
    }

    func cancelPendingRip() { ripOperation?.cancel() }
    var hasActiveRip: Bool { ripOperation != nil }

    func openLastRipFolder() {
        guard let directory = lastRipReport?.directoryURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([directory])
    }

    func openPartialRip() {
        guard let report = lastRipReport, !report.completedFiles.isEmpty, let directory = report.directoryURL else { return }
        loadAlbum(from: directory)
    }

    func dismissRipReport() { lastRipReport = nil }

    func revertToLocalMetadata() {
        guard let local = localInferredMeta else { return }
        self.meta.title = local.title
        self.meta.artist = local.artist
        self.meta.year = local.year
        self.meta.genre = local.genre
        self.hasOnlineOverride = false
        // Embedded covers do not have file URLs. Restore the pre-network image
        // itself (including a saved JSON cover), or remove an online-only cover.
        self.coverImage = session.localInferredCover
        self.meta.coverURL = local.coverURL
        for field in ["title", "artist", "year", "genre", "cover"] { self.meta.fieldOrigins[field] = local.fieldOrigins[field] }
        self.statusMessage = L10n.text("Reverted to local metadata.")
    }

    var needsOnlineMetadata: Bool {
        // Release search supplies title, credit and date, not reliable genre data.
        [("title", meta.title), ("artist", meta.artist), ("year", meta.year)].contains {
            !savedMetadataFields.contains($0.0) && MetadataFetcher.isMissing($0.1)
        } || coverImage == nil
    }

    func metadataFieldBinding(_ field: String, _ key: WritableKeyPath<AlbumMetadata, String>) -> Binding<String> {
        sessionBinding(Binding(get: { self.meta[keyPath: key] }, set: { value in
            guard self.meta[keyPath: key] != value else { return }
            self.meta[keyPath: key] = value
            self.meta.fieldOrigins[field] = .user
        }))
    }

    func searchOnline(query: String,
                          load: MetadataFetcher.Loader = { try await URLSession.shared.data(for: $0) }) async {
        guard !meta.tracks.isEmpty, !isProcessing else { return }

        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            statusMessage = L10n.text("Enter an album title or artist to search online.")
            return
        }

        searchTerm = query
        isProcessing = true
        let sessionID = self.sessionID
        await fillMissingOnlineMetadata(searchTerm: query, load: load)
        if self.sessionID == sessionID { isProcessing = false }
    }

    private func fillMissingOnlineMetadata(searchTerm: String,
                                          load: MetadataFetcher.Loader = { try await URLSession.shared.data(for: $0) }) async {
        let sessionID = self.sessionID
        let requested = meta
        let needsArtwork = coverImage == nil
        statusMessage = L10n.text("Searching MusicBrainz, then linked Bandcamp, for missing metadata...")
        let online = await MetadataFetcher.fetchOnlineMetadata(baseMeta: requested, searchTerm: searchTerm,
                                                               fetchArtwork: needsArtwork, load: load)
        guard !Task.isCancelled, self.sessionID == sessionID else { return }
        guard let online else {
            statusMessage = L10n.text("No matching online information available. Keeping local metadata.")
            return
        }

        let before = meta
        var merged = MetadataFetcher.fillingMissing(meta, from: online, requested: requested,
                                                   protectedFields: savedMetadataFields)
        // Image replacement is a separate user action and may occur mid-request.
        merged.coverURL = meta.coverURL
        meta = merged
        var changed = meta != before
        hasOnlineOverride = hasOnlineOverride || changed

        if needsArtwork, coverImage == nil, let coverURL = online.coverURL {
            let image: NSImage?
            if coverURL.isFileURL {
                image = NSImage(contentsOf: coverURL)
            } else if let (data, response) = try? await load(URLRequest(url: coverURL, timeoutInterval: 15)),
                      let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                image = NSImage(data: data)
            } else {
                image = nil
            }
            guard !Task.isCancelled, self.sessionID == sessionID else { return }
            if coverImage == nil, meta.coverURL == requested.coverURL, let image {
                coverImage = image
                meta.coverURL = coverURL
                changed = true
                hasOnlineOverride = true
            }
        }

        statusMessage = changed ? L10n.text("Missing metadata filled online. Local information preserved.")
            : L10n.text("No missing information to add. Local information preserved.")
    }

    func searchOnlineMetadata() {
        let query = onlineSearchQuery
        guard !query.isEmpty, !isProcessing else { return }
        let origin = sessionID
        Task {
            guard sessionID == origin else { return }
            await searchOnline(query: query)
        }
    }
    // Preview and queued export must resolve the same parent palette, including
    // when exporting only one disc from a multi-disc album.
    func renderMetadata(for disc: Int? = nil, defaults: UserDefaults? = nil) -> AlbumMetadata {
        let defaults = defaults ?? preferences
        var result = meta
        let discs = Set(meta.tracks.map { $0.discNumber ?? 1 })
        result.discBgColors = nil
        result.discTextColors = nil
        result.overrideBgColor = nil
        result.overrideTextColor = nil
        let independent = !meta.hasChapterGrouping && defaults.bool(forKey: "useCustomColors") && defaults.bool(forKey: "separateDiscColors") && discs.count > 1
        if let disc, discs.contains(disc) {
            result.tracks = meta.tracks.filter { ($0.discNumber ?? 1) == disc }
            if discs.count > 1 { result.discTitle = "Disc \(disc)" }
            if independent {
                result.overrideBgColor = AlbumMetadata.validColor(discBgColors[String(disc)])
                result.overrideTextColor = AlbumMetadata.validColor(discTextColors[String(disc)])
            }
        } else if independent {
            result.discBgColors = discBgColors
            result.discTextColors = discTextColors
        }
        return result
    }

    func renderVideo() {
        let origin = sessionID
        let safeTitle = meta.title.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "?", with: "")

        let format = preferences.string(forKey: "outputFormat") ?? "mp4"

        let panel = NSSavePanel()
        let defaultFileName = activeDisc != nil ? "\(safeTitle) (Disc \(activeDisc!)).\(format)" : "\(safeTitle).\(format)"
        panel.nameFieldStringValue = defaultFileName
        panel.allowedContentTypes = [UTType(filenameExtension: format) ?? .mpeg4Movie]

        let handler: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK, let outputURL = panel.url {
                Task { @MainActor in
                    guard self.sessionID == origin else { return }
                    guard self.saveAlbumSettings() else { return }

                    let targetMeta = self.renderMetadata(for: self.activeDisc)

                    let result = RenderQueueManager.shared.enqueue(
                        meta: targetMeta,
                        coverImage: self.coverImage,
                        resolution: self.videoResolution,
                        outputURL: outputURL,
                        securityScopedURL: self.activeSecurityScopedURL,
                        defaults: self.preferences
                    )
                    switch result {
                    case .success: self.statusMessage = L10n.text("Video added to Render Queue.")
                    case .failure(let error): self.statusMessage = error.localizedDescription
                    }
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

    @discardableResult
    func loadAlbumSettings() -> AlbumSettingsData? {
        guard let directory = activeAlbumDirectory else { return nil }
        do {
            guard let loaded = try settingsRepository.load(from: directory) else { return nil }
            AlbumSettingsBridge.apply(loaded, to: &session)
            AlbumSettingsBridge.applying(loaded.settings, to: AlbumPreferenceSnapshot(defaults: preferences)).apply(to: preferences)
            markCurrentEditsSaved()
            return loaded.settings
        } catch {
            settingsWarnings = [L10n.format("Could not load saved settings: %@", error.localizedDescription)]
            statusMessage = settingsWarnings[0]
            return nil
        }
    }

    @discardableResult
    func saveAlbumSettings() -> Bool {
        do {
            let settings = try AlbumSettingsBridge.capture(session: session, preferences: AlbumPreferenceSnapshot(defaults: preferences))
            guard let directory = activeAlbumDirectory else { throw AlbumSettingsError.noAlbumDirectory }
            let accessURL = activeSecurityScopedURL
            let hasAccess = accessURL?.startAccessingSecurityScopedResource() ?? false
            defer { if hasAccess { accessURL?.stopAccessingSecurityScopedResource() } }
            var png: Data?
            if let image = coverImage {
                guard let tiff = image.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: tiff),
                      let encoded = bitmap.representation(using: .png, properties: [:]) else {
                    throw AlbumSettingsError.coverEncodingFailed
                }
                png = encoded
            }
            let result = try settingsRepository.save(settings, coverPNG: png, to: directory)
            settingsWarnings = result.warnings
            markCurrentEditsSaved()
            statusMessage = result.warnings.isEmpty ? L10n.text("Settings saved to album folder.")
                : L10n.text("Settings saved with warnings. Review them in Edit Album Information.")
            return true
        } catch {
            statusMessage = L10n.format("Could not save settings: %@", error.localizedDescription)
            return false
        }
    }

    // MARK: - UndoManager Support

    func registerSliderUndo(undoManager: UndoManager?, key: String, oldValue: Double, newValue: Double) {
        registerAppStorageUndo(undoManager: undoManager, key: key, oldValue: oldValue, newValue: newValue)
    }

    func registerAppStorageUndo<T>(undoManager: UndoManager?, key: String, oldValue: T, newValue: T) {
        guard let undoManager = undoManager else { return }
        let origin = sessionID
        let isAlbumScoped = AlbumPreferenceStore.keys.contains(key)
        undoManager.registerUndo(withTarget: self) { target in
            guard !isAlbumScoped || target.sessionID == origin else { return }
            target.preferences.set(oldValue, forKey: key)
            target.registerAppStorageUndo(undoManager: undoManager, key: key, oldValue: newValue, newValue: oldValue)
        }
    }

    func registerPropertyUndo<T>(undoManager: UndoManager?, keyPath: ReferenceWritableKeyPath<AppViewModel, T>, oldValue: T, newValue: T) {
        guard let undoManager = undoManager else { return }
        let origin = sessionID
        undoManager.registerUndo(withTarget: self) { target in
            guard target.sessionID == origin else { return }
            target[keyPath: keyPath] = oldValue
            target.registerPropertyUndo(undoManager: undoManager, keyPath: keyPath, oldValue: newValue, newValue: oldValue)
        }
    }
}
