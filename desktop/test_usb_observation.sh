#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/desktop
xcrun swiftc -swift-version 5 -O -parse-as-library -module-cache-path build/desktop/test-cache desktop/ArcherControl/BootUSBObservation.swift desktop/Tests/BootUSBObservationTests.swift -o build/desktop/BootUSBObservationTests
build/desktop/BootUSBObservationTests
