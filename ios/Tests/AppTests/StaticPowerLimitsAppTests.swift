import Foundation
import HueBoardKit
import HueBoardNativeCore
import XCTest
@testable import Hue_Board

@MainActor
final class StaticPowerLimitsAppTests: XCTestCase {
    func testRoomPowerClampsRememberedBrightnessAndSkipsUnsafeLights() async throws {
        let low = light("limited", brightness: 90, ceiling: 35, minimum: 8)
        let plug = light("plug", brightness: nil, dimming: false)
        let fixture = try Fixture(lights: [
            low, plug,
            light("unknown", brightness: nil),
            light("infeasible", brightness: 50, ceiling: 10, minimum: 20),
            light("streaming", brightness: 50, streaming: true),
            light("no-power", brightness: 50, power: false)
        ])
        defer { fixture.cleanUp() }

        let receipt = await fixture.model.setAreaPower(true, in: fixture.scope)
        XCTAssertEqual(receipt, "Bridge accepted power on for 2 lights. Skipped 4.")
        let commands = await fixture.recorder.commands
        XCTAssertEqual(Set(commands.keys), [low.id, plug.id])
        XCTAssertEqual(commands[low.id], .init(on: .init(on: true), dimming: .init(brightness: 35)))
        XCTAssertEqual(commands[plug.id], .init(on: .init(on: true)))
        let journal = try await fixture.model.persistence.loadRestoreJournal()
        XCTAssertEqual(journal?.capturedLightIDs, [low.id, plug.id])
    }

    func testIndividualPowerUsesLightLimitWithoutApplyingStudioOrDynamicLimits() async throws {
        let lamp = light("lamp", brightness: 90, ceiling: 35)
        let fixture = try Fixture(lights: [lamp])
        defer { fixture.cleanUp() }
        fixture.model.roomLayout = .init(areaID: fixture.area.id, placements: [
            .init(id: lamp.id, selected: true, x: 0.5, y: 0.5, phase: 0, trim: 0.1, ceiling: 5)
        ])
        fixture.model.safetySettings.maximumDynamicBrightness = 10

        await fixture.model.setLightPower(lamp.id, on: true)
        let commands = await fixture.recorder.commands
        XCTAssertEqual(commands[lamp.id], .init(on: .init(on: true), dimming: .init(brightness: 35)))
        XCTAssertEqual(fixture.model.roomLayout?.placements.first?.ceiling, 5)
        XCTAssertEqual(fixture.model.safetySettings.maximumDynamicBrightness, 10)
    }

    func testIndividualPowerPreservesBrightnessAlreadyWithinLimits() async throws {
        let lamp = light("lamp", brightness: 20, ceiling: 35, minimum: 8)
        let fixture = try Fixture(lights: [lamp])
        defer { fixture.cleanUp() }
        await fixture.model.setLightPower(lamp.id, on: true)
        let commands = await fixture.recorder.commands
        XCTAssertEqual(commands[lamp.id]?.dimming?.brightness, 20)
    }

    func testInvalidIndividualPowerOnNeverCapturesBaselineOrAcquiresWriter() async throws {
        for lamp in [
            light("unknown", brightness: nil),
            light("nan", brightness: .nan),
            light("infinite", brightness: .infinity),
            light("infeasible", brightness: 50, ceiling: 10, minimum: 20)
        ] {
            let fixture = try Fixture(lights: [lamp])
            defer { fixture.cleanUp() }
            await fixture.model.setLightPower(lamp.id, on: true)
            try await assertNoSideEffects(fixture)
        }
    }

    func testRoomPowerWithNoEligibleOnActionsDoesNotCaptureBaselineOrAcquireWriter() async throws {
        let fixture = try Fixture(lights: [
            light("unknown", brightness: nil),
            light("infeasible", brightness: 50, ceiling: 10, minimum: 20)
        ])
        defer { fixture.cleanUp() }
        let receipt = await fixture.model.setAreaPower(true, in: fixture.scope)
        XCTAssertNil(receipt)
        try await assertNoSideEffects(fixture)
    }

    func testColorAndTemperatureRejectImpossibleOrNonfiniteBrightness() async throws {
        for lamp in [
            light("infeasible", brightness: 50, ceiling: 10, minimum: 20),
            light("nan", brightness: .nan),
            light("infinite", brightness: .infinity)
        ] {
            for useTemperature in [false, true] {
                let fixture = try Fixture(lights: [lamp])
                defer { fixture.cleanUp() }
                if useTemperature { await fixture.model.setLightTemperature(lamp.id, mirek: 250) }
                else { await fixture.model.setLightColor(lamp.id, rgb: .init(red: 1, green: 0, blue: 0)) }
                try await assertNoSideEffects(fixture)
            }
        }
    }

    func testColorAndTemperatureKeepExistingBoundedFallbackWhenBrightnessIsMissing() async throws {
        for useTemperature in [false, true] {
            let lamp = light("lamp", brightness: nil, ceiling: 35)
            let fixture = try Fixture(lights: [lamp])
            defer { fixture.cleanUp() }
            if useTemperature { await fixture.model.setLightTemperature(lamp.id, mirek: 250) }
            else { await fixture.model.setLightColor(lamp.id, rgb: .init(red: 1, green: 0, blue: 0)) }
            let commands = await fixture.recorder.commands
            let action = try XCTUnwrap(commands[lamp.id])
            XCTAssertEqual(action.on?.on, true)
            XCTAssertEqual(action.dimming?.brightness, 35)
            if useTemperature { XCTAssertEqual(action.colorTemperature?.mirek, 250) }
            else { XCTAssertNotNil(action.color) }
        }
    }

    func testOffAndPowerOnlyDevicesRetainPurePowerActions() async throws {
        let lamps = [
            light("unknown", brightness: nil),
            light("infeasible", brightness: 50, ceiling: 10, minimum: 20),
            light("plug", brightness: nil, dimming: false)
        ]
        let fixture = try Fixture(lights: lamps)
        defer { fixture.cleanUp() }
        let receipt = await fixture.model.setAreaPower(false, in: fixture.scope)
        XCTAssertEqual(receipt, "Bridge accepted power off for 3 lights.")
        let commands = await fixture.recorder.commands
        XCTAssertEqual(commands.count, 3)
        XCTAssertTrue(commands.values.allSatisfy { $0 == .init(on: .init(on: false)) })

        let plugFixture = try Fixture(lights: [lamps[2]])
        defer { plugFixture.cleanUp() }
        await plugFixture.model.setLightPower(lamps[2].id, on: true)
        let plugCommands = await plugFixture.recorder.commands
        XCTAssertEqual(plugCommands[lamps[2].id], .init(on: .init(on: true)))
    }

    private func assertNoSideEffects(_ fixture: Fixture, file: StaticString = #filePath, line: UInt = #line) async throws {
        let commands = await fixture.recorder.commands
        let journal = try await fixture.model.persistence.loadRestoreJournal()
        let acquisitions = await fixture.model.playbackCoordinator.debugWriterAcquisitions
        XCTAssertTrue(commands.isEmpty, file: file, line: line)
        XCTAssertNil(journal, file: file, line: line)
        XCTAssertEqual(acquisitions, 0, file: file, line: line)
        XCTAssertFalse(fixture.model.hasRestorePoint, file: file, line: line)
        XCTAssertNotNil(fixture.model.errorMessage, file: file, line: line)
    }

    private func light(_ name: String, brightness: Double?, ceiling: Double = 100,
                       minimum: Double = 1, dimming: Bool = true,
                       streaming: Bool = false, power: Bool = true) -> HueLight {
        .init(id: .init(rawValue: name), ownerID: nil, name: name, isOn: false,
              brightness: brightness, color: nil, colorTemperatureMirek: nil, gamut: nil,
              capabilities: .init(power: power, dimming: dimming, color: dimming,
                  colorTemperature: dimming, dynamicPalette: false, streaming: streaming),
              outputLimit: ceiling, minimumBrightness: minimum,
              temperatureMinimumMirek: 153, temperatureMaximumMirek: 500)
    }

    private struct Fixture {
        let suite = "HueBoard.StaticPowerLimits.\(UUID())"
        let defaults: UserDefaults
        let recorder = StaticPowerRecorder()
        let model: AppModel
        let area: HueArea
        let scope: LightingScope

        @MainActor init(lights: [HueLight]) throws {
            defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            // Unpinned fixture profiles fail readback before any network request.
            let profile = try BridgeProfile(bridgeID: "001788fffe123456", host: "fixture.local")
            area = .init(id: .init(rawValue: "room"), kind: .room, name: "Test room", lights: lights)
            scope = .init(bridgeID: profile.bridgeID, areaID: area.id)
            model = AppModel(setupDefaults: defaults, persistence: AppPersistence(suiteName: suite),
                             directControlClient: recorder)
            model.profile = profile
            model.credential = .init(bridgeID: profile.bridgeID, applicationKey: "synthetic")
            model.connectionState = .ready
            model.areas = [area]
            model.selectedAreaID = area.id
        }

        func cleanUp() { defaults.removePersistentDomain(forName: suite) }
    }
}

private actor StaticPowerRecorder: HueLightUpdateSending {
    private(set) var commands: [HueResourceID: HueLightAction] = [:]

    func updateLight(id: HueResourceID, action: HueLightAction, profile: BridgeProfile,
                     credential: HueBridgeCredential) async throws {
        commands[id] = action
    }
}
