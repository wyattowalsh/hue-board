import Foundation
import XCTest
@testable import Hue_Board

final class StudioLiveInputAppTests: XCTestCase {
  @MainActor
  func testSelectingAnInputDoesNotStartCaptureOrOwnTheWriter() async {
    let model = AppModel()
    XCTAssertEqual(model.studioLiveInput, .engine)

    model.studioLiveInput = .microphone
    XCTAssertFalse(model.studioMicrophone.isCapturing)
    model.studioLiveInput = .media
    model.studioMediaURL = URL(fileURLWithPath: "/unopened-test-clip.mov")
    XCTAssertNil(model.studioMedia.player)
    let lease = await model.playbackCoordinator.currentLease()
    XCTAssertNil(lease)
  }

  @MainActor
  func testBackgroundCancelsPendingCaptureWithoutRestartingIt() {
    let model = AppModel()
    let startID = UUID()
    model.studioLiveInput = .microphone
    model.liveStartupID = startID
    model.studioCaptureSessionID = startID
    model.isBusy = true

    model.setStudioSceneBackgrounded(true)
    XCTAssertNil(model.liveStartupID)
    XCTAssertNil(model.studioCaptureSessionID)
    XCTAssertFalse(model.isBusy)
    XCTAssertFalse(model.studioMicrophone.isCapturing)

    model.setStudioSceneBackgrounded(false)
    XCTAssertEqual(model.studioLiveInput, .microphone)
    XCTAssertNil(model.studioCaptureSessionID)
    XCTAssertFalse(model.studioMicrophone.isCapturing)
  }

  @MainActor
  func testBackgroundCancelsEngineStartupWithoutRestartingIt() {
    let model = AppModel()
    let startID = UUID()
    model.liveStartupID = startID
    model.isBusy = true

    model.setStudioSceneBackgrounded(true)
    XCTAssertNil(model.liveStartupID)
    XCTAssertFalse(model.isBusy)
    XCTAssertFalse(model.canStartLive)

    model.setStudioSceneBackgrounded(false)
    XCTAssertNil(model.liveStartupID)
    XCTAssertFalse(model.isBusy)
  }

  @MainActor
  func testBackgroundCancelsForegroundEngineTask() async {
    let model = AppModel()
    let probe = ForegroundWorkProbe()
    model.startForegroundLive(work: { _ in
      await probe.didStart()
      do {
        try await Task.sleep(for: .seconds(60))
        XCTFail("Foreground Engine work must end when the app backgrounds.")
      } catch is CancellationError {
        await probe.didCancel()
      }
    }, reason: "Synthetic scheduler rejection")
    let task = model.foregroundLiveTask
    let started = await waitForInputState { await probe.started }
    XCTAssertTrue(started)

    model.setStudioSceneBackgrounded(true)
    XCTAssertNil(model.foregroundLiveTask)
    let cancelled = await waitForInputState { await probe.cancelled }
    XCTAssertTrue(cancelled)
    task?.cancel()
    await task?.value
    model.setStudioSceneBackgrounded(false)
    XCTAssertNil(model.foregroundLiveTask)
  }

  @MainActor
  func testBackgroundPreservesAlreadySubmittedContinuedPlayback() {
    let model = AppModel()
    _ = model.playback.beginLive(presetID: "ion-eclipse", duration: 300, continued: true)
    let running = model.playbackSnapshot

    model.setStudioSceneBackgrounded(true)
    XCTAssertEqual(model.playbackSnapshot, running)
    XCTAssertTrue(model.isLiveRunning)
    XCTAssertNil(model.liveStartupID)
    XCTAssertNil(model.foregroundLiveTask)
  }
}

private actor ForegroundWorkProbe {
  private(set) var started = false
  private(set) var cancelled = false

  func didStart() { started = true }
  func didCancel() { cancelled = true }
}

private func waitForInputState(_ condition: @Sendable () async -> Bool) async -> Bool {
  let deadline = ContinuousClock.now.advanced(by: .seconds(2))
  while ContinuousClock.now < deadline {
    if await condition() { return true }
    try? await Task.sleep(for: .milliseconds(1))
  }
  return await condition()
}
