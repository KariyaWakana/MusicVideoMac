import Foundation
import Observation

/// User-initiated close/quit coordination. Background completion can only update
/// queue state; it cannot create prompts or approve termination.
@MainActor @Observable
final class ApplicationLifecycle {
    enum Kind { case windowClose, quit }
    struct Request: Identifiable {
        let id = UUID()
        let origin: UUID
        let kind: Kind
        var stopping = false
        var error: String?
    }
    private(set) var pending: Request?
    var isStopping: Bool { pending?.stopping == true }
    @ObservationIgnored private weak var model: AppViewModel?
    @ObservationIgnored private let queue: RenderQueueManager
    @ObservationIgnored private var approve: (() -> Void)?
    @ObservationIgnored private var waitTask: Task<Void, Never>?

    init(model: AppViewModel, queue: RenderQueueManager) { self.model = model; self.queue = queue }

    /// true means the native operation may proceed immediately. Otherwise the
    /// caller presents one nonmodal confirmation, using the retained request ID.
    func request(_ kind: Kind, approval: @escaping () -> Void) -> Bool {
        guard pending == nil else { return false }
        guard let model else { return true }
        let busy = kind == .quit && (model.hasActiveRip || model.isPreparingAlbum || queue.jobs.contains { $0.status.isActive })
        guard model.hasUnsavedChanges || busy else { return true }
        pending = Request(origin: model.sessionID, kind: kind)
        approve = approval
        return false
    }

    func cancel(id: UUID) {
        guard pending?.id == id else { return }
        waitTask?.cancel(); waitTask = nil
        pending = nil; approve = nil
        queue.acceptingNewJobs = true
    }

    func resolve(id: UUID, save: Bool) {
        guard let request = pending, request.id == id, !request.stopping, let model else { return }
        guard request.origin == model.sessionID else { cancel(id: id); return }
        if save && model.hasUnsavedChanges && !model.saveAlbumSettings() {
            pending?.error = model.statusMessage
            return
        }
        guard request.kind == .quit else { finish(id: id); return }
        pending?.stopping = true
        queue.acceptingNewJobs = false
        model.cancelAlbumLoading()
        // Cancel queued jobs before the running job can release the next one.
        for job in queue.jobs.reversed() where job.status.isActive { queue.cancel(job) }
        waitTask = Task { [weak self] in
            while let self, let current = self.pending, current.id == id, !Task.isCancelled {
                guard let model = self.model, model.sessionID == current.origin else { self.cancel(id: id); return }
                if !model.hasActiveRip && !self.queue.jobs.contains(where: { $0.status.isActive }) {
                    self.finish(id: id)
                    return
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
    }

    private func finish(id: UUID) {
        guard pending?.id == id else { return }
        let action = approve
        pending = nil; approve = nil; waitTask = nil
        queue.acceptingNewJobs = true
        action?()
    }
}
