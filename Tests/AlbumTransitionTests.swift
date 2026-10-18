import AppKit
import XCTest
@testable import Music_Video_Generator

private actor TransitionScanGate {
    let started: XCTestExpectation
    private var continuation: CheckedContinuation<AlbumScanResult?, Never>?
    private var nextStarted: XCTestExpectation?
    init(started: XCTestExpectation) { self.started = started }
    func scan() async -> AlbumScanResult? {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            if let nextStarted { self.nextStarted = nil; nextStarted.fulfill() }
            else { started.fulfill() }
        }
    }
    func finish(_ result: AlbumScanResult?) {
        let pending = continuation; continuation = nil; pending?.resume(returning: result)
    }
    func armNextStart(_ expectation: XCTestExpectation) { nextStarted = expectation }
}

final class AlbumTransitionTests: XCTestCase {
    private func fixture(_ body: @MainActor (AppViewModel, UserDefaults, URL, TransitionScanGate, XCTestExpectation) throws -> Void) throws {
        try MainActor.assumeIsolated {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MVTransition-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let suite = "MVTransition-\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defer {
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: directory)
            }
            let started = XCTestExpectation(description: "Stub scanner started")
            // Some tests deliberately never start a scan.
            started.isInverted = true
            let gate = TransitionScanGate(started: started)
            let loader = AlbumLoader(scan: { _, _ in await gate.scan() }, localMetadata: { _, _ in AlbumMetadata() }, loadOnline: false,
                                     isAudioCD: { $0.path.hasPrefix("/Volumes/") })
            let model = AppViewModel(defaults: defaults, loader: loader)
            model.activeAlbumDirectory = directory
            model.meta.title = "Original"; model.meta.artist = "Artist"; model.meta.year = "2000"
            model.meta.tracks = [Track(title: "One", filePath: directory.appendingPathComponent("one.flac").path, duration: 10)]
            model.markCurrentEditsSaved()
            try body(model, defaults, directory, gate, started)
            model.resetAll()
        }
    }

    @MainActor
    private func scanResult(_ directory: URL, title: String = "New") -> AlbumScanResult {
        ([Track(title: "New track", filePath: directory.appendingPathComponent("new.flac").path, duration: 5)], directory, title, "New artist", "2026", "Jazz", nil)
    }

    @MainActor
    private func finish(_ gate: TransitionScanGate, model: AppViewModel, result: AlbumScanResult?, cancelled: Task<Void, Never>? = nil,
                        check: @escaping @MainActor () -> Void) {
        let done = expectation(description: "Prepared operation completed")
        Task { @MainActor in
            await gate.finish(result)
            if let cancelled { await cancelled.value } else { await model.waitForAlbumLoad() }
            check()
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }

    func testDirtyTrackingIgnoresRuntimeStateAndGlobalDefaults() throws {
        try fixture { model, defaults, _, _, _ in
            XCTAssertFalse(model.hasUnsavedChanges)
            model.searchTerm = "Search"; model.previewDisc = 1; model.statusMessage = "Status"; model.renderProgress = 0.5
            defaults.set(99.0, forKey: AlbumPreferenceStore.globalKey("titleFontSize"))
            XCTAssertFalse(model.hasUnsavedChanges)
            model.meta.title = "Edited"; XCTAssertTrue(model.hasUnsavedChanges)
            model.meta.title = "Original"; XCTAssertFalse(model.hasUnsavedChanges)
            model.albumPreferences.appearance.titleFontSize = 70.0; XCTAssertTrue(model.hasUnsavedChanges)
            model.albumPreferences.appearance.titleFontSize = 64.0; XCTAssertFalse(model.hasUnsavedChanges)
        }
    }

    func testDirtyTrackingIncludesChaptersCoverDiscColorsAndOutputProfile() throws {
        try fixture { model, defaults, _, _, _ in
            model.meta.chapters = [AlbumChapter(title: "Work")]; XCTAssertTrue(model.hasUnsavedChanges)
            model.markCurrentEditsSaved(); XCTAssertFalse(model.hasUnsavedChanges)
            model.discBgColors["1"] = [0.2, 0.3, 0.4]; XCTAssertTrue(model.hasUnsavedChanges)
            model.markCurrentEditsSaved()
            model.coverImage = NSImage(size: NSSize(width: 1, height: 1)); XCTAssertTrue(model.hasUnsavedChanges)
            model.markCurrentEditsSaved()
            model.albumPreferences.export.container = .mov; XCTAssertTrue(model.hasUnsavedChanges)
        }
    }

    func testCancelDirtyOpenPreservesSessionAndDoesNotStartScan() throws {
        try fixture { model, defaults, directory, _, started in
            model.meta.title = "Edited"; let origin = model.sessionID
            let colors = model.albumPreferences.appearance.background.red
            model.loadAlbum(from: directory.appendingPathComponent("other"))
            let request = try XCTUnwrap(model.pendingTransition)
            XCTAssertFalse(model.isPreparingAlbum)
            model.resolveTransition(id: request.id, decision: .cancel)
            XCTAssertNil(model.pendingTransition); XCTAssertEqual(model.sessionID, origin); XCTAssertEqual(model.meta.title, "Edited")
            XCTAssertEqual(model.albumPreferences.appearance.background.red, colors)
            wait(for: [started], timeout: 0.02)
        }
    }

    func testSaveFailureKeepsConfirmationAndOriginalJSON() throws {
        try fixture { model, _, directory, _, _ in
            let json = directory.appendingPathComponent(".mv_settings.json")
            let malformed = Data("broken".utf8); try malformed.write(to: json)
            model.meta.title = "Edited"; let origin = model.sessionID
            model.requestCloseAlbum()
            let request = try XCTUnwrap(model.pendingTransition)
            model.resolveTransition(id: request.id, decision: .save)
            XCTAssertEqual(model.pendingTransition?.id, request.id); XCTAssertEqual(model.sessionID, origin)
            XCTAssertTrue(model.hasUnsavedChanges); XCTAssertTrue(model.statusMessage.contains("Could not save"))
            XCTAssertEqual(try Data(contentsOf: json), malformed)
        }
    }

    func testCleanCloseDoesNotAskAndDirtySaveCloseWritesBeforeReset() throws {
        try fixture { model, _, directory, _, _ in
            model.meta.title = "Saved edit"
            model.requestCloseAlbum()
            let request = try XCTUnwrap(model.pendingTransition)
            model.resolveTransition(id: request.id, decision: .save)
            XCTAssertTrue(model.meta.tracks.isEmpty); XCTAssertNil(model.pendingTransition)
            XCTAssertEqual(try AlbumSettingsRepository().load(from: directory)?.settings.metaTitle, "Saved edit")
            let emptyID = model.sessionID
            model.requestCloseAlbum()
            XCTAssertNil(model.pendingTransition); XCTAssertNotEqual(model.sessionID, emptyID)
        }
    }

    func testFailedPreparationKeepsUnsavedAlbumAfterDiscardConsent() throws {
        try fixture { model, defaults, directory, gate, started in
            model.meta.title = "Edited"; model.albumPreferences.appearance.background.red = 0.7
            let origin = model.sessionID
            model.loadAlbum(from: directory.appendingPathComponent("empty"))
            let request = try XCTUnwrap(model.pendingTransition)
            started.isInverted = false
            model.resolveTransition(id: request.id, decision: .discard)
            wait(for: [started], timeout: 5)
            finish(gate, model: model, result: ([], directory, nil, nil, nil, nil, nil)) {
                XCTAssertEqual(model.sessionID, origin); XCTAssertEqual(model.meta.title, "Edited")
                XCTAssertTrue(model.hasUnsavedChanges); XCTAssertEqual(model.albumPreferences.appearance.background.red, 0.7)
                XCTAssertFalse(model.isProcessing)
            }
        }
    }

    func testPreparationDoesNotReplaceSessionOrPreferencesUntilReady() throws {
        try fixture { model, defaults, directory, gate, started in
            let origin = model.sessionID
            model.albumPreferences.appearance.background.red = 0.8; model.markCurrentEditsSaved()
            started.isInverted = false
            model.loadAlbum(from: directory)
            XCTAssertEqual(model.sessionID, origin); XCTAssertEqual(model.meta.title, "Original")
            XCTAssertEqual(model.albumPreferences.appearance.background.red, 0.8)
            wait(for: [started], timeout: 5)
            finish(gate, model: model, result: scanResult(directory)) {
                XCTAssertNotEqual(model.sessionID, origin); XCTAssertEqual(model.meta.title, "New")
                XCTAssertEqual(model.albumPreferences.appearance.background.red, 0.2)
                XCTAssertFalse(model.hasUnsavedChanges)
            }
        }
    }

    func testEditsDuringPreparationRequireFreshConsentAndCancelKeepsThem() throws {
        try fixture { model, _, directory, gate, started in
            let origin = model.sessionID
            started.isInverted = false; model.loadAlbum(from: directory)
            wait(for: [started], timeout: 5)
            model.meta.title = "Edited while scanning"
            finish(gate, model: model, result: scanResult(directory)) {
                XCTAssertEqual(model.sessionID, origin); XCTAssertNotNil(model.pendingTransition)
                let request = model.pendingTransition!
                model.resolveTransition(id: request.id, decision: .cancel)
                XCTAssertEqual(model.meta.title, "Edited while scanning"); XCTAssertTrue(model.hasUnsavedChanges)
            }
        }
    }

    func testFreshDiscardConsentCommitsPreparedAlbumWithoutRescanning() throws {
        try fixture { model, _, directory, gate, started in
            started.isInverted = false; model.loadAlbum(from: directory)
            wait(for: [started], timeout: 5); model.meta.title = "Late edit"
            finish(gate, model: model, result: scanResult(directory)) {
                let request = model.pendingTransition!
                model.resolveTransition(id: request.id, decision: .discard)
                XCTAssertEqual(model.meta.title, "New"); XCTAssertNil(model.pendingTransition)
                XCTAssertFalse(model.isPreparingAlbum); XCTAssertFalse(model.hasUnsavedChanges)
            }
        }
    }

    func testCancelledScanLateResultCannotReplaceCurrentAlbum() throws {
        try fixture { model, _, directory, gate, started in
            let origin = model.sessionID
            started.isInverted = false; model.loadAlbum(from: directory)
            wait(for: [started], timeout: 5)
            let cancelled = model.cancelAlbumLoading()
            model.meta.title = "Kept edit"
            finish(gate, model: model, result: scanResult(directory), cancelled: cancelled) {
                XCTAssertEqual(model.sessionID, origin); XCTAssertEqual(model.meta.title, "Kept edit")
                XCTAssertFalse(model.isPreparingAlbum); XCTAssertNil(model.pendingTransition)
            }
        }
    }

    func testStaleConfirmationCannotApplyToNewRequest() throws {
        try fixture { model, _, directory, _, _ in
            model.meta.title = "Edited"
            model.loadAlbum(from: directory)
            let old = try XCTUnwrap(model.pendingTransition)
            model.requestCloseAlbum()
            let current = try XCTUnwrap(model.pendingTransition)
            model.resolveTransition(id: old.id, decision: .discard)
            XCTAssertEqual(model.pendingTransition?.id, current.id); XCTAssertFalse(model.meta.tracks.isEmpty)
        }
    }

    func testSuccessfulSaveRefreshesBaselineButFailedSaveDoesNot() throws {
        try fixture { model, _, directory, _, _ in
            model.meta.title = "Saved"
            XCTAssertTrue(model.saveAlbumSettings()); XCTAssertFalse(model.hasUnsavedChanges)
            model.meta.title = "Unsaved"
            try Data("broken".utf8).write(to: directory.appendingPathComponent(".mv_settings.json"))
            XCTAssertFalse(model.saveAlbumSettings()); XCTAssertTrue(model.hasUnsavedChanges)
        }
    }

    func testStagedSettingsOverrideGlobalDefaultsWithoutTouchingCurrentUntilCommit() throws {
        try fixture { model, defaults, directory, gate, started in
            var settings = AlbumSettingsData(); settings.metaTitle = "Saved new title"; settings.bgR = 0.9
            try AlbumSettingsRepository().save(settings, coverPNG: nil, to: directory)
            model.albumPreferences.appearance.background.red = 0.7; model.markCurrentEditsSaved()
            started.isInverted = false; model.loadAlbum(from: directory)
            wait(for: [started], timeout: 5)
            XCTAssertEqual(model.albumPreferences.appearance.background.red, 0.7)
            finish(gate, model: model, result: scanResult(directory)) {
                XCTAssertEqual(model.meta.title, "Saved new title")
                XCTAssertEqual(model.albumPreferences.appearance.background.red, 0.9)
                XCTAssertFalse(model.hasUnsavedChanges)
            }
        }
    }

    func testOpticalScanWaitsForUserActionWithoutReplacingAlbum() throws {
        try fixture { model, defaults, _, gate, started in
            let origin = model.sessionID
            started.isInverted = false; model.loadAlbum(from: nil)
            wait(for: [started], timeout: 5)
            let disc = URL(fileURLWithPath: "/Volumes/Fixture Audio CD")
            let result: AlbumScanResult = ([Track(title: "CD", filePath: disc.appendingPathComponent("01.aiff").path, duration: 1)], disc, "CD", nil, nil, nil, nil)
            finish(gate, model: model, result: result) {
                XCTAssertTrue(model.hasPendingOpticalAlbum); XCTAssertEqual(model.sessionID, origin)
                model.readOpticalDiscDirectly(); XCTAssertEqual(model.sessionID, origin)
                defaults.set(true, forKey: "allowDirectCDReading")
                model.readOpticalDiscDirectly()
                XCTAssertFalse(model.hasPendingOpticalAlbum); XCTAssertNotEqual(model.sessionID, origin)
                XCTAssertEqual(model.meta.title, "CD")
            }
        }
    }

    func testPreferenceBridgeRoundTripsEveryAlbumKey() throws {
        try fixture { model, defaults, _, _, _ in
            let bools = ["isCompilation", "useCustomColors", "separateDiscColors"]
            let ints = ["trackNumberStyle", "videoFramerate"]
            var current = AlbumPreferenceSnapshot(preferences: model.albumPreferences)
            for key in AlbumPreferenceStore.keys {
                if bools.contains(key) { current.values[key] = !(current.values[key] as! Bool) }
                else if ints.contains(key) { current.values[key] = (current.values[key] as! Int) + 1 }
                else if let string = current.values[key] as? String { current.values[key] = string + " changed" }
                else { current.values[key] = (current.values[key] as! Double) + 0.1 }
            }
            let settings = try AlbumSettingsBridge.capture(session: model.session, preferences: current)
            let restored = AlbumSettingsBridge.applying(settings, to: AlbumPreferenceSnapshot(defaults: defaults, global: true))
            XCTAssertEqual(current, restored)
        }
    }

    func testRevertRestoresEmbeddedOfflineCoverAndOriginsWithoutChangingTracks() throws {
        try fixture { model, _, directory, gate, started in
            let embedded = NSImage(size: NSSize(width: 2, height: 2))
            started.isInverted = false; model.loadAlbum(from: directory)
            wait(for: [started], timeout: 5)
            let result: AlbumScanResult = ([Track(title: "Local", filePath: directory.appendingPathComponent("local.flac").path, duration: 5)], directory, "Offline", "Artist", nil, nil, embedded)
            finish(gate, model: model, result: result) {
                XCTAssertTrue(model.coverImage === embedded)
                let tracks = model.meta.tracks.map(\.id)
                model.meta.title = "Online"
                model.meta.coverURL = URL(string: "https://example.invalid/cover.jpg")
                model.meta.fieldOrigins["title"] = .musicBrainz
                model.coverImage = NSImage(size: NSSize(width: 3, height: 3))
                model.hasOnlineOverride = true
                model.revertToLocalMetadata()
                XCTAssertEqual(model.meta.title, "Offline")
                XCTAssertNil(model.meta.coverURL)
                XCTAssertTrue(model.coverImage === embedded)
                XCTAssertFalse(model.hasOnlineOverride)
                XCTAssertEqual(model.meta.fieldOrigins["title"], model.localInferredMeta?.fieldOrigins["title"])
                XCTAssertEqual(model.meta.tracks.map(\.id), tracks)
            }
        }
    }

    func testNoScanResultKeepsOriginalAlbum() throws {
        try fixture { model, _, directory, gate, started in
            let origin = model.sessionID
            started.isInverted = false; model.loadAlbum(from: directory)
            wait(for: [started], timeout: 5)
            finish(gate, model: model, result: nil) {
                XCTAssertEqual(model.sessionID, origin); XCTAssertEqual(model.meta.title, "Original")
                XCTAssertFalse(model.isProcessing); XCTAssertFalse(model.hasUnsavedChanges)
            }
        }
    }

    func testSaveBeforeOpenPersistsOldAlbumBeforePreparingNewOne() throws {
        try fixture { model, _, directory, gate, started in
            let newDirectory = directory.appendingPathComponent("new")
            model.meta.title = "Save first"
            started.isInverted = false; model.loadAlbum(from: newDirectory)
            let request = try XCTUnwrap(model.pendingTransition)
            model.resolveTransition(id: request.id, decision: .save)
            wait(for: [started], timeout: 5)
            XCTAssertEqual(try AlbumSettingsRepository().load(from: directory)?.settings.metaTitle, "Save first")
            XCTAssertEqual(model.meta.title, "Save first"); XCTAssertFalse(model.hasUnsavedChanges)
            finish(gate, model: model, result: scanResult(newDirectory)) {
                XCTAssertEqual(model.meta.title, "New"); XCTAssertFalse(model.hasUnsavedChanges)
            }
        }
    }

    func testLateSaveWhileReopeningSameFolderRepreparesFreshJSON() throws {
        try fixture { model, _, directory, gate, started in
            started.isInverted = false; model.loadAlbum(from: directory)
            wait(for: [started], timeout: 5)
            model.meta.title = "Late saved title"
            var requestID: UUID?
            finish(gate, model: model, result: scanResult(directory)) {
                requestID = model.pendingTransition?.id
                XCTAssertNotNil(requestID)
            }
            let secondStarted = XCTestExpectation(description: "Reprepare after late save")
            let request = try XCTUnwrap(requestID)
            Task { @MainActor in
                await gate.armNextStart(secondStarted)
                model.resolveTransition(id: request, decision: .save)
            }
            wait(for: [secondStarted], timeout: 5)
            XCTAssertEqual(try AlbumSettingsRepository().load(from: directory)?.settings.metaTitle, "Late saved title")
            finish(gate, model: model, result: scanResult(directory)) {
                XCTAssertEqual(model.meta.title, "Late saved title")
                XCTAssertFalse(model.hasUnsavedChanges); XCTAssertNil(model.pendingTransition)
            }
        }
    }
}
