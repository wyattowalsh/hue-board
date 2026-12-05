import BackgroundTasks
import Foundation
import XCTest
@testable import Hue_Board

final class ContinuedLiveCoordinatorTests: XCTestCase, @unchecked Sendable {
    private let scheduler = BGTaskScheduler.shared

    override func setUp() { scheduler.reset() }

    func testIdentifiersUseActualBundleAndNeverRepeat() throws {
        for bundle in ["com.example.HueBoard", "com.example.HueBoard.dev"] {
            let coordinator = ContinuedLiveCoordinator(bundleIdentifier: bundle)
            for _ in 0..<2 {
                try coordinator.submit(title: "Live", subtitle: "Starting") { _ in }
                let identifier = try XCTUnwrap(scheduler.submittedIdentifiers.last)
                XCTAssertTrue(identifier.hasPrefix(bundle + ".live."))
                XCTAssertNotNil(UUID(uuidString: String(identifier.dropFirst((bundle + ".live.").count))))
                coordinator.cancel()
            }
        }
        XCTAssertEqual(Set(scheduler.submittedIdentifiers).count, 4)
    }

    func testMissingBundleIdentifierDoesNotRegisterOrSubmit() {
        for bundle in [nil, ""] as [String?] {
            let coordinator = ContinuedLiveCoordinator(bundleIdentifier: bundle)
            XCTAssertThrowsError(try coordinator.submit(title: "Live", subtitle: "Starting") { _ in }) {
                guard case ContinuedLiveCoordinatorError.missingBundleIdentifier = $0 else {
                    return XCTFail("Expected missing bundle identifier, got \($0)")
                }
            }
        }
        XCTAssertTrue(scheduler.registeredIdentifiers.isEmpty)
        XCTAssertTrue(scheduler.submittedIdentifiers.isEmpty)
    }

    func testRejectedRegistrationDoesNotSubmitAndReleasesPendingSlot() throws {
        let coordinator = ContinuedLiveCoordinator(bundleIdentifier: "com.example.HueBoard.dev")
        scheduler.rejectRegistration(true)
        XCTAssertThrowsError(try coordinator.submit(title: "Live", subtitle: "Starting") { _ in }) {
            guard case ContinuedLiveCoordinatorError.registrationRejected = $0 else {
                return XCTFail("Expected registration rejection, got \($0)")
            }
        }
        XCTAssertTrue(scheduler.submittedIdentifiers.isEmpty)
        scheduler.rejectRegistration(false)
        XCTAssertNoThrow(try coordinator.submit(title: "Live", subtitle: "Starting") { _ in })
        XCTAssertEqual(scheduler.submittedIdentifiers.count, 1)
        coordinator.cancel()
    }

    func testRejectedSubmissionCannotConsumeReplacementWork() async throws {
        let coordinator = ContinuedLiveCoordinator(bundleIdentifier: "com.example.HueBoard.dev")
        scheduler.rejectSubmissionOnce()
        XCTAssertThrowsError(try coordinator.submit(title: "Old", subtitle: "Starting") { _ in XCTFail("Rejected work ran") })
        let oldIdentifier = try XCTUnwrap(scheduler.submittedIdentifiers.last)
        let ran = expectation(description: "Replacement ran")
        try coordinator.submit(title: "New", subtitle: "Starting") { _ in ran.fulfill() }
        let newIdentifier = try XCTUnwrap(scheduler.submittedIdentifiers.last)
        let oldTask = BGContinuedProcessingTask(identifier: oldIdentifier)
        scheduler.deliver(oldTask)
        XCTAssertEqual(oldTask.completionResults, [false])
        let completed = expectation(description: "Replacement completed")
        let task = BGContinuedProcessingTask(identifier: newIdentifier) { completed.fulfill() }
        scheduler.deliver(task)
        await fulfillment(of: [ran, completed], timeout: 2)
        XCTAssertEqual(task.completionResults, [true])
    }

    func testCancelledCallbackCannotConsumeReplacementWork() async throws {
        let coordinator = ContinuedLiveCoordinator(bundleIdentifier: "com.example.HueBoard.dev")
        try coordinator.submit(title: "Old", subtitle: "Starting") { _ in XCTFail("Cancelled work ran") }
        let oldIdentifier = try XCTUnwrap(scheduler.submittedIdentifiers.last)
        coordinator.cancel()
        let ran = expectation(description: "Replacement ran")
        try coordinator.submit(title: "New", subtitle: "Starting") { _ in ran.fulfill() }
        let newIdentifier = try XCTUnwrap(scheduler.submittedIdentifiers.last)
        let oldTask = BGContinuedProcessingTask(identifier: oldIdentifier)
        scheduler.deliver(oldTask)
        XCTAssertEqual(oldTask.completionResults, [false])
        XCTAssertEqual(scheduler.cancelledIdentifiers, [oldIdentifier])
        let completed = expectation(description: "Replacement completed")
        let task = BGContinuedProcessingTask(identifier: newIdentifier) { completed.fulfill() }
        scheduler.deliver(task)
        await fulfillment(of: [ran, completed], timeout: 2)
        XCTAssertEqual(task.completionResults, [true])
    }

    func testCancelDuringRegistrationPreventsSubmission() throws {
        let coordinator = ContinuedLiveCoordinator(bundleIdentifier: "com.example.HueBoard.dev")
        scheduler.onRegistration { _ in coordinator.cancel() }
        XCTAssertThrowsError(try coordinator.submit(title: "Live", subtitle: "Starting") { _ in XCTFail("Cancelled work ran") }) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertTrue(scheduler.submittedIdentifiers.isEmpty)
        XCTAssertNoThrow(try coordinator.submit(title: "New", subtitle: "Starting") { _ in })
        coordinator.cancel()
    }

    func testSubmissionRaceCancelsOnlyOldRequest() throws {
        let coordinator = ContinuedLiveCoordinator(bundleIdentifier: "com.example.HueBoard.dev")
        scheduler.onSubmission { _ in
            coordinator.cancel()
            do { try coordinator.submit(title: "New", subtitle: "Starting") { _ in } }
            catch { XCTFail("Replacement submission failed: \(error)") }
        }
        try coordinator.submit(title: "Old", subtitle: "Starting") { _ in XCTFail("Cancelled work ran") }
        let requests = scheduler.submittedIdentifiers
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(scheduler.cancelledIdentifiers.allSatisfy { $0 == requests[0] })
        let stale = BGContinuedProcessingTask(identifier: requests[0])
        scheduler.deliver(stale)
        XCTAssertEqual(stale.completionResults, [false])
        coordinator.cancel()
        XCTAssertEqual(scheduler.cancelledIdentifiers.last, requests[1])
    }

    func testPendingAndCancelledRunningWorkKeepExclusiveOwnershipUntilCleanup() async throws {
        let coordinator = ContinuedLiveCoordinator(bundleIdentifier: "com.example.HueBoard.dev")
        let gate = CleanupGate()
        let started = expectation(description: "Work started")
        let completed = expectation(description: "Cancelled work completed")
        try coordinator.submit(title: "Live", subtitle: "Starting") { _ in
            started.fulfill()
            await gate.wait()
            XCTAssertTrue(Task.isCancelled)
        }
        assertBusy(coordinator)
        let identifier = try XCTUnwrap(scheduler.submittedIdentifiers.last)
        let task = BGContinuedProcessingTask(identifier: identifier) { completed.fulfill() }
        scheduler.deliver(task)
        await fulfillment(of: [started], timeout: 2)
        coordinator.cancel()
        assertBusy(coordinator)
        XCTAssertTrue(task.completionResults.isEmpty)
        await gate.release()
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(task.completionResults, [false])
        try await submitAfterCleanup(coordinator)
        coordinator.cancel()
    }

    func testExpirationBeforeTaskInstallationStillRunsCancelledCleanup() async throws {
        let coordinator = ContinuedLiveCoordinator(bundleIdentifier: "com.example.HueBoard.dev")
        let cleaned = expectation(description: "Cancellation cleanup entered")
        try coordinator.submit(title: "Live", subtitle: "Starting") { update in
            XCTAssertTrue(Task.isCancelled)
            update(0.5, "Must not be reported after expiry")
            cleaned.fulfill()
            try Task.checkCancellation()
        }
        let identifier = try XCTUnwrap(scheduler.submittedIdentifiers.last)
        let completed = expectation(description: "Expired task completed")
        let task = BGContinuedProcessingTask(identifier: identifier, expiresOnHandlerInstallation: true) { completed.fulfill() }
        scheduler.deliver(task)
        await fulfillment(of: [cleaned, completed], timeout: 2)
        XCTAssertEqual(task.completionResults, [false])
        XCTAssertTrue(task.progressUpdates.isEmpty)
        XCTAssertNil(task.expirationHandler)
    }

    func testProgressRejectsNonfiniteInputAndClampsFiniteValues() async throws {
        let coordinator = ContinuedLiveCoordinator(bundleIdentifier: "com.example.HueBoard.dev")
        try coordinator.submit(title: "Live", subtitle: "Starting") { update in
            for value in [Double.nan, .infinity, -.infinity, -0.5, 0.25, 2] { update(value, "Progress") }
        }
        let identifier = try XCTUnwrap(scheduler.submittedIdentifiers.last)
        let completed = expectation(description: "Work completed")
        let task = BGContinuedProcessingTask(identifier: identifier) { completed.fulfill() }
        scheduler.deliver(task)
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(task.progressUpdates, [0, 250, 1_000])
        XCTAssertEqual(task.progress.totalUnitCount, 1_000)
        XCTAssertEqual(task.progress.completedUnitCount, 1_000)
        XCTAssertEqual(task.completionResults, [true])
    }

    func testUnexpectedTaskOrWrongIdentifierCannotStartWork() throws {
        let coordinator = ContinuedLiveCoordinator(bundleIdentifier: "com.example.HueBoard.dev")
        try coordinator.submit(title: "Live", subtitle: "Starting") { _ in XCTFail("Unexpected task started work") }
        let identifier = try XCTUnwrap(scheduler.submittedIdentifiers.last)
        let wrongType = BGTask(identifier: identifier)
        scheduler.deliver(wrongType)
        XCTAssertEqual(wrongType.completionResults, [false])
        let wrongID = BGContinuedProcessingTask(identifier: "com.example.other")
        scheduler.deliver(wrongID, registeredIdentifier: identifier)
        XCTAssertEqual(wrongID.completionResults, [false])
        assertBusy(coordinator)
        coordinator.cancel()
    }

    private func assertBusy(_ coordinator: ContinuedLiveCoordinator, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try coordinator.submit(title: "Duplicate", subtitle: "Starting") { _ in }, file: file, line: line) {
            guard case ContinuedLiveCoordinatorError.busy = $0 else {
                return XCTFail("Expected occupied slot, got \($0)", file: file, line: line)
            }
        }
    }

    private func submitAfterCleanup(_ coordinator: ContinuedLiveCoordinator) async throws {
        for _ in 0..<200 {
            do { try coordinator.submit(title: "Next", subtitle: "Starting") { _ in }; return }
            catch ContinuedLiveCoordinatorError.busy { try await Task.sleep(for: .milliseconds(1)) }
        }
        XCTFail("Running lease did not release after cleanup")
    }
}

private actor CleanupGate {
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        guard !released else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}
