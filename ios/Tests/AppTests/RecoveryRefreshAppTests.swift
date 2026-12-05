import Foundation
import HueBoardKit
import HueBoardNativeCore
import XCTest
@testable import Hue_Board

@MainActor
final class RecoveryRefreshAppTests: XCTestCase {
    func testEverydayControlsRemainAvailableAfterKnownBaselineRefresh() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = fixture.model
        let scope = LightingScope(bridgeID: fixture.profile.bridgeID, areaID: fixture.area.id)

        let first = await model.setAreaBrightness(40, in: scope)
        XCTAssertNotNil(first)
        let original = try await model.persistence.loadRestoreJournal()
        XCTAssertNotNil(original)
        let playback = model.playbackSnapshot

        // Inventory refreshes call this same recovery reconciliation after readback.
        try await model.loadRecoveryState()
        XCTAssertEqual(model.playbackSnapshot, playback)
        XCTAssertTrue(model.hasRestorePoint)
        XCTAssertFalse(model.requiresRecovery)
        XCTAssertTrue(model.canUseEverydayControls)

        let second = await model.setAreaBrightness(70, in: scope)
        XCTAssertNotNil(second)
        let commands = await fixture.recorder.commands
        XCTAssertEqual(commands.count, 2)
        let retained = try await model.persistence.loadRestoreJournal()
        XCTAssertEqual(retained, original, "Further controls preserve the first captured state.")
    }

    func testKnownLiveBaselineRefreshPreservesSessionAndWriter() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = fixture.model
        let touched = Set(fixture.area.lights.map(\.id))
        try await model.ensureRestoreJournal(profile: fixture.profile, area: fixture.area, touchedIDs: touched)
        let transport = RestAmbientTransport(client: fixture.recorder, profile: fixture.profile,
            credential: fixture.credential, allowedLightIDs: touched)
        let lease = try await model.playbackCoordinator.begin(
            .init(scope: .init(bridgeID: fixture.profile.bridgeID, areaID: fixture.area.id),
                  transport: .restAmbient, presetID: "ion-eclipse", duration: 300), using: transport)
        model.activePlaybackLease = lease
        _ = model.playback.beginLive(presetID: "ion-eclipse", duration: 300, continued: true)
        model.playback.updateLiveProgress(0.4)
        let running = model.playbackSnapshot

        try await model.loadRecoveryState()
        XCTAssertEqual(model.playbackSnapshot, running)
        XCTAssertTrue(model.isLiveRunning)
        XCTAssertFalse(model.canUseEverydayControls)
        XCTAssertFalse(model.canPlayScene)
        let current = await model.playbackCoordinator.currentLease()
        XCTAssertEqual(current, lease)
        let commands = await fixture.recorder.commands
        XCTAssertTrue(commands.isEmpty)
        _ = await model.playbackCoordinator.stopCurrent(reason: .user, matching: lease)
    }

    func testColdLaunchAndReplacementJournalStillRequireRecovery() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = fixture.model
        let touched = Set(fixture.area.lights.map(\.id))
        try await model.ensureRestoreJournal(profile: fixture.profile, area: fixture.area, touchedIDs: touched)

        let reopened = AppModel(setupDefaults: fixture.defaults,
            persistence: AppPersistence(suiteName: fixture.suite), directControlClient: fixture.recorder)
        reopened.profile = fixture.profile
        reopened.credential = fixture.credential
        reopened.connectionState = .ready
        try await reopened.loadRecoveryState()
        XCTAssertTrue(reopened.requiresRecovery)
        XCTAssertEqual(reopened.playbackSnapshot.phase, .uncertain)
        XCTAssertFalse(reopened.canUseEverydayControls)
        let failed = reopened.playbackSnapshot
        try await reopened.loadRecoveryState()
        XCTAssertEqual(reopened.playbackSnapshot, failed, "A refresh cannot dismiss recovery.")

        let replacement = RestoreJournal(bridgeID: fixture.profile.bridgeID,
            area: fixture.area, lights: fixture.area.lights)
        try await model.persistence.saveRestoreJournal(replacement)
        try await model.loadRecoveryState()
        XCTAssertTrue(model.requiresRecovery)
        XCTAssertEqual(model.playbackSnapshot.phase, .uncertain)
        XCTAssertFalse(model.canUseEverydayControls)
        let commands = await fixture.recorder.commands
        XCTAssertTrue(commands.isEmpty)
    }

    func testKnownBaselineDoesNotHideForeignRecoveryOrClearFailedPlayback() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = fixture.model
        let touched = Set(fixture.area.lights.map(\.id))
        try await model.ensureRestoreJournal(profile: fixture.profile, area: fixture.area, touchedIDs: touched)
        model.playback.fail("A command needs review.")
        let failed = model.playbackSnapshot
        try await model.loadRecoveryState()
        XCTAssertEqual(model.playbackSnapshot, failed)
        XCTAssertTrue(model.requiresRecovery)

        model.profile = try BridgeProfile(bridgeID: "001788fffeabcdef", host: "other-fixture.local")
        try await model.loadRecoveryState()
        XCTAssertTrue(model.foreignRecoveryPending)
        XCTAssertFalse(model.hasRestorePoint)
        XCTAssertNil(model.restoreAreaID)
        XCTAssertTrue(model.requiresRecovery)
        XCTAssertFalse(model.canUseEverydayControls)
    }

    private struct Fixture {
        let suite = "HueBoard.RecoveryRefresh.\(UUID())"
        let defaults: UserDefaults
        let model: AppModel
        let recorder = RecoveryCommandRecorder()
        let profile: BridgeProfile
        let credential: HueBridgeCredential
        let area: HueArea

        @MainActor init() throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            profile = try BridgeProfile(bridgeID: "001788fffe123456", host: "fixture.local")
            credential = .init(bridgeID: profile.bridgeID, applicationKey: "synthetic")
            let light = HueLight(id: .init(rawValue: "lamp"), ownerID: nil, name: "Test lamp", isOn: true,
                brightness: 50, color: nil, colorTemperatureMirek: nil, gamut: nil,
                capabilities: .init(power: true, dimming: true, color: false,
                    colorTemperature: false, dynamicPalette: false))
            area = .init(id: .init(rawValue: "room"), kind: .room, name: "Test room", lights: [light])
            model = AppModel(setupDefaults: defaults, persistence: AppPersistence(suiteName: suite),
                directControlClient: recorder)
            model.profile = profile
            model.credential = credential
            model.connectionState = .ready
            model.areas = [area]
            model.selectedAreaID = area.id
        }

        func cleanUp() { defaults.removePersistentDomain(forName: suite) }
    }
}

private actor RecoveryCommandRecorder: HueLightUpdateSending {
    private(set) var commands: [HueLightAction] = []

    func updateLight(id: HueResourceID, action: HueLightAction, profile: BridgeProfile,
                     credential: HueBridgeCredential) async throws {
        commands.append(action)
    }
}
