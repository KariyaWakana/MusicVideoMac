import Foundation
import AVFoundation

enum VideoExportError: LocalizedError {
    case invalidDestination
    case sourceCollision
    case duplicateDestination
    case destinationChanged
    case invalidVideo

    var errorDescription: String? {
        switch self {
        case .invalidDestination: return L10n.text("Choose a regular MP4 or MOV file, not a folder or symbolic link.")
        case .sourceCollision: return L10n.text("The output would overwrite a source audio file. Choose another location.")
        case .duplicateDestination: return L10n.text("Another queued or rendering job uses this output file. Choose another filename.")
        case .destinationChanged: return L10n.text("The output file changed after this job was queued. It has not been overwritten.")
        case .invalidVideo: return L10n.text("The exported file is empty or has no readable video, audio or valid duration.")
        }
    }
}

/// Metadata stamp, not a content hash. Used to catch ordinary external edits/replacements.
struct ExportFileStamp: Equatable {
    let volume: UInt64
    let inode: UInt64
    let size: UInt64
    let modified: Date?
    let created: Date?

    static func read(_ url: URL) throws -> Self? {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain &&
            [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) { return nil }
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw VideoExportError.invalidDestination }
        return Self(volume: (attributes[.systemNumber] as? NSNumber)?.uint64Value ?? 0,
                    inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
                    size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0,
                    modified: attributes[.modificationDate] as? Date,
                    created: attributes[.creationDate] as? Date)
    }

    func isSameFile(as other: Self) -> Bool { inode != 0 && volume == other.volume && inode == other.inode }
}

/// Captured at user approval/enqueue, rather than after potentially hours in the queue.
struct VideoExportDestination {
    let url: URL
    let canonicalPath: String
    let original: ExportFileStamp?
    let sourceURLs: [URL]

    init(url: URL, sourceURLs: [URL]) throws {
        guard url.isFileURL, ["mp4", "mov"].contains(url.pathExtension.lowercased()) else {
            throw VideoExportError.invalidDestination
        }
        self.url = url
        self.canonicalPath = Self.pathIdentity(url)
        self.original = try ExportFileStamp.read(url)
        self.sourceURLs = sourceURLs
        try validateSources()
    }

    static func pathIdentity(_ url: URL) -> String {
        // Resolving the whole URL can leave parent symlinks untouched when the
        // final file does not yet exist. Resolve the existing parent separately.
        let standardized = url.standardizedFileURL
        let resolved = standardized.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(standardized.lastPathComponent).resolvingSymlinksInPath()
        let path = resolved.path.precomposedStringWithCanonicalMapping
        // Preserve case on case-sensitive volumes. Use the existing parent for a new file.
        let parent = resolved.deletingLastPathComponent()
        let sensitive = try? parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames
        return sensitive == false ? path.lowercased() : path
    }

    func conflicts(with other: Self) -> Bool {
        canonicalPath == other.canonicalPath || (original.map { stamp in
            other.original.map { stamp.isSameFile(as: $0) } ?? false
        } ?? false)
    }

    func validateUnchanged() throws {
        guard Self.pathIdentity(url) == canonicalPath, try ExportFileStamp.read(url) == original else {
            throw VideoExportError.destinationChanged
        }
        try validateSources()
    }

    private func validateSources() throws {
        for source in sourceURLs {
            if Self.pathIdentity(source) == canonicalPath { throw VideoExportError.sourceCollision }
            // Audio paths may themselves be symlinks; resolve them when testing hard-link identity.
            if let original, let stamp = try ExportFileStamp.read(source.resolvingSymlinksInPath()),
               original.isSameFile(as: stamp) { throw VideoExportError.sourceCollision }
        }
    }
}

struct VideoExportCommitError: LocalizedError {
    let underlying: Error
    let recoveryURL: URL?
    let originalRecoveryURL: URL?
    var errorDescription: String? {
        var text = L10n.format("Could not commit the new video: %@", underlying.localizedDescription)
        if let recoveryURL { text += L10n.format(" New video retained at: %@", recoveryURL.path) }
        if let originalRecoveryURL { text += L10n.format(" Original file reported by macOS at: %@", originalRecoveryURL.path) }
        return text
    }
}

/// Both rendering engines write only stagedURL. No delete-then-export operation on user files.
final class VideoExportTransaction {
    let destination: VideoExportDestination
    let directory: URL
    let stagedURL: URL
    private var retainForRecovery = false
    private let commitFile: (URL, URL, Bool) throws -> Void

    init(destination: VideoExportDestination,
         commitFile: @escaping (URL, URL, Bool) throws -> Void = { staged, target, exists in
             if exists { _ = try FileManager.default.replaceItemAt(target, withItemAt: staged) }
             else { try FileManager.default.moveItem(at: staged, to: target) }
         }) throws {
        try destination.validateUnchanged()
        self.destination = destination
        self.commitFile = commitFile
        directory = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                 appropriateFor: destination.url, create: true)
        stagedURL = directory.appendingPathComponent("video.\(destination.url.pathExtension.lowercased())")
    }

    deinit {
        // Only the unique directory returned for this transaction; never remove the target.
        if !retainForRecovery { try? FileManager.default.removeItem(at: directory) }
    }

    func validateVideo() async throws {
        guard let stamp = try ExportFileStamp.read(stagedURL), stamp.size > 0 else { throw VideoExportError.invalidVideo }
        let asset = AVURLAsset(url: stagedURL)
        let duration = try await asset.load(.duration).seconds
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        guard duration.isFinite, duration > 0, !video.isEmpty, !audio.isEmpty else { throw VideoExportError.invalidVideo }
    }

    /// Validation of media is performed by the assembler before reaching this filesystem commit.
    func commit() throws {
        guard let stamp = try ExportFileStamp.read(stagedURL), stamp.size > 0 else { throw VideoExportError.invalidVideo }
        do {
            try destination.validateUnchanged()
            try commitFile(stagedURL, destination.url, destination.original != nil)
        } catch {
            retainForRecovery = true
            let originalLocation = (error as NSError).userInfo["NSFileOriginalItemLocationKey"] as? URL
            throw VideoExportCommitError(underlying: error,
                                         recoveryURL: FileManager.default.fileExists(atPath: stagedURL.path) ? stagedURL : nil,
                                         originalRecoveryURL: originalLocation)
        }
    }
}
