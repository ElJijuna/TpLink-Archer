#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/desktop
xcrun swiftc -swift-version 5 -O -parse-as-library -module-cache-path build/desktop/test-cache desktop/ArcherControl/BootSessionStore.swift desktop/Tests/BootSessionStoreTests.swift -o build/desktop/BootSessionStoreTests
build/desktop/BootSessionStoreTests
