#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/desktop
xcrun swiftc -swift-version 5 -O -parse-as-library -module-cache-path build/desktop/test-cache desktop/ArcherControl/Boot*.swift         desktop/Tests/BootControlFixture.swift desktop/Tests/BootRecoveryConnectionTests.swift -o build/desktop/BootRecoveryConnectionTests
build/desktop/BootRecoveryConnectionTests
