import Foundation
import HueBoardKit
import HueBoardNativeCore

@MainActor
extension AppModel {
  func play(_ preset: HuePreset) async {
    guard canPlayScene else { return }
    guard !requiresDynamicLightConsent(for: .bridge(presetID: preset.id)) else { return }
    guard let profile, let credential, let area = selectedArea else { return }
    let generation = emergencyGeneration
    isBusy = true
    playback.beginBridge(presetID: preset.id)
    let replacedExistingPlayback = activePlaybackLease != nil
    defer { if generation == emergencyGeneration { isBusy = false } }

    await stopCoordinatedPlayback(reason: .replaced)
    guard generation == emergencyGeneration, !emergencyOffInFlight,
          playback.snapshot.mode == .bridge else { return }
    let transport = BridgeSceneTransport(
      client: bridgePlaybackClient,
      persistence: persistence,
      profile: profile,
      credential: credential,
      contract: contract,
      preset: preset,
      brightness: effectiveDynamicBrightness,
      reduceLightMotion: effectiveSafetySettings.reduceLightMotion,
      outputLimits: preservedOutputCeilings()
    )
    let request = LightingPlaybackRequest(
      scope: .init(bridgeID: profile.bridgeID, areaID: area.id),
      transport: .bridgeScene,
      presetID: preset.id
    )

    var ownedLease: PlaybackWriterLease?
    do {
      let lease = try await playbackCoordinator.begin(request, using: transport)
      ownedLease = lease
      try checkControlIntent(generation)
      activePlaybackLease = lease
      hasRestorePoint = true
      restoreAreaID = area.id
      let journal = try await persistence.loadRestoreJournal()
      try checkControlIntent(generation)
      guard activePlaybackLease == lease else { throw CancellationError() }
      if let journal,
         journal.bridgeID == profile.bridgeID, journal.areaID == area.id {
        observeRestoreJournal(journal)
      }

      let outcome = await transport.outcome()
      try checkControlIntent(generation)
      guard activePlaybackLease == lease else { throw CancellationError() }
      switch outcome {
      case .accepted(let sceneID):
        playback.markBridgeRequestPending(sceneID: sceneID)
        playback.markBridgeAccepted(sceneID: sceneID)
        selectedPresetID = preset.id
        note =
          "\(preset.name) was accepted by the Bridge and continues independently after you leave the app."
      case .uncertain(let sceneID, let message):
        if let sceneID { playback.markBridgeRequestPending(sceneID: sceneID) }
        playback.markUncertain(message)
        note = message
        errorMessage = message
      case .prepared, .idle:
        playback.markUncertain(
          "Bridge playback returned without a final accepted or uncertain outcome. Stop and restore before retrying."
        )
        note = playback.snapshot.message
        errorMessage = playback.snapshot.message
      }
    } catch {
      if let ownedLease {
        _ = await playbackCoordinator.stopCurrent(reason: .failed, matching: ownedLease)
      }
      guard generation == emergencyGeneration, !emergencyOffInFlight else { return }
      if activePlaybackLease == ownedLease { activePlaybackLease = nil }
      let journal = try? await persistence.loadRestoreJournal()
      guard generation == emergencyGeneration, !emergencyOffInFlight else { return }
      if let journal,
         journal.bridgeID == profile.bridgeID,
         journal.areaID == area.id
      {
        observeRestoreJournal(journal)
      }
      if replacedExistingPlayback || hasRestorePoint {
        playback.markUncertain(
          "Could not prepare the new Bridge scene: \(error.localizedDescription) Previous output may still be active; stop and restore before retrying."
        )
      } else {
        playback.stop(
          "Could not prepare Bridge playback: \(error.localizedDescription) No scene mutation or recall was sent."
        )
      }
      note = playback.snapshot.message
      errorMessage = playback.snapshot.message
    }
  }
}
