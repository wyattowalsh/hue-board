import Foundation
import HueBoardKit

public enum BridgeSceneOutcome: Equatable, Sendable {
    case idle
    case prepared(existingSceneID: HueResourceID?)
    case accepted(sceneID: HueResourceID)
    case uncertain(sceneID: HueResourceID?, message: String)
}

public actor BridgeSceneTransport: LightingTransport {
    public nonisolated let kind: LightingTransportKind = .bridgeScene
    public nonisolated let capabilities = LightingTransportCapabilities(
        performsPhysicalWrites: true,
        continuesWithoutAppExecution: true,
        supportsFrameSubmission: false,
        supportsHighRateFrames: false
    )

    private struct PreparedPlan: Sendable {
        let draft: HueSceneDraft
        let existingSceneID: HueResourceID?
    }

    private let client: any HueBridgePlaybackClient
    private let persistence: AppPersistence
    private let profile: BridgeProfile
    private let credential: HueBridgeCredential
    private let contract: HueBoardContract
    private let preset: HuePreset
    private let brightness: Double
    private let reduceLightMotion: Bool
    private let outputLimits: [HueResourceID: Double]
    private var plan: PreparedPlan?
    private(set) var activeLease: PlaybackWriterLease?
    private var currentOutcome: BridgeSceneOutcome = .idle
    private var drainingLease: PlaybackWriterLease?
    private var operationsInFlight = 0
    private var operationWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        client: any HueBridgePlaybackClient,
        persistence: AppPersistence,
        profile: BridgeProfile,
        credential: HueBridgeCredential,
        contract: HueBoardContract,
        preset: HuePreset,
        brightness: Double,
        reduceLightMotion: Bool = false,
        outputLimits: [HueResourceID: Double] = [:]
    ) {
        self.client = client
        self.persistence = persistence
        self.profile = profile
        self.credential = credential
        self.contract = contract
        self.preset = preset
        self.brightness = brightness
        self.reduceLightMotion = reduceLightMotion
        self.outputLimits = outputLimits
    }

    public func prepare(
        _ request: LightingPlaybackRequest,
        lease: PlaybackWriterLease
    ) async throws {
        guard request.transport == .bridgeScene else {
            throw PlaybackCoordinationError.transportMismatch(
                expected: .bridgeScene,
                actual: request.transport
            )
        }
        guard request.scope == lease.scope,
              request.scope.bridgeID == profile.bridgeID,
              request.presetID == preset.id
        else {
            throw PlaybackCoordinationError.staleLease(lease)
        }
        if let current = activeLease ?? drainingLease {
            throw PlaybackCoordinationError.busy(current)
        }
        activeLease = lease
        operationsInFlight += 1
        defer { completeOperation() }
        try requireActive(lease)

        let areas = try await client.inventory(
            profile: profile,
            credential: credential,
            outputLimits: outputLimits
        )
        try requireActive(lease)
        guard let area = areas.first(where: { $0.id == request.scope.areaID }) else {
            throw HueBoardError.missingResource("The selected area is no longer available.")
        }
        let draft = try HueSceneBuilder.build(
            area: area,
            preset: preset,
            contract: contract,
            brightness: brightness,
            reduceLightMotion: reduceLightMotion
        )

        var existingSceneID = try await persistence.sceneID(
            bridgeID: profile.bridgeID,
            areaID: area.id
        )
        try requireActive(lease)
        if let id = existingSceneID {
            let scene = try await client.sceneIfPresent(
                id: id,
                profile: profile,
                credential: credential
            )
            try requireActive(lease)
            if scene?.group?.resourceID != area.id
                || scene?.group?.resourceType != area.kind.rawValue
            {
                try await persistence.saveSceneID(
                    nil,
                    bridgeID: profile.bridgeID,
                    areaID: area.id
                )
                try requireActive(lease)
                existingSceneID = nil
            }
        }

        try await ensureRestoreJournal(
            area: area,
            touchedIDs: Set(draft.animatedLightIDs)
        )
        try requireActive(lease)
        plan = .init(draft: draft, existingSceneID: existingSceneID)
        currentOutcome = .prepared(existingSceneID: existingSceneID)
    }

    public func start(
        _ request: LightingPlaybackRequest,
        lease: PlaybackWriterLease
    ) async throws {
        try requireActive(lease)
        guard let plan else {
            throw HueBoardError.invalidResponse("Bridge scene playback was not prepared.")
        }
        operationsInFlight += 1
        defer { completeOperation() }
        var sceneID = plan.existingSceneID
        var mutationAttempted = false
        var recallAttempted = false

        do {
            try requireActive(lease)
            if let existing = sceneID {
                mutationAttempted = true
                try await client.updateScene(
                    id: existing,
                    scene: plan.draft.update,
                    profile: profile,
                    credential: credential
                )
                try requireActive(lease)
            } else {
                mutationAttempted = true
                sceneID = try await client.createScene(
                    plan.draft.create,
                    profile: profile,
                    credential: credential
                )
                try requireActive(lease)
                if let sceneID {
                    try await persistence.saveSceneID(
                        sceneID,
                        bridgeID: profile.bridgeID,
                        areaID: request.scope.areaID
                    )
                    try requireActive(lease)
                }
            }
            guard let sceneID else {
                throw HueBoardError.invalidResponse("Bridge returned no scene identifier.")
            }
            try requireActive(lease)
            recallAttempted = true
            try await client.recallScene(
                id: sceneID,
                profile: profile,
                credential: credential
            )
            try requireActive(lease)
            currentOutcome = .accepted(sceneID: sceneID)
        } catch {
            guard mutationAttempted else {
                activeLease = nil
                throw error
            }
            let stage = recallAttempted ? "recall" : "preparation"
            currentOutcome = .uncertain(
                sceneID: sceneID,
                message:
                    "Bridge scene \(stage) is uncertain: \(error.localizedDescription) Stop and restore before retrying."
            )
        }
    }

    public func submit(
        _ frame: LightingFrame,
        lease: PlaybackWriterLease
    ) async throws {
        throw PlaybackCoordinationError.frameSubmissionUnsupported(.bridgeScene)
    }

    public func stop(
        lease: PlaybackWriterLease,
        reason: PlaybackStopReason
    ) async {
        guard activeLease == lease || drainingLease == lease else { return }
        if activeLease == lease {
            activeLease = nil
            drainingLease = lease
            plan = nil
        }
        // Include persistence work in the drain. A replacement must not capture
        // its baseline while the retired preparation can still change storage.
        await waitForOperationsToFinish()
        if drainingLease == lease { drainingLease = nil }
    }

    private func completeOperation() {
        operationsInFlight -= 1
        guard operationsInFlight == 0 else { return }
        let waiters = operationWaiters
        operationWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func waitForOperationsToFinish() async {
        guard operationsInFlight > 0 else { return }
        await withCheckedContinuation { operationWaiters.append($0) }
    }

    public func outcome() -> BridgeSceneOutcome {
        currentOutcome
    }

    private func requireActive(_ lease: PlaybackWriterLease) throws {
        try Task.checkCancellation()
        guard activeLease == lease else {
            throw PlaybackCoordinationError.staleLease(lease)
        }
    }

    private func ensureRestoreJournal(
        area: HueArea,
        touchedIDs: Set<HueResourceID>
    ) async throws {
        _ = try await persistence.captureRestoreBaseline(bridgeID: profile.bridgeID, area: area, touchedIDs: touchedIDs)
    }
}
