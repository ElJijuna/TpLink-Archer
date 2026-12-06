#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/desktop
xcrun swiftc -swift-version 5 -O -parse-as-library -module-cache-path build/desktop/test-cache desktop/ArcherControl/BootSessionStore.swift desktop/ArcherControl/BootIPC.swift desktop/ArcherControl/BootMetadataConnection.swift desktop/ArcherControl/BootObservationIPC.swift desktop/ArcherControl/BootUSBObservation.swift desktop/ArcherControl/BootRecoveryAssessment.swift desktop/Tests/BootObservationFixture.swift desktop/Tests/BootRecoveryAssessmentTests.swift -o build/desktop/BootRecoveryAssessmentTests
build/desktop/BootRecoveryAssessmentTests
