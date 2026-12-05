#!/bin/sh
set -eu

checkout=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/Sources/BackgroundTasks" "$scratch/Sources/Hue_Board" "$scratch/Tests/ContinuedProcessingTests"
ln -s "$checkout/tests/native-continued-processing/Package.swift" "$scratch/Package.swift"
ln -s "$checkout/tests/native-continued-processing/BackgroundTasks.swift" "$scratch/Sources/BackgroundTasks/"
ln -s "$checkout/ios/App/Services/ContinuedLiveCoordinator.swift" "$scratch/Sources/Hue_Board/"
ln -s "$checkout/tests/native-continued-processing/ContinuedLiveCoordinatorTests.swift" "$scratch/Tests/ContinuedProcessingTests/"
cd "$scratch"
swift --version
swift test --jobs 2 -Xswiftc -warnings-as-errors -Xswiftc -strict-concurrency=complete
