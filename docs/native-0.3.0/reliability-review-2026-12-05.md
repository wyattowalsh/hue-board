# Hue Board reliability review and build 9 candidate

December 5, 2026 · Baseline `f8946ed63298b2ea389daf55845504d48a39f029`

## Outcome

The source candidate is **native 0.3.0 (9)**. It preserves the four-tab interface and repairs recovery refresh, interrupted scene preparation, background-task identity, foreground cancellation, late emergency feedback, static light limits and install validation. The changes have executable regression coverage using synthetic fixtures. They do not establish a signed or installed build 9.

The Mac was offline during this work. The last documented phone inventory in the [earlier qualification record](qualification.md) is **0.2.2 (6)**. Build 8 has historical Apple compilation and signing evidence; that evidence does not qualify build 9. No physical Hue command, device install, recovery deletion or credential change was performed during this review.

## Findings and corrections

| Finding | Severity | Evidence and consequence | Correction and verification |
| --- | --- | --- | --- |
| RV-001: Refresh changed a current-session baseline into interrupted recovery | P1 | `AppModel+Recovery.swift` rebuilt playback as failed/uncertain for every matching journal. An inventory refresh after a normal control could disable further controls; a refresh could also erase Live session presentation. | Remember the observed journal UUID in memory. Preserve the same session while retaining fail-closed cold-launch, replacement and foreign-journal recovery. `RecoveryRefreshAppTests` verifies repeated controls, retained snapshots and active-writer state. |
| RV-002: A canceled scene read could still mutate recovery storage | P1 | `BridgeSceneTransport.prepare` lacked a preparation lease and post-await checks. Cancellation during inventory/scene lookup could still discard a scene registry entry and capture a baseline. Two new tests reproduced five assertion failures on the original source. | Own the lease during preparation, check it after asynchronous boundaries and drain the whole operation, including persistence. The eight transport tests pass, including both new regressions and the existing in-flight update/recall case. |
| RV-003: Continued-processing registration used the production ID for development installations | P1 | The coordinator and plist hardcoded `com.wyattowalsh.HueBoard.live`, while the development app uses a different bundle identifier. The shared pending slot also allowed an old callback to claim a replacement job, and cancel released running ownership before cleanup. | Derive a unique job identifier from the installed bundle; use a matching plist wildcard, explicit registration rejection, identifier-bound callbacks and ownership through canceled cleanup. Eleven tests compile the shipping coordinator against a simulated scheduler. |
| RV-004: Backgrounding left foreground Engine work or pending Engine startup alive | P1 | The handler required a capture-session ID, so microphone/media work stopped but Engine startup and foreground fallback did not. | Cancel pending startup and all foreground Live work on backgrounding. Preserve already-submitted continued processing. Tests cover cancellation and absence of automatic restart. |
| RV-005: Retired Bridge work could overwrite newer emergency feedback | P2 | Resumed error handling and `defer` in `play()` could replace newer playback/note/error and clear its busy state. The original implementation fails the new suspended-inventory tests. | Check the emergency generation after awaits and before feedback; drain only the operation's own lease. Restore completion now also checks the generation around persistence and readback. |
| RV-006: Static turn-on could omit a light-level brightness maximum | P2 | Power-on omitted dimming even when remembered brightness exceeded `HueLight.outputLimit`. Color/temperature could omit dimming when minimum exceeded maximum. This is a supported-model defect; no overbright owner fixture was observed. | Share a bounded static power action. Reject unknown/nonfinite turn-on brightness and impossible ranges before acquiring a writer or capturing recovery. Off, plugs and the existing bounded color/temperature fallback remain available. Eight new tests verify these cases. |
| RV-007: Installation could select an unrelated or mismatched product | P1 | The helper chose the first `.app` in derived data. The doctor compared a provisioning identifier with a human-readable table that can contain a different CoreDevice identifier. | Select exactly `Hue Board.app`; verify bundle/version/build/platform, strict signature and signing team before installation. Resolve the chosen device directly. Fifteen new black-box tests run the shell entry points with simulated Apple command outputs. |
| RV-008: Canceling saved-mix export appeared as an app error | P3 | `StudioLibrarySection` handled user cancellation as an export failure, unlike the other transfer flows. | Reuse the existing cancellation classifier. Real export failures remain visible. Native rendered verification is pending. |
| RV-009: Web map dragging competed with vertical page panning | P2 | A real downward touch gesture produced `pointercancel` and stopped the fixture before the intended position. Setting gesture handling on the SVG group alone did not fix it. | Apply `touch-action: none` to editable markers and their rendered children; retain page scrolling on empty map space. Six real-touch checks pass for position changes, preserved fixture metadata and zero light commands. |

### Limits that remain separate

`HueLight.outputLimit` is the light-level maximum used by static brightness controls. `HueFixturePlacement.ceiling` and `trim` belong to Studio. The dynamic brightness maximum is a playback safety setting. The static-control correction does not apply Studio limits or the dynamic maximum to ordinary light controls. Current inventory defaults the light-level limit to 100 unless an existing limit is supplied; this review did not find a current UI setter for a lower light-level value.

### Background API basis

Apple's [continued-processing request initializer](https://developer.apple.com/documentation/backgroundtasks/bgcontinuedprocessingtaskrequest/init(identifier:title:subtitle:)) documents the bundle-prefixed identifier and wildcard base. [WWDC25: Finish tasks in the background](https://developer.apple.com/videos/play/wwdc2025/227/) describes registration in response to user intent at 14:00, progress, cancellation and bounded execution. These requirements informed the correction. They do not prove acceptance by the real scheduler on this phone.

The web gesture correction follows [Pointer Events, direct manipulation behavior](https://www.w3.org/TR/pointerevents3/#the-touch-action-css-property). Its rendered checks remain separate from native SwiftUI touch and accessibility qualification.

## Review coverage

The review traced connection and credential boundaries; inventory and event refresh; ordinary room and individual controls; Bridge scene preparation and recall; Live startup, execution, cancellation and restoration; baseline persistence and accepted-restore readback; Studio previews, inputs and file transfers; the native Lights/Scenes/Studio/Room/Settings views; the Scriptable/web state bridge and map interaction; build generation, pinned release assets, CI definitions and device installation helpers.

Existing safeguards were retained: pinned local TLS, separate Keychain credentials, no lighting writes on open or preview, capability filtering, one writer per scope, an original baseline captured before mutation, compare-and-swap recovery updates, partial readback retention, explicit file review and offline UI assets. Passing synthetic checks supports those code paths; physical output, operating-system permissions and competing-controller behavior still need device evidence.

## Executed validation

| Check | Environment | Result and boundary |
| --- | --- | --- |
| Node regressions | Node 24.22.3, pnpm 10.17.1, Linux x86_64 | **217 passed**, zero failures or skips, including 15 new install-helper cases. Apple commands in those cases are simulated. |
| Timing scenarios | Same Node environment | **8 passed**. Simulated transport timing, not measured Hue Bridge latency. |
| Shared Swift package | Swift 6.2.3, Linux x86_64, complete strict concurrency, warnings as errors | **125 passed**, zero failures. Apple-specific JavaScriptCore and media branches are unavailable on Linux; the platform-gating test is not an Apple engine test. |
| Portable AppModel selection | Swift 6.2.3, shipping models with documented Apple-service substitutes | **46 passed**, zero failures in the final integration run. Authored targets enforce warnings as errors and complete concurrency. SwiftPM-generated discovery warnings remain as detailed below. One JavaScriptCore-dependent sweep is explicitly excluded. |
| Continued-processing coordinator | Swift 6.2.3, shipping coordinator plus simulated `BackgroundTasks`, strict concurrency, warnings as errors | **11 passed**, zero failures. Actual iOS scheduling, entitlement matching, Live Activity behavior and background networking remain open. |
| TypeScript, production source build and native contract export | Pinned dependencies | Passed. Native contract and engine resources remained byte-identical after regeneration. |
| Published Scriptable artifact | SHA-256 / immutable manifest | Passed. The published 5.3.0 bytes, manifest and installer pin remain unchanged. |
| Shell syntax, Python syntax, YAML parsing, whitespace | Local tooling | Passed for changed scripts/configuration. |
| Rendered web UI | Isolated Chromium 158.0.8127.88, production offline pages and synthetic fixtures | **200 checks passed**: 98 animation UI, 62 everyday UI, 8 animation controller, 26 everyday controller and 6 touch checks. A launch/evaluation adapter reused the remote browser while preserving the assertions. This is web rendering evidence, not native iPhone evidence. |
| Xcode compile/sign, native rendering, simulator and physical iPhone | Required Apple host/device | **Not run for build 9.** Mac offline. |

The new transport, recovery, foreground-lifecycle, Bridge-intent and static-limit tests were also run against the original relevant implementations and failed as expected before their corrections. Tests use synthetic bridge identities and do not send commands to a household Bridge.

The local browser could not start because the execution environment denied a required socket operation. The web suites therefore ran through an isolated remote browser. The adapter uses the existing browser connection, matches Playwright's main-world evaluation semantics and invokes the original asynchronous test entry points. Product fixture hashes were checked after transfer; test assertions were unchanged. The [rendered evidence](evidence-2026-12-05/README.md) includes the five result reports, 14-file input manifest and three inspected 390-pixel screenshots.

SwiftPM 6.2.3's generated `HueModelHarnessPackageDiscoveredTests` adapter emits actor-isolation diagnostics under complete concurrency checking. Applying warnings as errors globally failed at that generated adapter. The final AppModel harness scopes warnings as errors to all three authored targets (the app, support adapter and XCTest sources), retains global complete concurrency checking and leaves generated warnings visible. It adds no unchecked sendability, concurrency suppression or test exclusions. This is not a warning-free whole-harness claim; the separately executed shared-package gate remains globally warning-free with warnings as errors.

Reproduce the portable Swift checks with Swift 6.2 or newer:

```sh
swift test --package-path ios/Packages/HueBoardKit --jobs 4 \
  -Xswiftc -warnings-as-errors -Xswiftc -strict-concurrency=complete
sh tests/native-appmodel/run.sh --local
sh tests/native-continued-processing/run.sh
```

## Distribution and device handoff

The checked-in Scriptable 5.3.0 distribution stays pinned to its existing immutable commit and SHA-256. The web touch correction is development source, not a newly published Scriptable release. A rebuilt candidate differs from the frozen 5.3.0 bytes; the `verify:rebuild` release gate still requires a separately qualified, versioned patch distribution and manifest. Generated development output must not replace the pinned artifact in this change.

When the Mac is reachable, build the exact reviewed revision with its existing development bundle and team. The helper now rejects the old build 8 product when the source declares build 9. Before updating the paired phone, follow the [existing-installation procedure](../../ios/DeviceSmoke/README.md): obtain a fresh app inventory and private state backup, verify the state checksum and idle/recovery condition, preserve the original identity and Keychain access, then perform the in-place installation. Never clear a pending recovery journal to make an install check pass.

After installation, independently verify **0.3.0 (9)** on the device and exercise the existing browse flow with the positive write-audit activation marker and zero lighting writes. Native VoiceOver, large text, reduced motion, local-network/microphone/file permission flows and background scheduling remain required. User-started fixture tests should then cover repeated ordinary changes, Bridge Play, foreground/background Live, stop/restore, interruptions and fresh readback. API acceptance and optical output remain distinct observations.
