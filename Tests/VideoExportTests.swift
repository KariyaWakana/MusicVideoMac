import AppKit
import AVFoundation
import XCTest
@testable import Music_Video_Generator

final class VideoExportTests: XCTestCase {
    private let old = Data("old video remains available".utf8)
    private let new = Data("new video contents".utf8)

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MVExportTests-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func fixture(_ body: (URL, URL) throws -> Void) throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder, folder.appendingPathComponent("video.mp4"))
    }

    private func destination(_ target: URL) throws -> VideoExportDestination {
        try VideoExportDestination(url: target, sourceURLs: [])
    }

    func testNewFileCommitAndOwnedDirectoryCleanup() throws {
        try fixture { _, target in
            var transaction: VideoExportTransaction? = try VideoExportTransaction(destination: destination(target))
            let staging = transaction!.directory
            XCTAssertEqual(transaction!.stagedURL.pathExtension, "mp4")
            try new.write(to: transaction!.stagedURL)
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
            try transaction!.commit()
            transaction = nil
            XCTAssertEqual(try Data(contentsOf: target), new)
            XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        }
    }

    func testExistingFileStaysReadableUntilSuccessfulReplace() throws {
        try fixture { _, target in
            try old.write(to: target)
            let transaction = try VideoExportTransaction(destination: destination(target))
            try new.write(to: transaction.stagedURL)
            XCTAssertEqual(try Data(contentsOf: target), old)
            try transaction.commit()
            XCTAssertEqual(try Data(contentsOf: target), new)
        }
    }

    func testAbandonedPartialExportCleansOnlyStaging() throws {
        try fixture { _, target in
            try old.write(to: target)
            var transaction: VideoExportTransaction? = try VideoExportTransaction(destination: destination(target))
            let staging = transaction!.directory
            try new.write(to: transaction!.stagedURL)
            transaction = nil
            XCTAssertEqual(try Data(contentsOf: target), old)
            XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        }
    }

    func testCommitFailureRetainsNewVideoAndActualError() throws {
        try fixture { _, target in
            try old.write(to: target)
            var transaction: VideoExportTransaction? = try VideoExportTransaction(destination: destination(target), commitFile: { _, _, _ in
                throw NSError(domain: "ExportTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Disk disconnected"])
            })
            let staging = transaction!.directory
            defer { try? FileManager.default.removeItem(at: staging) }
            try new.write(to: transaction!.stagedURL)
            XCTAssertThrowsError(try transaction!.commit()) { error in
                let commit = error as? VideoExportCommitError
                XCTAssertNotNil(commit?.recoveryURL)
                XCTAssertTrue(error.localizedDescription.contains("Disk disconnected"))
            }
            transaction = nil
            XCTAssertEqual(try Data(contentsOf: target), old)
            XCTAssertEqual(try Data(contentsOf: staging.appendingPathComponent("video.mp4")), new)
        }
    }

    func testExternalChangeDuringRenderIsNotOverwritten() throws {
        try fixture { _, target in
            try old.write(to: target)
            let transaction = try VideoExportTransaction(destination: destination(target))
            defer { try? FileManager.default.removeItem(at: transaction.directory) }
            try new.write(to: transaction.stagedURL)
            let external = Data("external user edit".utf8)
            try external.write(to: target, options: .atomic)
            XCTAssertThrowsError(try transaction.commit())
            XCTAssertEqual(try Data(contentsOf: target), external)
            XCTAssertEqual(try Data(contentsOf: transaction.stagedURL), new)
        }
    }

    func testNewTargetAppearingDuringQueueWaitIsNotOverwritten() throws {
        try fixture { _, target in
            let captured = try destination(target)
            try old.write(to: target)
            XCTAssertThrowsError(try VideoExportTransaction(destination: captured))
            XCTAssertEqual(try Data(contentsOf: target), old)
        }
    }

    func testDeletedTargetDuringQueueWaitIsNotRecreated() throws {
        try fixture { _, target in
            try old.write(to: target)
            let captured = try destination(target)
            try FileManager.default.removeItem(at: target)
            XCTAssertThrowsError(try VideoExportTransaction(destination: captured))
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        }
    }

    func testEmptyStagedFileCannotReplaceExistingVideo() throws {
        try fixture { _, target in
            try old.write(to: target)
            let transaction = try VideoExportTransaction(destination: destination(target))
            try Data().write(to: transaction.stagedURL)
            XCTAssertThrowsError(try transaction.commit())
            XCTAssertEqual(try Data(contentsOf: target), old)
        }
    }

    func testFoldersSymlinksAndUnsupportedExtensionsAreRejected() throws {
        try fixture { folder, target in
            let subfolder = folder.appendingPathComponent("folder.mp4")
            try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: false)
            XCTAssertThrowsError(try destination(subfolder))
            let real = folder.appendingPathComponent("real.mp4")
            try old.write(to: real)
            try FileManager.default.createSymbolicLink(at: target, withDestinationURL: real)
            XCTAssertThrowsError(try destination(target))
            XCTAssertThrowsError(try destination(folder.appendingPathComponent("audio.flac")))
            XCTAssertEqual(try Data(contentsOf: real), old)
        }
    }

    func testExactAndHardLinkedSourceCannotBeOverwritten() throws {
        try fixture { folder, target in
            try old.write(to: target)
            XCTAssertThrowsError(try VideoExportDestination(url: target, sourceURLs: [target]))
            let source = folder.appendingPathComponent("source.flac")
            try FileManager.default.linkItem(at: target, to: source)
            XCTAssertThrowsError(try VideoExportDestination(url: target, sourceURLs: [source]))
            XCTAssertEqual(try Data(contentsOf: source), old)
        }
    }

    func testParentAliasAndHardLinksHaveConflictingIdentities() throws {
        try fixture { folder, target in
            let alias = folder.appendingPathComponent("alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
            XCTAssertTrue(try destination(target).conflicts(with: destination(alias.appendingPathComponent("video.mp4"))))
            try old.write(to: target)
            let linked = folder.appendingPathComponent("linked.mp4")
            try FileManager.default.linkItem(at: target, to: linked)
            XCTAssertTrue(try destination(target).conflicts(with: destination(linked)))
        }
    }

    func testChangedParentSymlinkIsRejected() throws {
        try fixture { folder, _ in
            let a = folder.appendingPathComponent("a"), b = folder.appendingPathComponent("b")
            let alias = folder.appendingPathComponent("alias")
            try FileManager.default.createDirectory(at: a, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: b, withIntermediateDirectories: false)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: a)
            let captured = try destination(alias.appendingPathComponent("video.mp4"))
            try FileManager.default.removeItem(at: alias)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: b)
            XCTAssertThrowsError(try captured.validateUnchanged())
        }
    }

    func testInvalidMediaValidationLeavesOldVideoIntact() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appendingPathComponent("video.mov")
        try old.write(to: target)
        let transaction = try VideoExportTransaction(destination: destination(target))
        XCTAssertEqual(transaction.stagedURL.pathExtension, "mov")
        try new.write(to: transaction.stagedURL)
        do { try await transaction.validateVideo(); XCTFail("Invalid media passed validation") } catch {}
        XCTAssertEqual(try Data(contentsOf: target), old)
    }

    private func queueFixture(_ body: @MainActor (URL, UserDefaults) throws -> Void) throws {
        try fixture { folder, _ in
            try MainActor.assumeIsolated {
                let suite = "MVQueueTests-\(UUID())"
                let defaults = UserDefaults(suiteName: suite)!
                defer { defaults.removePersistentDomain(forName: suite) }
                try body(folder, defaults)
            }
        }
    }

    func testQueueRejectsBothRenderingAndQueuedDestinationConflicts() throws {
        try queueFixture { folder, defaults in
            var completions: [RenderQueueManager.Completion] = []
            defer { completions.removeAll() }
            let queue = RenderQueueManager(notificationsEnabled: false, renderer: { _, _, completion in completions.append(completion) })
            let a = folder.appendingPathComponent("a.mp4"), b = folder.appendingPathComponent("b.mp4")
            let first = try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: a, securityScopedURL: nil, defaults: defaults).get()
            let second = try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: b, securityScopedURL: nil, defaults: defaults).get()
            XCTAssertEqual(first.status, .rendering); XCTAssertEqual(second.status, .queued)
            for target in [a, b] {
                XCTAssertThrowsError(try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: target, securityScopedURL: nil, defaults: defaults).get())
            }
            XCTAssertEqual(queue.jobs.count, 2)
            completions[0](.success(())); completions[1](.success(()))
        }
    }

    func testQueueFailurePreservesErrorReleasesAccessAndContinues() throws {
        try queueFixture { folder, defaults in
            var starts = 0, stops = 0
            var completions: [RenderQueueManager.Completion] = []
            defer { completions.removeAll() }
            let queue = RenderQueueManager(notificationsEnabled: false, acquireAccess: { url in
                AlbumResourceAccess(url: url, start: { _ in starts += 1; return true }, stop: { _ in stops += 1 })
            }, renderer: { _, _, completion in completions.append(completion) })
            let first = try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: folder.appendingPathComponent("a.mp4"), securityScopedURL: folder, defaults: defaults).get()
            let second = try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: folder.appendingPathComponent("b.mp4"), securityScopedURL: folder, defaults: defaults).get()
            XCTAssertEqual(starts, 4); XCTAssertEqual(stops, 0)
            let error = NSError(domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Readable actual disk error"])
            completions[0](.failure(error))
            XCTAssertEqual(first.status, .failed(error.localizedDescription)); XCTAssertEqual(first.message, error.localizedDescription)
            XCTAssertEqual(first.configuration.resolution.rawValue, first.resolution)
            XCTAssertEqual(stops, 2); XCTAssertEqual(second.status, .rendering)
            completions[1](.success(())); XCTAssertEqual(stops, 4)
            // A duplicate completion must not release again or mutate the completed job.
            completions[1](.failure(error)); XCTAssertEqual(second.status, .completed); XCTAssertEqual(stops, 4)
        }
    }

    func testRejectedQueueJobDoesNotLeakAccessOrCreateJob() throws {
        try queueFixture { folder, defaults in
            var starts = 0, stops = 0
            let queue = RenderQueueManager(notificationsEnabled: false, acquireAccess: { url in
                AlbumResourceAccess(url: url, start: { _ in starts += 1; return true }, stop: { _ in stops += 1 })
            }, renderer: { _, _, _ in XCTFail("Rejected job must not render") })
            XCTAssertThrowsError(try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: folder.appendingPathComponent("bad.flac"), securityScopedURL: folder, defaults: defaults).get())
            XCTAssertTrue(queue.jobs.isEmpty); XCTAssertEqual(starts, stops)
        }
    }

    func testQueueUsesInjectedFrozenPreferencesAndReleasesDestinationOnCompletion() throws {
        try queueFixture { folder, defaults in
            defaults.set("Original", forKey: "fontFamily")
            var completions: [RenderQueueManager.Completion] = []
            defer { completions.removeAll() }
            let queue = RenderQueueManager(notificationsEnabled: false, renderer: { _, _, completion in completions.append(completion) })
            let target = folder.appendingPathComponent("video.mp4")
            let first = try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: target, securityScopedURL: nil, defaults: defaults).get()
            defaults.set("Changed", forKey: "fontFamily")
            XCTAssertEqual(first.configuration.frame.fontFamily, "Original")
            completions[0](.success(()))
            let second = try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: target, securityScopedURL: nil, defaults: defaults).get()
            XCTAssertEqual(second.status, .rendering); completions[1](.success(()))
        }
    }

    func testQueueExposesRecoveryLocationsWithoutOpeningWindows() throws {
        try queueFixture { folder, defaults in
            let recovery = folder.appendingPathComponent("recovery.mp4")
            let original = folder.appendingPathComponent("old.mp4")
            let error = VideoExportCommitError(underlying: VideoExportError.destinationChanged, recoveryURL: recovery, originalRecoveryURL: original)
            let queue = RenderQueueManager(notificationsEnabled: false, renderer: { _, _, completion in completion(.failure(error)) })
            let job = try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: folder.appendingPathComponent("video.mp4"), securityScopedURL: nil, defaults: defaults).get()
            XCTAssertEqual(job.recoveryURL, recovery); XCTAssertEqual(job.originalRecoveryURL, original)
            XCTAssertEqual(job.status, .failed(error.localizedDescription))
        }
    }

    private func renderFixture(validAudio: Bool, cancel: Bool = false) async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.caf")
        if validAudio {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
            let audio = try AVAudioFile(forWriting: source, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
            buffer.frameLength = 44100
            for channel in 0..<2 { for frame in 0..<44100 {
                buffer.floatChannelData![channel][frame] = Float(sin(Double(frame) * 440 * 2 * .pi / 44100) * 0.1)
            } }
            try audio.write(from: buffer)
        } else { try Data("invalid audio".utf8).write(to: source) }
        let sourceBefore = try Data(contentsOf: source)
        var meta = AlbumMetadata(); meta.title = "Export Safety Fixture"
        meta.tracks = [Track(title: "One second", filePath: source.path, duration: 1)]
        for segmented in [true, false] {
            let suite = "MVExportEngineTests-\(UUID())"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(15, forKey: "videoFramerate"); defaults.set(true, forKey: "useConstantFrameRate")
            defaults.set(segmented, forKey: "useSegmentAssembly"); defaults.set("AAC", forKey: "audioQuality")
            let target = folder.appendingPathComponent("video-\(segmented).mp4")
            try old.write(to: target)
            let captured = try destination(target)
            let cancellation = RenderCancellation()
            let result: Result<Void, Error> = await withCheckedContinuation { continuation in
                NativeVideoAssembler.assembleResult(meta: meta, coverImage: nil, resolution: "480p", destination: captured,
                    defaultsSuite: suite, cancellation: cancellation,
                    progress: { _, _ in if cancel { cancellation.cancel() } }, completion: { continuation.resume(returning: $0) })
            }
            switch result {
            case .success:
                XCTAssertTrue(validAudio && !cancel)
                XCTAssertNotEqual(try Data(contentsOf: target), old)
                let asset = AVURLAsset(url: target)
                let duration = try await asset.load(.duration).seconds
                let video = try await asset.loadTracks(withMediaType: .video)
                let audio = try await asset.loadTracks(withMediaType: .audio)
                XCTAssertEqual(duration, 1, accuracy: 0.15); XCTAssertFalse(video.isEmpty); XCTAssertFalse(audio.isEmpty)
            case .failure(let error):
                XCTAssertFalse(validAudio && !cancel, error.localizedDescription)
                if cancel { XCTAssertTrue(error is CancellationError) }
                XCTAssertEqual(try Data(contentsOf: target), old)
            }
            XCTAssertEqual(try Data(contentsOf: source), sourceBefore)
        }
    }

    func testBothEnginesCommitValidatedRealVideo() async throws { try await renderFixture(validAudio: true) }
    func testBothEnginesPreserveOldVideoWhenAudioIsInvalid() async throws { try await renderFixture(validAudio: false) }

    func testBothEnginesCancelWithoutReplacingOldVideo() async throws { try await renderFixture(validAudio: true, cancel: true) }

    func testCancellationAndCommitAreMutuallyExclusive() throws {
        let cancelled = RenderCancellation()
        XCTAssertTrue(cancelled.cancel()); XCTAssertFalse(cancelled.cancel())
        XCTAssertThrowsError(try cancelled.beginCommit())
        let committing = RenderCancellation()
        try committing.beginCommit()
        XCTAssertFalse(committing.cancel())
        committing.finish(); XCTAssertFalse(committing.cancel())
    }

    func testCancellationBeforeTaskAttachStillCancelsTask() async {
        let token = RenderCancellation(); token.cancel()
        let ready = expectation(description: "task observes cancellation")
        let task = Task<Void, Never> {
            // Yield until attach has had an opportunity to propagate cancellation.
            while !Task.isCancelled { await Task.yield() }
            ready.fulfill()
        }
        token.attach(task)
        await fulfillment(of: [ready], timeout: 3)
        await task.value
    }

    func testQueuedCancellationReleasesGrantsAndReservationImmediately() throws {
        try queueFixture { folder, defaults in
            var stops = 0
            var completions: [RenderQueueManager.Completion] = []
            defer { completions.removeAll() }
            let queue = RenderQueueManager(notificationsEnabled: false, acquireAccess: { url in
                AlbumResourceAccess(url: url, start: { _ in true }, stop: { _ in stops += 1 })
            }, renderer: { _, _, completion in completions.append(completion) })
            _ = try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: folder.appendingPathComponent("a.mp4"), securityScopedURL: folder, defaults: defaults).get()
            let target = folder.appendingPathComponent("b.mp4")
            let queued = try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: target, securityScopedURL: folder, defaults: defaults).get()
            XCTAssertTrue(queue.cancel(queued)); XCTAssertEqual(queued.status, .cancelled)
            XCTAssertEqual(stops, 2); XCTAssertFalse(queue.cancel(queued))
            _ = try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: target, securityScopedURL: folder, defaults: defaults).get()
            completions[0](.success(())); completions[1](.success(()))
            XCTAssertEqual(stops, 6)
        }
    }

    func testRunningCancellationRetainsGrantsAndConflictUntilAcknowledged() throws {
        try queueFixture { folder, defaults in
            var stops = 0
            var completions: [RenderQueueManager.Completion] = []
            defer { completions.removeAll() }
            let queue = RenderQueueManager(notificationsEnabled: false, acquireAccess: { url in
                AlbumResourceAccess(url: url, start: { _ in true }, stop: { _ in stops += 1 })
            }, renderer: { _, _, completion in completions.append(completion) })
            let target = folder.appendingPathComponent("a.mp4")
            let active = try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: target, securityScopedURL: folder, defaults: defaults).get()
            XCTAssertTrue(queue.cancel(active)); XCTAssertEqual(active.status, .cancelling); XCTAssertEqual(stops, 0)
            XCTAssertThrowsError(try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: target, securityScopedURL: folder, defaults: defaults).get())
            XCTAssertEqual(stops, 2) // Only the rejected attempt's two leases.
            completions[0](.failure(CancellationError()))
            XCTAssertEqual(active.status, .cancelled); XCTAssertEqual(stops, 4)
            completions[0](.success(())); XCTAssertEqual(active.status, .cancelled)
        }
    }

    func testRetryKeepsFrozenOptionsAndCapturesFreshApprovedTarget() throws {
        try queueFixture { folder, defaults in
            var completions: [RenderQueueManager.Completion] = []
            defer { completions.removeAll() }
            let queue = RenderQueueManager(notificationsEnabled: false, renderer: { _, _, completion in completions.append(completion) })
            let target = folder.appendingPathComponent("a.mp4")
            defaults.set("Original", forKey: "fontFamily")
            let failed = try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: target, securityScopedURL: folder, defaults: defaults).get()
            completions[0](.failure(VideoExportError.invalidVideo))
            defaults.set("Changed", forKey: "fontFamily")
            try old.write(to: target)
            let retried = try queue.retry(failed, outputURL: target).get()
            XCTAssertNotEqual(failed.id, retried.id)
            XCTAssertEqual(retried.configuration.frame.fontFamily, "Original")
            try retried.destination.validateUnchanged()
            completions[0](.success(())); XCTAssertEqual(failed.status, .failed(VideoExportError.invalidVideo.localizedDescription))
            XCTAssertEqual(retried.status, .rendering)
            completions[1](.success(()))
        }
    }

    func testRetryRejectsActiveOrRemovedJobAndCommitCannotBeCancelled() throws {
        try queueFixture { folder, defaults in
            var completion: RenderQueueManager.Completion?
            defer { completion = nil }
            let queue = RenderQueueManager(notificationsEnabled: false, renderer: { _, _, done in completion = done })
            let target = folder.appendingPathComponent("a.mp4")
            let active = try queue.enqueue(meta: AlbumMetadata(), coverImage: nil, resolution: "480p", outputURL: target, securityScopedURL: nil, defaults: defaults).get()
            XCTAssertThrowsError(try queue.retry(active, outputURL: target).get())
            try active.cancellation.beginCommit()
            XCTAssertFalse(queue.cancel(active)); XCTAssertEqual(active.status, .rendering)
            completion?(.success(())); queue.clearCompleted()
            XCTAssertTrue(queue.jobs.isEmpty)
            XCTAssertThrowsError(try queue.retry(active, outputURL: target).get())
        }
    }
}
