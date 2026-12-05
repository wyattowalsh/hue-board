@preconcurrency import BackgroundTasks
import Foundation

final class ContinuedLiveCoordinator: @unchecked Sendable {
    static let shared = ContinuedLiveCoordinator()
    typealias ProgressUpdate = @Sendable (_ fraction: Double, _ subtitle: String) -> Void
    typealias Work = @Sendable (_ update: @escaping ProgressUpdate) async throws -> Void

    private struct PendingWork {
        let identifier: String
        let work: Work
    }

    private final class RunningLease: @unchecked Sendable {
        let identifier: String
        private let lock = NSLock()
        private var task: Task<Void, Never>?
        private var cancelled = false
        private var finished = false

        init(identifier: String) { self.identifier = identifier }

        var isCancelled: Bool { lock.withLock { cancelled } }
        var acceptsProgress: Bool { lock.withLock { !cancelled && !finished } }

        func install(_ task: Task<Void, Never>) {
            let shouldCancel = lock.withLock {
                guard !finished else { return true }
                self.task = task
                return cancelled
            }
            if shouldCancel { task.cancel() }
        }

        func cancel() {
            lock.withLock { cancelled = true; return task }?.cancel()
        }

        func finish() {
            lock.withLock { finished = true; task = nil }
        }
    }

    private let bundleIdentifier: String?
    private let lock = NSLock()
    private var pending: PendingWork?
    private var running: RunningLease?

    init(bundleIdentifier: String? = Bundle.main.bundleIdentifier) {
        self.bundleIdentifier = bundleIdentifier
    }

    @available(iOS 26.0, *)
    func submit(title: String, subtitle: String, work: @escaping Work) throws {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else {
            throw ContinuedLiveCoordinatorError.missingBundleIdentifier
        }
        // Register the concrete identifier at the user's request. Its prefix matches
        // $(PRODUCT_BUNDLE_IDENTIFIER).live.* for both development and release apps.
        let identifier = "\(bundleIdentifier).live.\(UUID().uuidString)"
        try lock.withLock {
            guard pending == nil, running == nil else { throw ContinuedLiveCoordinatorError.busy }
            pending = PendingWork(identifier: identifier, work: work)
        }

        do {
            let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { [weak self] task in
                guard let self, let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.launch(task, identifier: identifier)
            }
            guard registered else { throw ContinuedLiveCoordinatorError.registrationRejected }
            guard lock.withLock({ pending?.identifier == identifier }) else { throw CancellationError() }

            let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
            request.strategy = .fail
            try BGTaskScheduler.shared.submit(request)

            // Cancellation may race synchronous submission. Cancel only this request,
            // even when another user request has already reserved the pending slot.
            let isCurrent = lock.withLock { pending?.identifier == identifier || running?.identifier == identifier }
            if !isCurrent { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
        } catch {
            lock.withLock { if pending?.identifier == identifier { pending = nil } }
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            throw error
        }
    }

    func cancel() {
        let (identifier, lease) = lock.withLock {
            let identifier = pending?.identifier ?? running?.identifier
            pending = nil
            // A cancelled task still owns the slot until its cooperative cleanup ends.
            return (identifier, running)
        }
        lease?.cancel()
        if let identifier { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
    }

    @available(iOS 26.0, *)
    private func launch(_ backgroundTask: BGContinuedProcessingTask, identifier: String) {
        let pair = lock.withLock { () -> (PendingWork, RunningLease)? in
            guard backgroundTask.identifier == identifier,
                  running == nil, let pending, pending.identifier == identifier else { return nil }
            let lease = RunningLease(identifier: identifier)
            self.pending = nil
            running = lease
            return (pending, lease)
        }
        guard let (pending, lease) = pair else { backgroundTask.setTaskCompleted(success: false); return }
        backgroundTask.progress.totalUnitCount = 1_000
        backgroundTask.expirationHandler = { lease.cancel() }

        let task = Task { [weak self, lease] in
            // Expiration can happen before install(). Still enter the work closure in
            // a cancelled task so it can drain its playback lease and preserve recovery.
            if lease.isCancelled { withUnsafeCurrentTask { $0?.cancel() } }
            let success: Bool
            do {
                try await pending.work { fraction, subtitle in
                    guard lease.acceptsProgress, fraction.isFinite else { return }
                    backgroundTask.progress.completedUnitCount = Int64(max(0, min(1, fraction)) * 1_000)
                    backgroundTask.updateTitle(backgroundTask.title, subtitle: subtitle)
                }
                guard !lease.isCancelled else { throw CancellationError() }
                try Task.checkCancellation()
                backgroundTask.progress.completedUnitCount = 1_000
                success = true
            } catch { success = false }
            backgroundTask.expirationHandler = nil
            backgroundTask.setTaskCompleted(success: success)
            lease.finish()
            self?.finish(lease)
        }
        lease.install(task)
    }

    private func finish(_ lease: RunningLease) {
        lock.withLock { if running === lease { running = nil } }
    }
}

enum ContinuedLiveCoordinatorError: Error, LocalizedError {
    case busy
    case missingBundleIdentifier
    case registrationRejected

    var errorDescription: String? {
        switch self {
        case .busy: "A continued Ambient Live request is already pending or running."
        case .missingBundleIdentifier: "This app has no bundle identifier for continued Ambient Live."
        case .registrationRejected: "iOS did not register continued Ambient Live for this app."
        }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T { lock(); defer { unlock() }; return try body() }
}
