import Foundation

/// Cancellation and file commit have one linearization point. Once commit has
/// begun, cancellation cannot claim that an already-saved video was cancelled.
final class RenderCancellation: @unchecked Sendable {
    private enum Phase { case rendering, cancelled, committing, finished }
    private let lock = NSLock()
    private var phase: Phase = .rendering
    private var cancelTask: (() -> Void)?

    @discardableResult
    func cancel() -> Bool {
        lock.lock()
        guard phase == .rendering else { lock.unlock(); return false }
        phase = .cancelled
        let action = cancelTask
        cancelTask = nil
        lock.unlock()
        action?()
        return true
    }

    func attach(_ task: Task<Void, Never>) {
        lock.lock()
        let cancelled = phase == .cancelled
        if phase == .rendering { cancelTask = { task.cancel() } }
        lock.unlock()
        if cancelled { task.cancel() }
    }

    func beginCommit() throws {
        lock.lock()
        defer { lock.unlock() }
        guard phase == .rendering else { throw CancellationError() }
        phase = .committing
        cancelTask = nil
    }

    func finish() {
        lock.lock()
        phase = .finished
        cancelTask = nil
        lock.unlock()
    }
}
