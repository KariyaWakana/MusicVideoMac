import AppKit
import AVFoundation
import CryptoKit
import Darwin

enum OpticalMedia {
    /// CD-DA is a filesystem, not a pathname or an AIFF extension.
    static func isAudioCD(_ url: URL) -> Bool {
        var info = statfs()
        let status = url.withUnsafeFileSystemRepresentation { path in
            path.map { statfs($0, &info) } ?? -1
        }
        guard status == 0 else { return false }
        return withUnsafeBytes(of: info.f_fstypename) { bytes in
            guard let base = bytes.baseAddress else { return false }
            return String(cString: base.assumingMemoryBound(to: CChar.self)) == "cddafs"
        }
    }
}

struct CDRipReport: Codable {
    enum Status: String, Codable {
        case complete, partial, failed, cancelled
        var displayName: String {
            switch self {
            case .complete: return L10n.text("Complete")
            case .partial: return L10n.text("Partial")
            case .failed: return L10n.text("Failed")
            case .cancelled: return L10n.text("Cancelled")
            }
        }
    }
    struct Failure: Codable { let filename: String; let message: String }
    var status: Status = .failed
    var outputDirectory: String?
    var sourceDirectory: String?
    var requestedCount: Int
    var completedFiles: [String] = []
    var failures: [Failure] = []
    var reportWriteError: String?
    var directoryURL: URL? { outputDirectory.map { URL(fileURLWithPath: $0) } }
    var isComplete: Bool { status == .complete && requestedCount > 0 && completedFiles.count == requestedCount && failures.isEmpty }
    var message: String {
        var value = L10n.format("CD rip %@: %lld/%lld verified tracks.", status.displayName, Int64(completedFiles.count), Int64(requestedCount))
        if let outputDirectory { value += L10n.format(" Files retained at: %@", outputDirectory) }
        if !failures.isEmpty { value += " " + failures.map { "\($0.filename): \($0.message)" }.joined(separator: "\n") }
        if let reportWriteError { value += L10n.format(" Report could not be saved: %@", reportWriteError) }
        return value
    }
}

enum CDRipService {
    typealias Progress = @MainActor @Sendable (String, Double) -> Void
    typealias Copier = (URL, URL, @escaping @MainActor @Sendable (Double) -> Void) async throws -> Void

    static func copy(files: [URL], to destination: URL, progress: @escaping Progress,
                     copier: Copier = copyVerified) async -> CDRipReport {
        var report = CDRipReport(requestedCount: files.count)
        report.sourceDirectory = files.first?.deletingLastPathComponent().path
        guard !files.isEmpty else {
            report.failures = [.init(filename: "", message: L10n.text("No audio tracks found."))]
            return report
        }
        let folder = destination.appendingPathComponent("Audio_CD_Rip_\(UUID().uuidString)")
        do {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            report.outputDirectory = folder.path
        } catch {
            report.status = error is CancellationError ? .cancelled : .failed
            report.failures = [.init(filename: "", message: error.localizedDescription)]
            return report
        }
        for (index, source) in files.enumerated() {
            if Task.isCancelled { report.status = .cancelled; break }
            let staged = folder.appendingPathComponent(".\(UUID().uuidString).partial")
            let target = folder.appendingPathComponent(source.lastPathComponent)
            do {
                await progress(L10n.format("Reading and verifying %@…", source.lastPathComponent), Double(index) / Double(files.count))
                try await copier(source, staged) { fraction in
                    progress(L10n.format("Reading and verifying %@…", source.lastPathComponent), (Double(index) + min(1, max(0, fraction))) / Double(files.count))
                }
                try Task.checkCancellation()
                try FileManager.default.moveItem(at: staged, to: target)
                report.completedFiles.append(source.lastPathComponent)
            } catch {
                // Only this operation's uniquely named partial output is removed.
                try? FileManager.default.removeItem(at: staged)
                if error is CancellationError { report.status = .cancelled; break }
                report.failures.append(.init(filename: source.lastPathComponent, message: error.localizedDescription))
            }
        }
        if report.status != .cancelled {
            report.status = report.completedFiles.count == files.count ? .complete : (report.completedFiles.isEmpty ? .failed : .partial)
        }
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: folder.appendingPathComponent(".mv_rip_report.json"), options: .atomic)
        } catch { report.reportWriteError = error.localizedDescription }
        await progress(report.message, Double(report.completedFiles.count) / Double(files.count))
        return report
    }

    static func copyVerified(from source: URL, to destination: URL,
                             progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path)
        guard let size = (attributes[.size] as? NSNumber)?.uint64Value, size > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let originalAudio = try AVAudioFile(forReading: source)
        guard originalAudio.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        try Data().write(to: destination, options: .withoutOverwriting)
        let reader = try FileHandle(forReadingFrom: source), writer = try FileHandle(forWritingTo: destination)
        defer { try? reader.close(); try? writer.close() }
        var copied: UInt64 = 0, digest = SHA256()
        while true {
            try Task.checkCancellation()
            guard let data = try reader.read(upToCount: 4 * 1024 * 1024), !data.isEmpty else { break }
            try writer.write(contentsOf: data); digest.update(data: data); copied += UInt64(data.count)
            await progress(Double(copied) / Double(size) * 0.8)
        }
        try writer.synchronize(); try writer.close(); try reader.close()
        let after = try FileManager.default.attributesOfItem(atPath: source.path)
        guard copied == size, (after[.size] as? NSNumber)?.uint64Value == size,
              after[.modificationDate] as? Date == attributes[.modificationDate] as? Date else { throw CocoaError(.fileReadCorruptFile) }
        let verification = try FileHandle(forReadingFrom: destination)
        defer { try? verification.close() }
        var verified: UInt64 = 0, outputDigest = SHA256()
        while true {
            try Task.checkCancellation()
            guard let data = try verification.read(upToCount: 4 * 1024 * 1024), !data.isEmpty else { break }
            outputDigest.update(data: data); verified += UInt64(data.count)
            await progress(0.8 + Double(verified) / Double(size) * 0.2)
        }
        let outputAudio = try AVAudioFile(forReading: destination)
        guard verified == size, digest.finalize() == outputDigest.finalize(), outputAudio.length == originalAudio.length,
              outputAudio.processingFormat.sampleRate == originalAudio.processingFormat.sampleRate,
              outputAudio.processingFormat.channelCount == originalAudio.processingFormat.channelCount else { throw CocoaError(.fileReadCorruptFile) }
    }
}

@MainActor
final class CDRipOperation {
    var task: Task<Void, Never>?
    private(set) var isCancelled = false
    func cancel() { isCancelled = true; task?.cancel() }
}

@MainActor
final class CDRipManager {
    static let shared = CDRipManager()

    @discardableResult
    func ripAudioCD(from sourceURL: URL, progress: @escaping CDRipService.Progress,
                    completion: @escaping @MainActor @Sendable (CDRipReport) -> Void) -> CDRipOperation {
        let operation = CDRipOperation()
        guard OpticalMedia.isAudioCD(sourceURL),
              let files = try? FileManager.default.contentsOfDirectory(at: sourceURL, includingPropertiesForKeys: [.isRegularFileKey]) else {
            Task { @MainActor in completion(CDRipReport(requestedCount: 0, failures: [.init(filename: "", message: L10n.text("The selected source is not an accessible audio CD."))])) }
            return operation
        }
        let audio = files.filter { ["aiff", "aif", "wav"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let sourceAccess = AlbumResourceAccess(url: sourceURL)
        let panel = NSOpenPanel()
        panel.message = L10n.text("Choose a destination folder for verified CD tracks. The disc will not be ejected automatically.")
        panel.prompt = L10n.text("Save Rips Here"); panel.canChooseDirectories = true
        panel.canCreateDirectories = true; panel.canChooseFiles = false
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let destination = panel.url, !operation.isCancelled else {
                completion(CDRipReport(status: .cancelled, requestedCount: audio.count)); return
            }
            let destinationAccess = AlbumResourceAccess(url: destination)
            operation.task = Task(priority: .userInitiated) { @MainActor in
                // Keep the leases on the UI actor. The nonisolated async copy
                // service performs I/O off that actor and inherits cancellation.
                defer { withExtendedLifetime(sourceAccess) {}; withExtendedLifetime(destinationAccess) {} }
                let report = await CDRipService.copy(files: audio, to: destination, progress: progress)
                completion(report)
            }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: handler) }
        else { panel.begin(completionHandler: handler) }
        return operation
    }
}
