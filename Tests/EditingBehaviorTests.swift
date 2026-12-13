import AppKit
import XCTest
@testable import Music_Video_Generator

final class EditingBehaviorTests: XCTestCase {
    func testWindowCloseRequiresConsentAndSaveFailureDoesNotApprove() throws {
        try MainActor.assumeIsolated {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MVClose-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let suite = "MVClose-\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let model = AppViewModel(defaults: defaults)
            let queue = RenderQueueManager(notificationsEnabled: false, renderer: { _, _, _ in })
            let lifecycle = ApplicationLifecycle(model: model, queue: queue)
            XCTAssertTrue(lifecycle.request(.windowClose, approval: {}))
            model.meta = fixture(); model.activeAlbumDirectory = directory
            try Data("broken".utf8).write(to: directory.appendingPathComponent(".mv_settings.json"))
            var approved = false
            XCTAssertFalse(lifecycle.request(.windowClose, approval: { approved = true }))
            let request = try XCTUnwrap(lifecycle.pending)
            lifecycle.resolve(id: request.id, save: true)
            XCTAssertFalse(approved); XCTAssertNotNil(lifecycle.pending?.error)
            XCTAssertTrue(model.hasUnsavedChanges)
            lifecycle.resolve(id: request.id, save: false)
            XCTAssertTrue(approved); XCTAssertNil(lifecycle.pending)
            XCTAssertFalse(model.meta.tracks.isEmpty, "Closing one shared-session window is not closing the album")
        }
    }

    func testStaleCloseConsentAndSecondWindowCannotReplacePendingRequest() throws {
        try MainActor.assumeIsolated {
            let suite = "MVClose-\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let model = AppViewModel(defaults: defaults); model.meta = fixture()
            let lifecycle = ApplicationLifecycle(model: model, queue: RenderQueueManager(notificationsEnabled: false, renderer: { _, _, _ in }))
            var approved = false
            XCTAssertFalse(lifecycle.request(.windowClose, approval: { approved = true }))
            let request = try XCTUnwrap(lifecycle.pending)
            XCTAssertFalse(lifecycle.request(.quit, approval: { XCTFail("Second request replaced the first") }))
            XCTAssertEqual(lifecycle.pending?.id, request.id)
            model.resetAll(); lifecycle.resolve(id: request.id, save: false)
            XCTAssertFalse(approved); XCTAssertNil(lifecycle.pending)
        }
    }

    func testQuitWaitsForRunningAcknowledgementAndCancelsQueuedJobs() throws {
        try MainActor.assumeIsolated {
            let suite = "MVQuit-\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let model = AppViewModel(defaults: defaults)
            var completion: RenderQueueManager.Completion?
            let queue = RenderQueueManager(notificationsEnabled: false, renderer: { _, _, finished in completion = finished })
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MVQuit-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let first = try queue.enqueue(meta: fixture(), coverImage: nil, resolution: "480p", outputURL: directory.appendingPathComponent("a.mp4"), securityScopedURL: nil, defaults: defaults).get()
            let second = try queue.enqueue(meta: fixture(), coverImage: nil, resolution: "480p", outputURL: directory.appendingPathComponent("b.mp4"), securityScopedURL: nil, defaults: defaults).get()
            let lifecycle = ApplicationLifecycle(model: model, queue: queue)
            let done = expectation(description: "Quit approved after renderer stops")
            XCTAssertFalse(lifecycle.request(.quit, approval: { done.fulfill() }))
            lifecycle.resolve(id: try XCTUnwrap(lifecycle.pending?.id), save: false)
            XCTAssertTrue(lifecycle.isStopping); XCTAssertEqual(first.status, .cancelling); XCTAssertEqual(second.status, .cancelled)
            XCTAssertThrowsError(try queue.enqueue(meta: fixture(), coverImage: nil, resolution: "480p", outputURL: directory.appendingPathComponent("c.mp4"), securityScopedURL: nil, defaults: defaults).get())
            completion?(.failure(CancellationError()))
            wait(for: [done], timeout: 3)
            XCTAssertNil(lifecycle.pending); XCTAssertTrue(queue.acceptingNewJobs)
        }
    }

    func testCancellingQuitDoesNotTerminateWhenRendererLaterStops() throws {
        try MainActor.assumeIsolated {
            let suite = "MVQuit-\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let model = AppViewModel(defaults: defaults)
            var completion: RenderQueueManager.Completion?
            let queue = RenderQueueManager(notificationsEnabled: false, renderer: { _, _, finished in completion = finished })
            let output = FileManager.default.temporaryDirectory.appendingPathComponent("MVQuit-\(UUID()).mp4")
            _ = try queue.enqueue(meta: fixture(), coverImage: nil, resolution: "480p", outputURL: output, securityScopedURL: nil, defaults: defaults).get()
            let lifecycle = ApplicationLifecycle(model: model, queue: queue)
            var approved = false
            XCTAssertFalse(lifecycle.request(.quit, approval: { approved = true }))
            let id = try XCTUnwrap(lifecycle.pending?.id)
            lifecycle.resolve(id: id, save: false); lifecycle.cancel(id: id)
            completion?(.failure(CancellationError()))
            XCTAssertFalse(approved); XCTAssertNil(lifecycle.pending); XCTAssertTrue(queue.acceptingNewJobs)
        }
    }

    private func fixture() -> AlbumMetadata {
        var meta = AlbumMetadata()
        meta.tracks = [Track(title: "A", filePath: "/audio", discNumber: 1, duration: 1),
                       Track(title: "Wait1", filePath: "/audio", discNumber: 1, duration: 2, detectedBlank: true),
                       Track(title: "Wait2", filePath: "/audio", discNumber: 1, duration: 3, detectedBlank: true),
                       Track(title: "B", filePath: "/audio", discNumber: 1, duration: 1),
                       Track(title: "C", filePath: "/audio", discNumber: 2, duration: 1)]
        return meta
    }
    func testCollapsedBlankIntervalMovesAsOneBlockInBothDirections() throws {
        var meta = fixture(); let before = meta.tracks
        let move = try XCTUnwrap(AlbumTrackEditor.adjacentMove(meta, trackID: before[3].id, direction: -1, showBlankTracks: false))
        XCTAssertTrue(AlbumTrackEditor.move(&meta, rows: move.rows, to: move.destination, showBlankTracks: false))
        XCTAssertEqual(meta.tracks.map(\.title), ["A", "B", "Wait1", "Wait2", "C"])
        let back = try XCTUnwrap(AlbumTrackEditor.adjacentMove(meta, trackID: before[3].id, direction: 1, showBlankTracks: false))
        XCTAssertTrue(AlbumTrackEditor.move(&meta, rows: back.rows, to: back.destination, showBlankTracks: false))
        XCTAssertEqual(meta.tracks, before)
    }
    func testReorderDoesNotSilentlyChangeDiscOrCrossDiscBoundary() {
        var meta = fixture(); let before = meta
        XCTAssertFalse(AlbumTrackEditor.move(&meta, rows: IndexSet(integer: 0), to: 4, showBlankTracks: false))
        XCTAssertNil(AlbumTrackEditor.adjacentMove(meta, trackID: meta.tracks[3].id, direction: 1, showBlankTracks: false))
        XCTAssertEqual(meta, before)
        XCTAssertFalse(AlbumTrackEditor.move(&meta, rows: IndexSet(integer: 99), to: 0, showBlankTracks: false))
    }
    func testExpandedBlankRowsCanBeMovedIndividuallyWithoutChangingAudio() {
        var meta = fixture(); let before = meta.tracks
        XCTAssertTrue(AlbumTrackEditor.move(&meta, rows: IndexSet(integer: 2), to: 1, showBlankTracks: true))
        XCTAssertEqual(meta.tracks.map(\.id), [before[0].id, before[2].id, before[1].id, before[3].id, before[4].id])
        XCTAssertEqual(meta.tracks.reduce(0) { $0 + $1.duration }, before.reduce(0) { $0 + $1.duration })
    }
    func testChapterAssignmentIsContiguousAndStopsAtPhysicalDiscBoundary() {
        var meta = fixture(); let work = AlbumChapter(title: "Work")
        meta.chapters = [work]; meta.tracks[3].entryTransition = TrackEntryTransition(style: .fadeThroughBlank, addedSilence: 20)
        meta.assignChapter(from: meta.tracks[1].id, to: work.id)
        XCTAssertEqual(meta.tracks.map(\.chapterID), [nil, work.id, work.id, work.id, nil])
        XCTAssertEqual(meta.gap(after: 2, discGap: 3), 0)
        XCTAssertEqual(meta.gap(after: 3, discGap: 3), 3)
        meta.removeChapter(work.id)
        XCTAssertTrue(meta.tracks.allSatisfy { $0.chapterID == nil })
        XCTAssertEqual(meta.tracks[3].entryTransition?.addedSilence, 20, "Entrance belongs to the track, not the shared work")
    }
    func testChapterModeSuppressesDiscPalettesEvenForStandaloneDiscExport() {
        MainActor.assumeIsolated {
            let suite = "EditingBehavior-\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(true, forKey: "useCustomColors"); defaults.set(true, forKey: "separateDiscColors")
            let model = AppViewModel(defaults: defaults); model.meta = fixture()
            let chapter = AlbumChapter(title: "Work"); model.meta.chapters = [chapter]; model.meta.tracks[0].chapterID = chapter.id
            model.albumPreferences.appearance.useCustomColors = false
            model.enableChapterColors()
            XCTAssertTrue(model.albumPreferences.appearance.useCustomColors); XCTAssertTrue(model.meta.separateChapterColors)
            model.discBgColors = ["1": [1, 0, 0], "2": [0, 1, 0]]
            XCTAssertNil(model.renderMetadata().discBgColors)
            XCTAssertNil(model.renderMetadata(for: 2).overrideBgColor)
            XCTAssertEqual(model.discBgColors.count, 2)
            model.meta.removeChapter(chapter.id)
            XCTAssertEqual(model.renderMetadata(for: 2).overrideBgColor, [0, 1, 0])
        }
    }
    func testManualMetadataOriginBindingCannotMutateReplacementSession() {
        MainActor.assumeIsolated {
            let suite = "EditingBehavior-\(UUID())"; let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let model = AppViewModel(defaults: defaults); model.meta = fixture()
            let binding = model.metadataFieldBinding("title", \.title)
            binding.wrappedValue = "Manual"
            XCTAssertEqual(model.meta.fieldOrigins["title"], .user)
            model.resetAll(); binding.wrappedValue = "Stale"
            XCTAssertEqual(model.meta.title, ""); XCTAssertNil(model.meta.fieldOrigins["title"])
        }
    }
    func testCropTransformMatchesPreviewDirectionsAndRejectsInvalidValues() throws {
        let center = try CoverCropper.rect(imageSize: NSSize(width: 200, height: 400), scale: 1, offset: .zero)
        let movedUp = try CoverCropper.rect(imageSize: NSSize(width: 200, height: 400), scale: 1, offset: CGSize(width: 0, height: -80))
        XCTAssertEqual(center, CGRect(x: 0, y: 100, width: 200, height: 200))
        XCTAssertEqual(movedUp.minY, 60)
        XCTAssertThrowsError(try CoverCropper.rect(imageSize: .zero, scale: 1, offset: .zero))
        XCTAssertThrowsError(try CoverCropper.rect(imageSize: NSSize(width: 10, height: 20), scale: .nan, offset: .zero))
    }
    func testCropPreservesSourcePixelDensityInsteadOfScreenDensity() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 400,
                                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = NSSize(width: 100, height: 200)
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: x, y: y)
            }
        }
        let image = NSImage(size: bitmap.size); image.addRepresentation(bitmap)
        let cropped = try CoverCropper.crop(image, scale: 1, offset: .zero)
        let output = try XCTUnwrap(cropped.representations.first as? NSBitmapImageRep)
        XCTAssertEqual(cropped.size, NSSize(width: 100, height: 100))
        XCTAssertEqual(output.pixelsWide, 200); XCTAssertEqual(output.pixelsHigh, 200)
        for (x, y) in [(0, 0), (199, 0), (0, 199), (199, 199), (100, 100)] {
            let color = try XCTUnwrap(output.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
            XCTAssertEqual(color.alphaComponent, 1, accuracy: 0.001)
            XCTAssertEqual(color.redComponent, 1, accuracy: 0.001)
        }
    }

    func testScannedCoverCropFillsSavedPNGAt300DPI() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 141, pixelsHigh: 143,
                                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = NSSize(width: 141 * 72.0 / 300, height: 143 * 72.0 / 300)
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: x, y: y)
            }
        }
        let sourcePNG = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let source = try XCTUnwrap(NSImage(data: sourcePNG))
        let cropped = try CoverCropper.crop(source, scale: 1, offset: .zero)
        let output = try XCTUnwrap(cropped.representations.first as? NSBitmapImageRep)
        let savedPNG = try XCTUnwrap(output.representation(using: .png, properties: [:]))
        let reloaded = try XCTUnwrap(NSBitmapImageRep(data: savedPNG))
        XCTAssertEqual(reloaded.pixelsWide, 141)
        XCTAssertEqual(reloaded.pixelsHigh, 141)
        var filledPixels = 0
        for y in 0..<reloaded.pixelsHigh {
            for x in 0..<reloaded.pixelsWide {
                let color = try XCTUnwrap(reloaded.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                if color.alphaComponent >= 0.999 && color.redComponent >= 0.999 { filledPixels += 1 }
            }
        }
        XCTAssertEqual(filledPixels, reloaded.pixelsWide * reloaded.pixelsHigh)
    }
}
