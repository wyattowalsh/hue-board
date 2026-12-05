// Deliberate scheduler test double. This module does not model iOS scheduling policy.
import Foundation

public class BGTask: @unchecked Sendable {
    public let identifier: String
    private let lock = NSLock()
    private var results: [Bool] = []
    private let completion: @Sendable () -> Void

    public init(identifier: String, completion: @escaping @Sendable () -> Void = {}) {
        self.identifier = identifier
        self.completion = completion
    }

    public var completionResults: [Bool] { lock.withLock { results } }

    public func setTaskCompleted(success: Bool) {
        lock.withLock { results.append(success) }
        completion()
    }
}

public final class BGContinuedProcessingTask: BGTask, @unchecked Sendable {
    public let progress = Progress(totalUnitCount: 0)
    public let title = "Ambient Live"
    private let lock = NSLock()
    private let expiresOnHandlerInstallation: Bool
    private var handler: (@Sendable () -> Void)?
    private var reportedProgress: [Int64] = []

    public init(identifier: String, expiresOnHandlerInstallation: Bool = false,
                completion: @escaping @Sendable () -> Void = {}) {
        self.expiresOnHandlerInstallation = expiresOnHandlerInstallation
        super.init(identifier: identifier, completion: completion)
    }

    public var expirationHandler: (@Sendable () -> Void)? {
        get { lock.withLock { handler } }
        set {
            lock.withLock { handler = newValue }
            if expiresOnHandlerInstallation { newValue?() }
        }
    }

    public var progressUpdates: [Int64] { lock.withLock { reportedProgress } }

    public func updateTitle(_ title: String, subtitle: String) {
        lock.withLock { reportedProgress.append(progress.completedUnitCount) }
    }
}

public final class BGContinuedProcessingTaskRequest {
    public enum SubmissionStrategy { case queue, fail }
    public let identifier: String
    public let title: String
    public let subtitle: String
    public var strategy: SubmissionStrategy = .queue

    public init(identifier: String, title: String, subtitle: String) {
        self.identifier = identifier
        self.title = title
        self.subtitle = subtitle
    }
}

public final class BGTaskScheduler: @unchecked Sendable {
    public static let shared = BGTaskScheduler()
    public enum TestError: Error { case submissionRejected }
    private let lock = NSLock()
    private var handlers: [String: @Sendable (BGTask) -> Void] = [:]
    private var requests: [String] = []
    private var cancellations: [String] = []
    private var acceptsRegistrations = true
    private var rejectNextSubmit = false
    private var registerHook: (@Sendable (String) -> Void)?
    private var submitHook: (@Sendable (String) -> Void)?

    public var submittedIdentifiers: [String] { lock.withLock { requests } }
    public var cancelledIdentifiers: [String] { lock.withLock { cancellations } }
    public var registeredIdentifiers: [String] { lock.withLock { Array(handlers.keys) } }

    public func reset() {
        lock.withLock {
            handlers = [:]; requests = []; cancellations = []
            acceptsRegistrations = true; rejectNextSubmit = false
            registerHook = nil; submitHook = nil
        }
    }

    public func rejectRegistration(_ value: Bool) { lock.withLock { acceptsRegistrations = !value } }
    public func rejectSubmissionOnce() { lock.withLock { rejectNextSubmit = true } }
    public func onRegistration(_ hook: @escaping @Sendable (String) -> Void) { lock.withLock { registerHook = hook } }
    public func onSubmission(_ hook: @escaping @Sendable (String) -> Void) { lock.withLock { submitHook = hook } }

    public func register(forTaskWithIdentifier identifier: String, using queue: DispatchQueue?,
                         launchHandler: @escaping @Sendable (BGTask) -> Void) -> Bool {
        let (accepted, hook) = lock.withLock {
            precondition(handlers[identifier] == nil, "Identifiers may only be registered once")
            if acceptsRegistrations { handlers[identifier] = launchHandler }
            let hook = registerHook
            registerHook = nil
            return (acceptsRegistrations, hook)
        }
        hook?(identifier)
        return accepted
    }

    public func submit(_ request: BGContinuedProcessingTaskRequest) throws {
        precondition(request.strategy == .fail, "Ambient Live must not queue for a later start")
        let (rejected, hook) = lock.withLock {
            requests.append(request.identifier)
            let rejected = rejectNextSubmit
            rejectNextSubmit = false
            let hook = submitHook
            submitHook = nil
            return (rejected, hook)
        }
        hook?(request.identifier)
        if rejected { throw TestError.submissionRejected }
    }

    public func cancel(taskRequestWithIdentifier identifier: String) {
        lock.withLock { cancellations.append(identifier) }
    }

    public func deliver(_ task: BGTask, registeredIdentifier: String? = nil) {
        let handler = lock.withLock { handlers[registeredIdentifier ?? task.identifier] }
        precondition(handler != nil, "Test delivered an unregistered task")
        handler?(task)
    }
}
