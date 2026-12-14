#!/bin/zsh
set -eu
cd "${0:A:h}"
mkdir -p build/ModuleCache
swiftc -module-cache-path build/ModuleCache Sources/DisplayLayout.swift Sources/Tracking.swift Sources/CenterFaceTracker.swift Sources/CalibrationStore.swift Tests/main.swift -o build/TrackingTests
build/TrackingTests
