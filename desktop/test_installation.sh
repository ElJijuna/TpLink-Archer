#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/desktop
xcrun swiftc -swift-version 5 -O -parse-as-library -module-cache-path build/desktop/test-cache desktop/ArcherControl/DriverInstallPolicy.swift desktop/ArcherControl/DriverInstallation.swift desktop/Tests/DriverInstallationTests.swift -o build/desktop/DriverInstallationTests
build/desktop/DriverInstallationTests
