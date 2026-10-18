import AppKit
import Observation
import SwiftUI
import XCTest
@testable import Music_Video_Generator

final class AlbumSessionTests: XCTestCase {
    private func withModel(_ body: @MainActor (AppViewModel, UserDefaults) throws -> Void) rethrows {
        try MainActor.assumeIsolated {
            let name = "AlbumSessionTests-\(UUID())"
            let defaults = UserDefaults(suiteName: name)!
            defer { defaults.removePersistentDomain(forName: name) }
            try body(AppViewModel(defaults: defaults), defaults)
        }
    }

    func testMissingDiscTagsUseDiscOneForSelectionAndIndependentPalettes() {
        withModel { model, defaults in
            XCTAssertTrue(model.meta.discs.isEmpty)
            model.meta.tracks = [Track(title: "Untagged", filePath: "/one", duration: 1),
                                 Track(title: "Tagged", filePath: "/two", discNumber: 2, duration: 1)]
            XCTAssertEqual(model.meta.discs, [1, 2])
            XCTAssertEqual(model.meta.discHeading(for: 1)?.title, "Disc 1")
            model.albumPreferences.appearance.useCustomColors = true
            model.albumPreferences.appearance.separateDiscColors = true
            model.discColorBinding(disc: 1, text: false).wrappedValue = [0.2, 0.3, 0.4]
            let first = model.renderMetadata(for: 1)
            XCTAssertEqual(first.tracks.map(\.title), ["Untagged"])
            XCTAssertEqual(first.overrideBgColor, [0.2, 0.3, 0.4])
            model.meta.tracks.removeLast()
            XCTAssertEqual(model.meta.discs, [1])
            XCTAssertNil(model.renderMetadata(for: 1).overrideBgColor,
                         "A retained multi-disc palette must not apply to a single-disc album")
        }
    }

    func testTracklistPreparationPreservesSourceOrderBlankNumbersAndDiscFiltering() {
        var meta = AlbumMetadata()
        meta.tracks = [Track(title: "Opening", filePath: "/a", duration: 1),
                       Track(title: "Wait", filePath: "/b", discNumber: 1, duration: 1, detectedBlank: true),
                       Track(title: "Wait 2", filePath: "/c", discNumber: 1, duration: 1, detectedBlank: true),
                       Track(title: "Second disc", filePath: "/d", discNumber: 2, duration: 1),
                       Track(title: "Return", filePath: "/e", discNumber: 1, duration: 1)]
        let all = meta.tracklistRows()
        XCTAssertEqual(all.map(\.id), meta.tracks.map(\.id))
        XCTAssertEqual(all.map(\.sourceIndex), [0, 1, 2, 3, 4])
        XCTAssertEqual(all.map(\.numberInDisc), [1, 2, 3, 1, 4])
        XCTAssertEqual(all.map(\.startsDisc), [true, false, false, true, true])
        XCTAssertEqual(all.map(\.startsBlankInterval), [false, true, false, false, false])
        let first = meta.tracklistRows(for: 1)
        XCTAssertEqual(first.map(\.sourceIndex), [0, 1, 2, 4])
        XCTAssertEqual(first.map(\.displayIndex), [0, 1, 2, 3])
        XCTAssertEqual(first.map(\.numberInDisc), [1, 2, 3, 4])
        XCTAssertEqual(first.map(\.startsDisc), [true, false, false, false])
        XCTAssertTrue(meta.tracklistRows(for: 9).isEmpty)
        meta.tracks[0].coverOnlyOverride = true
        XCTAssertEqual(meta.tracklistRows(for: 1).map(\.startsBlankInterval), [true, false, false, false])
    }

    func testAlbumPreferencesAreIsolatedEvenWhenModelsShareOneDefaultsSuite() {
        withModel { first, defaults in
            let second = AppViewModel(defaults: defaults)
            let before = defaults.dictionaryRepresentation()
            first.albumPreferences.appearance.titleFontSize = 92
            first.albumPreferences.export.container = .mov
            XCTAssertEqual(second.albumPreferences, .factory)
            XCTAssertEqual(defaults.dictionaryRepresentation() as NSDictionary, before as NSDictionary,
                           "Current edits must not write legacy working preferences")
            first.resetAll()
            XCTAssertEqual(first.albumPreferences, .factory)
        }
    }

    func testGlobalDefaultsAffectFutureSessionsWithoutChangingCurrentEdits() {
        withModel { model, defaults in
            model.meta.tracks = [Track(title: "Song", filePath: "/song", duration: 1)]
            model.albumPreferences.appearance.titleFontSize = 88
            model.markCurrentEditsSaved()
            model.updateSettings(scope: .defaults) { $0.appearance.titleFontSize = 72 }
            XCTAssertEqual(model.albumPreferences.appearance.titleFontSize, 88)
            XCTAssertFalse(model.hasUnsavedChanges)
            let next = AppViewModel(defaults: defaults)
            XCTAssertEqual(next.albumPreferences.appearance.titleFontSize, 72)
            model.resetAll()
            XCTAssertEqual(model.albumPreferences.appearance.titleFontSize, 72)
        }
    }

    func testRenderQueueFreezesSessionSettingsWithoutReadingLegacyWorkingValues() throws {
        try withModel { model, defaults in
            defaults.set(12, forKey: "titleFontSize")
            model.albumPreferences.appearance.titleFontSize = 88
            model.albumPreferences.export.resolution = .sd
            model.albumPreferences.export.frameRate = 60
            let config = RenderConfiguration(album: model.albumPreferences, performanceDefaults: defaults)
            let queue = RenderQueueManager(notificationsEnabled: false, renderer: { _, _, _ in })
            let output = FileManager.default.temporaryDirectory.appendingPathComponent("MVTypedQueue-\(UUID()).mp4")
            let job = try queue.enqueueSnapshot(meta: model.meta, coverImage: nil, configuration: config,
                outputURL: output, securityScopedURL: nil).get()
            model.albumPreferences.appearance.titleFontSize = 40
            model.resetAll()
            XCTAssertEqual(job.configuration.frame.titleFontSize, 88)
            XCTAssertEqual(job.configuration.resolution, .sd)
            XCTAssertEqual(job.configuration.frameRate, 60)
        }
    }

    func testSessionSettingsSaveAndReopenWithoutLeakingIntoDefaults() throws {
        try withModel { model, defaults in
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MVTypedSettings-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let track = Track(title: "Song", filePath: directory.appendingPathComponent("song.wav").path, duration: 1)
            model.activeAlbumDirectory = directory; model.meta.tracks = [track]
            model.albumPreferences.appearance.layout = .right
            model.albumPreferences.appearance.titleFontSize = 92
            model.albumPreferences.export.container = .mov
            let expected = model.albumPreferences
            XCTAssertTrue(model.saveAlbumSettings())
            let reopened = AppViewModel(defaults: defaults)
            XCTAssertEqual(reopened.albumPreferences, .factory)
            reopened.activeAlbumDirectory = directory; reopened.meta.tracks = [track]
            XCTAssertNotNil(reopened.loadAlbumSettings())
            XCTAssertEqual(reopened.albumPreferences, expected)
            XCTAssertFalse(reopened.hasUnsavedChanges)
        }
    }

    func testResetReplacesAllAlbumStateAndIdentity() {
        withModel { model, _ in
            let originalID = model.sessionID
            model.meta.title = "Old"; model.meta.tracks = [Track(title: "Old", filePath: "/old", duration: 1)]
            model.coverImage = NSImage(size: NSSize(width: 1, height: 1)); model.imageToCrop = model.coverImage
            model.activeAlbumDirectory = URL(fileURLWithPath: "/old")
            model.discBgColors = ["1": [0, 0, 0]]; model.discTextColors = ["1": [1, 1, 1]]
            model.localInferredMeta = model.meta; model.hasOnlineOverride = true
            model.activeDisc = 2; model.previewDisc = 1; model.searchTerm = "Old"
            model.settingsWarnings = ["Old"]; model.isProcessing = true; model.renderProgress = 0.5
            model.resetAll()
            XCTAssertNotEqual(model.sessionID, originalID)
            XCTAssertTrue(model.meta.tracks.isEmpty); XCTAssertTrue(model.meta.title.isEmpty)
            XCTAssertNil(model.coverImage); XCTAssertNil(model.imageToCrop); XCTAssertNil(model.activeAlbumDirectory)
            XCTAssertNil(model.localInferredMeta); XCTAssertFalse(model.hasOnlineOverride)
            XCTAssertTrue(model.discBgColors.isEmpty); XCTAssertTrue(model.discTextColors.isEmpty)
            XCTAssertNil(model.activeDisc); XCTAssertNil(model.previewDisc); XCTAssertTrue(model.searchTerm.isEmpty)
            XCTAssertTrue(model.settingsWarnings.isEmpty); XCTAssertFalse(model.isProcessing); XCTAssertNil(model.renderProgress)
        }
    }

    func testSessionValueSnapshotsDoNotShareMetadataMutation() {
        var original = AlbumSession(); original.meta.title = "Before"
        var copy = original
        copy.meta.title = "After"; copy.discBgColors["1"] = [1, 0, 0]
        XCTAssertEqual(original.meta.title, "Before"); XCTAssertTrue(original.discBgColors.isEmpty)
        XCTAssertEqual(original.id, copy.id) // Copies represent the same session, not a new one.
        XCTAssertNotEqual(original.id, AlbumSession().id)
    }

    func testResourceAccessIsBalancedAndSharedAcrossOutstandingWork() {
        let url = URL(fileURLWithPath: "/fixture")
        var starts = 0; var stops = 0
        var owner: AlbumResourceAccess? = AlbumResourceAccess(url: url, start: { _ in starts += 1; return true }, stop: { _ in stops += 1 })
        var pendingWork = owner
        owner = nil
        XCTAssertEqual(starts, 1); XCTAssertEqual(stops, 0); XCTAssertEqual(pendingWork?.url, url)
        pendingWork = nil
        XCTAssertEqual(stops, 1)
    }

    func testFailedResourceAcquisitionDoesNotReleaseUnownedAccess() {
        var stops = 0
        let lease = AlbumResourceAccess(url: URL(fileURLWithPath: "/fixture"), start: { _ in false }, stop: { _ in stops += 1 })
        XCTAssertNil(lease); XCTAssertEqual(stops, 0)
    }

    func testRetainedBindingCannotWriteAfterSessionReplacementEvenWithSameTrackIDs() {
        withModel { model, _ in
            model.meta.title = "Old"
            let binding = model.sessionBinding(Binding(get: { model.meta.title }, set: { model.meta.title = $0 }))
            binding.wrappedValue = "Edited"
            XCTAssertEqual(model.meta.title, "Edited")
            model.resetAll(); model.meta.title = "New"
            binding.wrappedValue = "Stale"
            XCTAssertEqual(model.meta.title, "New")
            XCTAssertEqual(binding.wrappedValue, "Old") // Safe snapshot, not the new session's data.
        }
    }

    func testDiscAndChapterBindingsCannotCrossSessionEvenWhenIDsAreReused() {
        withModel { model, defaults in
            model.albumPreferences.appearance.useCustomColors = true; model.albumPreferences.appearance.separateDiscColors = true
            let chapter = AlbumChapter(title: "Work")
            let tracks = [Track(title: "One", filePath: "/one", discNumber: 1, duration: 1, chapterID: chapter.id),
                          Track(title: "Two", filePath: "/two", discNumber: 2, duration: 1)]
            model.meta.tracks = tracks; model.meta.chapters = [chapter]; model.meta.separateChapterColors = true
            let disc = model.discColorBinding(disc: 1, text: false)
            let work = model.chapterColorBinding(chapterID: chapter.id, anchorTrackID: tracks[0].id, text: true, requireEnabled: true)
            let name = model.discNameBinding(disc: 1, anchorTrackID: tracks[0].id)
            disc.wrappedValue = [0, 0, 1]; work.wrappedValue = [1, 1, 1]
            XCTAssertNil(model.discBgColors["1"], "Chapter grouping makes disc palettes inactive"); XCTAssertNotNil(model.meta.chapters[0].textColor)
            model.resetAll()
            model.meta.tracks = tracks; model.meta.chapters = [chapter]; model.meta.separateChapterColors = true
            disc.wrappedValue = [1, 0, 0]; work.wrappedValue = [0, 1, 0]; name.wrappedValue = "Stale"
            XCTAssertTrue(model.discBgColors.isEmpty); XCTAssertNil(model.meta.chapters[0].textColor); XCTAssertTrue(model.meta.discNames.isEmpty)
        }
    }

    func testDiscBindingChecksCurrentModeMembershipAndColorShape() {
        withModel { model, defaults in
            model.albumPreferences.appearance.useCustomColors = true; model.albumPreferences.appearance.separateDiscColors = true
            model.meta.tracks = [Track(title: "One", filePath: "/one", discNumber: 1, duration: 1)]
            let color = model.discColorBinding(disc: 1, text: false)
            color.wrappedValue = [0, 0, 0]
            XCTAssertTrue(model.discBgColors.isEmpty)
            model.meta.tracks.append(Track(title: "Two", filePath: "/two", discNumber: 2, duration: 1))
            color.wrappedValue = [0.2, 0.3, 0.4]
            XCTAssertEqual(model.discBgColors["1"], [0.2, 0.3, 0.4])
            color.wrappedValue = [1]
            XCTAssertEqual(model.discBgColors["1"], [0.2, 0.3, 0.4])
            model.albumPreferences.appearance.separateDiscColors = false; color.wrappedValue = [1, 1, 1]
            XCTAssertEqual(model.discBgColors["1"], [0.2, 0.3, 0.4])
            model.albumPreferences.appearance.separateDiscColors = true
            model.discColorBinding(disc: 9, text: false).wrappedValue = [1, 1, 1]
            XCTAssertNil(model.discBgColors["9"])
        }
    }

    func testPropertyUndoAndRedoRemainValidWithinSession() {
        withModel { model, _ in
            let undo = UndoManager(); undo.groupsByEvent = false
            model.meta.title = "After"
            undo.beginUndoGrouping()
            model.registerPropertyUndo(undoManager: undo, keyPath: \.meta.title, oldValue: "Before", newValue: "After")
            undo.endUndoGrouping()
            undo.undo(); XCTAssertEqual(model.meta.title, "Before")
            undo.redo(); XCTAssertEqual(model.meta.title, "After")
        }
    }

    func testOldPropertyUndoCannotRestorePreviousAlbum() {
        withModel { model, _ in
            let undo = UndoManager(); undo.groupsByEvent = false
            undo.beginUndoGrouping()
            model.registerPropertyUndo(undoManager: undo, keyPath: \.meta.title, oldValue: "Old", newValue: "Edited")
            undo.endUndoGrouping()
            model.resetAll(); model.meta.title = "New"
            undo.undo()
            XCTAssertEqual(model.meta.title, "New"); XCTAssertFalse(undo.canRedo)
        }
    }

    func testPreferenceUndoUsesInjectedStoreAndCannotCrossSession() {
        withModel { model, defaults in
            let undo = UndoManager(); undo.groupsByEvent = false
            model.albumPreferences.appearance.titleFontSize = 80.0
            undo.beginUndoGrouping()
            model.registerPreferenceUndo(undoManager: undo, key: "titleFontSize", oldValue: 64.0, newValue: 80.0)
            undo.endUndoGrouping()
            undo.undo(); XCTAssertEqual(model.albumPreferences.appearance.titleFontSize, 64)
            undo.redo(); XCTAssertEqual(model.albumPreferences.appearance.titleFontSize, 80)
            model.resetAll(); model.albumPreferences.appearance.titleFontSize = 70.0
            undo.undo(); XCTAssertEqual(model.albumPreferences.appearance.titleFontSize, 70)
        }
    }

    func testComputedCompatibilityPropertiesStillNotifyObservation() {
        withModel { model, _ in
            let metadataChanged = expectation(description: "Metadata observation")
            let colorsChanged = expectation(description: "Disc color observation")
            withObservationTracking { _ = model.meta.title } onChange: { metadataChanged.fulfill() }
            model.meta.title = "Observed"
            withObservationTracking { _ = model.discBgColors } onChange: { colorsChanged.fulfill() }
            model.discBgColors["1"] = [0, 0, 0]
            wait(for: [metadataChanged, colorsChanged], timeout: 0.1)
        }
    }

    func testGlobalDefaultUndoIsIndependentOfAlbumSession() {
        withModel { model, defaults in
            let undo = UndoManager(); undo.groupsByEvent = false
            let key = AlbumPreferenceStore.globalKey("titleFontSize")
            defaults.set(80.0, forKey: key)
            undo.beginUndoGrouping()
            model.registerPreferenceUndo(undoManager: undo, key: key, oldValue: 64.0, newValue: 80.0)
            undo.endUndoGrouping()
            model.resetAll()
            undo.undo(); XCTAssertEqual(defaults.double(forKey: key), 64)
            undo.redo(); XCTAssertEqual(defaults.double(forKey: key), 80)
        }
    }

    func testRenderMetadataSnapshotSurvivesSessionReset() {
        withModel { model, _ in
            model.meta.title = "Queued album"; model.meta.tracks = [Track(title: "One", filePath: "/one", duration: 1)]
            let snapshot = model.renderMetadata()
            model.resetAll(); model.meta.title = "New"
            XCTAssertEqual(snapshot.title, "Queued album"); XCTAssertEqual(snapshot.tracks.count, 1)
        }
    }
}
