import Foundation
import HueBoardKit
import HueBoardNativeCore
import XCTest
@testable import Hue_Board

@MainActor
final class BridgePlaybackIntentAppTests: XCTestCase {
    func testLatePreparationFailureCannotReplaceNewEmergencyIntent() async throws {
        let fixture = try Fixture(suspendInventory: true)
        defer { fixture.cleanUp() }
        let model = fixture.model
        let preset = try XCTUnwrap(model.selectedPreset)
        let operation = Task { await model.play(preset) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !(await fixture.client.isWaitingForInventory), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        let waiting = await fixture.client.isWaitingForInventory
        XCTAssertTrue(waiting)

        // Emergency completion advances the generation. Another current action
        // can be busy by the time an older preparation returns its failure.
        model.emergencyGeneration &+= 1
        model.emergencyOffInFlight = false
        model.isBusy = true
        model.playback.stop("Newer emergency result")
        model.note = "Keep the current operation's result."
        model.errorMessage = "Current operation feedback"
        let current = model.playbackSnapshot
        await fixture.client.releaseInventoryFailure()
        await operation.value

        XCTAssertEqual(model.playbackSnapshot, current)
        XCTAssertEqual(model.note, "Keep the current operation's result.")
        XCTAssertEqual(model.errorMessage, "Current operation feedback")
        XCTAssertTrue(model.isBusy, "A retired operation cannot clear a newer operation's busy state.")
        let calls = await fixture.client.mutations
        XCTAssertTrue(calls.isEmpty)
        let journal = try await model.persistence.loadRestoreJournal()
        XCTAssertNil(journal)
        let lease = await model.playbackCoordinator.currentLease()
        XCTAssertNil(lease)
    }

    func testAcceptedBridgeSceneKeepsItsStateAcrossRecoveryRefresh() async throws {
        let fixture = try Fixture(suspendInventory: false)
        defer { fixture.cleanUp() }
        let model = fixture.model
        let preset = try XCTUnwrap(model.selectedPreset)

        await model.play(preset)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(model.playbackSnapshot.mode, .bridge)
        XCTAssertEqual(model.playbackSnapshot.phase, .accepted)
        XCTAssertTrue(model.hasRestorePoint)
        let accepted = model.playbackSnapshot
        let lease = await model.playbackCoordinator.currentLease()
        XCTAssertNotNil(lease)

        try await model.loadRecoveryState()
        XCTAssertEqual(model.playbackSnapshot, accepted)
        XCTAssertFalse(model.requiresRecovery)
        XCTAssertFalse(model.canUseEverydayControls)
        let current = await model.playbackCoordinator.currentLease()
        XCTAssertEqual(current, lease)
        let calls = await fixture.client.mutations
        XCTAssertEqual(calls, ["create", "recall"])
        _ = await model.playbackCoordinator.stopCurrent(reason: .user)
    }

    private struct Fixture {
        let suite = "HueBoard.BridgeIntent.\(UUID())"
        let defaults: UserDefaults
        let model: AppModel
        let client: IntentPlaybackClient

        @MainActor init(suspendInventory: Bool) throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            let area = StudioRehearsalRoom.sample.area
            client = IntentPlaybackClient(area: area, suspendInventory: suspendInventory)
            model = AppModel(setupDefaults: defaults, persistence: AppPersistence(suiteName: suite),
                bridgePlaybackClient: client)
            let profile = try BridgeProfile(bridgeID: "001788fffe123456", host: "fixture.local")
            model.profile = profile
            model.credential = .init(bridgeID: profile.bridgeID, applicationKey: "synthetic")
            model.connectionState = .ready
            model.areas = [area]
            model.selectedAreaID = area.id
            model.safetySettings.warningAcknowledged = true
        }

        func cleanUp() { defaults.removePersistentDomain(forName: suite) }
    }
}

private actor IntentPlaybackClient: HueBridgePlaybackClient {
    let area: HueArea
    let suspendInventory: Bool
    private var inventoryGate: CheckedContinuation<Void, Never>?
    private(set) var mutations: [String] = []

    init(area: HueArea, suspendInventory: Bool) {
        self.area = area
        self.suspendInventory = suspendInventory
    }

    var isWaitingForInventory: Bool { inventoryGate != nil }

    func releaseInventoryFailure() {
        let gate = inventoryGate
        inventoryGate = nil
        gate?.resume()
    }

    func inventory(profile: BridgeProfile, credential: HueBridgeCredential,
                   outputLimits: [HueResourceID: Double]) async throws -> [HueArea] {
        if suspendInventory {
            await withCheckedContinuation { inventoryGate = $0 }
            throw HueBoardError.network("Retired inventory failure")
        }
        return [area]
    }

    func sceneIfPresent(id: HueResourceID, profile: BridgeProfile,
                        credential: HueBridgeCredential) async throws -> HueSceneResource? { nil }

    func createScene(_ scene: HueSceneCreateRequest, profile: BridgeProfile,
                     credential: HueBridgeCredential) async throws -> HueResourceID {
        mutations.append("create")
        return .init(rawValue: "synthetic-scene")
    }

    func updateScene(id: HueResourceID, scene: HueSceneUpdateRequest, profile: BridgeProfile,
                     credential: HueBridgeCredential) async throws {
        mutations.append("update")
    }

    func recallScene(id: HueResourceID, profile: BridgeProfile,
                     credential: HueBridgeCredential) async throws {
        mutations.append("recall")
    }

    func updateLight(id: HueResourceID, action: HueLightAction, profile: BridgeProfile,
                     credential: HueBridgeCredential) async throws {
        mutations.append("light")
    }
}
