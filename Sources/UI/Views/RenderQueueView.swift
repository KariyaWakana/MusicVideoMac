import SwiftUI
import UniformTypeIdentifiers

struct RenderQueueView: View {
    @Bindable var queueManager = RenderQueueManager.shared

    var body: some View {
        VStack(spacing: 0) {
            if queueManager.jobs.isEmpty {
                VStack {
                    Spacer()
                    Image(systemName: "tray")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text("Queue is empty")
                        .foregroundColor(.secondary)
                        .padding(.top, 5)
                    Spacer()
                }
                .frame(minHeight: 200)
            } else {
                List {
                    ForEach(queueManager.jobs) { job in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(job.albumTitle)
                                    .font(.headline)
                                    .lineLimit(1)
                                Spacer()
                                if job.status == .completed {
                                    Button(action: {
                                        NSWorkspace.shared.activateFileViewerSelecting([job.outputURL])
                                    }) {
                                        Image(systemName: "magnifyingglass.circle")
                                            .font(.title2)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundColor(.accentColor)
                                    .help("Reveal in Finder")
                                    .accessibilityLabel("Reveal \(job.albumTitle) in Finder")
                                }
                                statusLabel(for: job.status)
                            }

                            Text(job.message)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .help(job.message)

                            if let recoveryURL = job.recoveryURL {
                                Button("Reveal Recoverable Video") {
                                    NSWorkspace.shared.activateFileViewerSelecting([recoveryURL])
                                }
                                .buttonStyle(.link)
                            }
                            if let report = job.outputReport {
                                Text(report.summary)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .help(report.videoPipelineDescription)
                                ForEach(report.warnings, id: \.self) { warning in
                                    Text(warning).font(.caption).foregroundStyle(.orange)
                                }
                            }
                            if let originalURL = job.originalRecoveryURL {
                                Button("Reveal Original File") {
                                    NSWorkspace.shared.activateFileViewerSelecting([originalURL])
                                }
                                .buttonStyle(.link)
                            }

                            if job.status == .rendering {
                                ProgressView(value: job.progress)
                            }
                            HStack {
                                if job.status == .queued || job.status == .rendering {
                                    Button("Cancel") { queueManager.cancel(job) }
                                } else if job.status.isFinished && job.status != .completed {
                                    Button("Retry…") { retry(job) }
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 4)
                    }
                }
                .frame(minHeight: 200)
            }
        }
        .frame(width: 350, height: 400)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    queueManager.clearCompleted()
                } label: {
                    Label("Clear Finished", systemImage: "checkmark.circle")
                }
                .disabled(!queueManager.jobs.contains(where: { $0.status.isFinished }))
                .help("Remove completed, cancelled and failed jobs; retained files are not deleted")
            }
        }
    }

    private func retry(_ job: RenderJob) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = job.outputURL.lastPathComponent
        panel.directoryURL = job.outputURL.deletingLastPathComponent()
        panel.allowedContentTypes = [UTType(filenameExtension: job.outputURL.pathExtension) ?? .mpeg4Movie]
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                if case .failure(let error) = queueManager.retry(job, outputURL: url) {
                    job.message = error.localizedDescription
                }
            }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: handler) }
        else { panel.begin(completionHandler: handler) }
    }

    @ViewBuilder
    private func statusLabel(for status: RenderJobStatus) -> some View {
        switch status {
        case .queued:
            Label("Queued", systemImage: "clock")
                .foregroundColor(.secondary)
        case .rendering:
            Label("Rendering", systemImage: "gearshape.2.fill")
                .foregroundColor(.accentColor)
        case .cancelling:
            Label("Stopping", systemImage: "hourglass")
                .foregroundColor(.secondary)
        case .cancelled:
            Label("Cancelled", systemImage: "stop.circle")
                .foregroundColor(.secondary)
        case .completed:
            Label("Done", systemImage: "checkmark.circle.fill")
                .foregroundColor(.green)
        case .failed(let err):
            Label("Failed", systemImage: "xmark.circle.fill")
                .foregroundColor(.red)
                .help(err)
        }
    }
}
