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
            defaults.set(true, forKey: "useCustomColors"); defaults.set(true, forKey: "separateDiscColors")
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
            defaults.set(true, forKey: "useCustomColors"); defaults.set(true, forKey: "separateDiscColors")
            model.meta.tracks = [Track(title: "One", filePath: "/one", discNumber: 1, duration: 1)]
            let color = model.discColorBinding(disc: 1, text: false)
            color.wrappedValue = [0, 0, 0]
            XCTAssertTrue(model.discBgColors.isEmpty)
            model.meta.tracks.append(Track(title: "Two", filePath: "/two", discNumber: 2, duration: 1))
            color.wrappedValue = [0.2, 0.3, 0.4]
            XCTAssertEqual(model.discBgColors["1"], [0.2, 0.3, 0.4])
            color.wrappedValue = [1]
            XCTAssertEqual(model.discBgColors["1"], [0.2, 0.3, 0.4])
            defaults.set(false, forKey: "separateDiscColors"); color.wrappedValue = [1, 1, 1]
            XCTAssertEqual(model.discBgColors["1"], [0.2, 0.3, 0.4])
            defaults.set(true, forKey: "separateDiscColors")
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
            defaults.set(80.0, forKey: "titleFontSize")
            undo.beginUndoGrouping()
            model.registerAppStorageUndo(undoManager: undo, key: "titleFontSize", oldValue: 64.0, newValue: 80.0)
            undo.endUndoGrouping()
            undo.undo(); XCTAssertEqual(defaults.double(forKey: "titleFontSize"), 64)
            undo.redo(); XCTAssertEqual(defaults.double(forKey: "titleFontSize"), 80)
            model.resetAll(); defaults.set(70.0, forKey: "titleFontSize")
            undo.undo(); XCTAssertEqual(defaults.double(forKey: "titleFontSize"), 70)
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
            model.registerAppStorageUndo(undoManager: undo, key: key, oldValue: 64.0, newValue: 80.0)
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
