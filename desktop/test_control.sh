#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/desktop build/driverkit
python3 driverkit/bind_firmware.py
clang++ -std=c++17 -Wall -Wextra -Werror -Iinclude -Ibuild/driverkit/firmware -fsanitize=address,undefined -fno-omit-frame-pointer tests/driver_boot_owner_test.cpp -o build/driverkit/driver-boot-owner-test
xcrun swiftc -swift-version 5 -O -parse-as-library -module-cache-path build/desktop/test-cache desktop/ArcherControl/BootSessionStore.swift desktop/ArcherControl/BootIPC.swift desktop/ArcherControl/BootMetadataConnection.swift desktop/ArcherControl/BootObservationIPC.swift desktop/ArcherControl/BootBoundaryIPC.swift desktop/ArcherControl/BootRecoveryIPC.swift desktop/ArcherControl/BootControlConnection.swift desktop/ArcherControl/BootControlRunner.swift desktop/ArcherControl/BootDeadlines.swift desktop/Tests/BootControlFixture.swift desktop/Tests/BootControlTests.swift -o build/desktop/BootControlTests
build/desktop/BootControlTests
