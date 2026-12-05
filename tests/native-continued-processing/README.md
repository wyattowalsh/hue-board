# Continued-processing lifecycle tests

Run with Swift 6 or later on Linux or macOS:

```sh
sh tests/native-continued-processing/run.sh
```

The harness compiles the **actual** `ContinuedLiveCoordinator.swift` with complete strict concurrency and warnings as errors. A deliberately simulated `BackgroundTasks` module controls registration, submission, delivery and expiration. Tests cover development/release bundle prefixes, per-job identity, registration and submission rejection, stale callbacks, cancellation races, exclusive ownership through cleanup, expiration before task installation, progress validation and unexpected task delivery. No Bridge connection, credential, light write or Apple scheduler is used.

The simulated module validates coordinator bookkeeping. It does **not** validate the Apple framework's ABI, scheduling policy, entitlement matching, background network execution, Live Activity UI, device power behavior or physical lights. Compile with the real iOS SDK and exercise continued Ambient Live on iPhone before claiming those capabilities.

The app's permitted identifier is `$(PRODUCT_BUNDLE_IDENTIFIER).live.*`. Each user request registers and submits a concrete identifier with a unique suffix. Apple documents the bundle-prefixed wildcard in the [request initializer](https://developer.apple.com/documentation/backgroundtasks/bgcontinuedprocessingtaskrequest/init(identifier:title:subtitle:)) and permits continued-processing handler registration in response to user intent in [WWDC25, Finish tasks in the background](https://developer.apple.com/videos/play/wwdc2025/227/) at 14:00. The general scheduler registration page's launch-time rule describes other task types; continued-processing uses the later registration described by this session.
