#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/desktop
xcrun swiftc -swift-version 5 -O -parse-as-library -module-cache-path build/desktop/test-cache desktop/ArcherControl/BootSessionStore.swift desktop/ArcherControl/BootIPC.swift desktop/ArcherControl/BootMetadataConnection.swift desktop/ArcherControl/BootObservationIPC.swift desktop/ArcherControl/BootBoundaryIPC.swift desktop/ArcherControl/BootRecoveryIPC.swift desktop/ArcherControl/BootControlConnection.swift desktop/ArcherControl/BootRecoveryControlBackend.swift desktop/ArcherControl/BootDeadlines.swift desktop/Tests/BootControlFixture.swift desktop/Tests/BootRecoveryConnectionTests.swift -o build/desktop/BootRecoveryConnectionTests
build/desktop/BootRecoveryConnectionTests
