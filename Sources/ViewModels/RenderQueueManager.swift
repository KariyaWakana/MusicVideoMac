import SwiftUI
import Observation
import Combine
import Foundation
import AVFoundation
import AppKit
import UserNotifications

enum RenderJobStatus: Equatable {
    case queued
    case rendering
    case cancelling
    case cancelled
    case completed
    case failed(String)

    var isActive: Bool { self == .queued || self == .rendering || self == .cancelling }
    var isFinished: Bool { !isActive }
}

@MainActor
@Observable
class RenderJob: Identifiable {
    let id = UUID()
    let albumTitle: String
    let meta: AlbumMetadata
    let coverImage: NSImage?
    var resolution: String { configuration.resolution.rawValue }
    let configuration: RenderConfiguration
    let outputURL: URL
    let destination: VideoExportDestination
    let sourceURL: URL?
    let cancellation = RenderCancellation()
    private var resourceAccess: [AlbumResourceAccess]

    var status: RenderJobStatus = .queued
    var progress: Double = 0.0
    var message: String = L10n.text("Waiting in queue...")
    var recoveryURL: URL?
    var originalRecoveryURL: URL?
    var outputReport: RenderOutputReport?

    init(meta: AlbumMetadata, coverImage: NSImage?, configuration: RenderConfiguration, destination: VideoExportDestination,
         resourceAccess: [AlbumResourceAccess], sourceURL: URL?) {
        self.albumTitle = meta.title
        self.meta = meta
        self.coverImage = coverImage
        self.configuration = configuration
        self.outputURL = destination.url
        self.destination = destination
        self.resourceAccess = resourceAccess
        self.sourceURL = sourceURL


    }

    func releaseSecurityScopedResource() {
        resourceAccess.removeAll()
    }
}

@MainActor
@Observable
class RenderQueueManager {
    typealias Progress = @MainActor @Sendable (String, Double?) -> Void
    typealias Completion = @MainActor @Sendable (Result<Void, Error>) -> Void
    typealias Renderer = @MainActor (RenderJob, @escaping Progress, @escaping Completion) -> Void
    static let shared = RenderQueueManager()

    private(set) var jobs: [RenderJob] = []
    var acceptingNewJobs = true
    private var isRendering = false
    private var hasRequestedNotificationAuthorization = false
    private let renderer: Renderer
    private let notificationsEnabled: Bool
    private let acquireAccess: (URL) -> AlbumResourceAccess?

    init(notificationsEnabled: Bool = true,
         acquireAccess: @escaping (URL) -> AlbumResourceAccess? = { AlbumResourceAccess(url: $0) },
         renderer: @escaping Renderer = { job, progress, completion in
             NativeVideoAssembler.assembleResult(meta: job.meta, coverImage: job.coverImage,
                 configuration: job.configuration, destination: job.destination,
                 cancellation: job.cancellation,
                 report: { job.outputReport = $0 },
                 progress: progress, completion: completion)
         }) {
        self.notificationsEnabled = notificationsEnabled
        self.acquireAccess = acquireAccess
        self.renderer = renderer
    }

    @discardableResult
    func enqueue(meta: AlbumMetadata, coverImage: NSImage?, resolution: String, outputURL: URL,
                 securityScopedURL: URL?, defaults: UserDefaults = .standard) -> Result<RenderJob, Error> {
        enqueueSnapshot(meta: meta, coverImage: coverImage,
                        configuration: RenderConfiguration(defaults: defaults, resolution: resolution), outputURL: outputURL,
                        securityScopedURL: securityScopedURL)
    }

    private func enqueueSnapshot(meta: AlbumMetadata, coverImage: NSImage?, configuration: RenderConfiguration, outputURL: URL,
                                 securityScopedURL: URL?) -> Result<RenderJob, Error> {
        guard acceptingNewJobs else {
            return .failure(NSError(domain: "RenderQueue", code: 1, userInfo: [NSLocalizedDescriptionKey: L10n.text("The app is waiting for render operations to stop before quitting. Cancel quitting to add another job.")]))
        }
        // Retain the Save Panel's destination grant while waiting, not just while encoding.
        // A nil lease is valid for already-accessible files; filesystem checks still enforce access.
        var access = [acquireAccess(outputURL)].compactMap { $0 }
        if let securityScopedURL, let lease = acquireAccess(securityScopedURL) { access.append(lease) }
        let destination: VideoExportDestination
        do {
            destination = try VideoExportDestination(url: outputURL, sourceURLs: meta.tracks.map { URL(fileURLWithPath: $0.filePath) })
            guard !jobs.contains(where: {
                $0.status.isActive && $0.destination.conflicts(with: destination)
            }) else { throw VideoExportError.duplicateDestination }
        } catch { return .failure(error) }

        let job = RenderJob(meta: meta, coverImage: coverImage, configuration: configuration, destination: destination,
                            resourceAccess: access, sourceURL: securityScopedURL)
        jobs.append(job)
        if notificationsEnabled { requestNotificationAuthorizationIfNeeded() }
        processNext()
        return .success(job)
    }

    func clearCompleted() {
        jobs.removeAll { $0.status.isFinished }
    }

    @discardableResult
    func cancel(_ job: RenderJob) -> Bool {
        guard jobs.contains(where: { $0 === job }), job.cancellation.cancel() else { return false }
        if job.status == .queued {
            job.status = .cancelled
            job.message = L10n.text("Cancelled before rendering.")
            cleanup(job)
        } else if job.status == .rendering {
            // Keep the reservation and grants until the renderer acknowledges stopping.
            job.status = .cancelling
            job.message = L10n.text("Cancelling… Waiting for file operations to stop.")
        }
        return true
    }

    /// outputURL must come from a new user approval, never an automatic retry.
    func retry(_ job: RenderJob, outputURL: URL) -> Result<RenderJob, Error> {
        guard jobs.contains(where: { $0 === job }), job.status.isFinished, job.status != .completed else {
            return .failure(VideoExportError.duplicateDestination)
        }
        return enqueueSnapshot(meta: job.meta, coverImage: job.coverImage, configuration: job.configuration,
                               outputURL: outputURL, securityScopedURL: job.sourceURL)
    }

    private func cleanup(_ job: RenderJob) {
        job.releaseSecurityScopedResource()
        job.cancellation.finish()
    }

    private func processNext() {
        guard !isRendering else { return }
        guard let nextJob = jobs.first(where: { $0.status == .queued }) else { return }

        isRendering = true
        nextJob.status = .rendering
        nextJob.message = L10n.text("Assembling video with Native VFR Engine...")

        renderer(nextJob, { msg, percent in
            guard nextJob.status == .rendering else { return }
            nextJob.message = msg
            if let percent = percent {
                nextJob.progress = percent
            }
        }, { result in
            guard nextJob.status == .rendering || nextJob.status == .cancelling else { return }
            switch result {
            case .success:
                nextJob.status = .completed
                nextJob.message = L10n.format("Success! Saved to %@.", nextJob.outputURL.lastPathComponent)
                nextJob.progress = 1.0

                // Completion never activates Finder, the app or a modal alert.
                if self.notificationsEnabled {
                    let content = UNMutableNotificationContent()
                    content.title = L10n.text("Render Complete")
                    content.body = L10n.format("Saved to %@", nextJob.outputURL.lastPathComponent)
                    content.sound = .default
                    let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
                    UNUserNotificationCenter.current().add(request)
                }
            case .failure(let error):
                if error is CancellationError {
                    nextJob.message = L10n.text("Cancelled. The output file was not replaced.")
                    nextJob.status = .cancelled
                } else {
                    nextJob.message = error.localizedDescription
                    nextJob.status = .failed(error.localizedDescription)
                }
                if let commitError = error as? VideoExportCommitError {
                    nextJob.recoveryURL = commitError.recoveryURL
                    nextJob.originalRecoveryURL = commitError.originalRecoveryURL
                }
            }

            // Release sandbox access owned by this job; the value snapshot remains for retry.
            self.cleanup(nextJob)

            self.isRendering = false
            self.processNext()
        })
    }

    private func requestNotificationAuthorizationIfNeeded() {
        guard !hasRequestedNotificationAuthorization else { return }
        hasRequestedNotificationAuthorization = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error {
                print("Notification permission error: \(error)")
            }
        }
    }
}
