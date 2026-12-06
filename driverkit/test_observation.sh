#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/driverkit build/desktop
clang++ -std=c++17 -Wall -Wextra -Werror -Iinclude -fsanitize=address,undefined -fno-omit-frame-pointer tests/driver_boot_observation_test.cpp -o build/driverkit/driver-boot-observation-test
build/driverkit/driver-boot-observation-test
xcrun swiftc -swift-version 5 -O -parse-as-library -module-cache-path build/desktop/test-cache desktop/ArcherControl/BootSessionStore.swift desktop/ArcherControl/BootIPC.swift desktop/ArcherControl/BootMetadataConnection.swift desktop/ArcherControl/BootObservationIPC.swift desktop/Tests/BootObservationFixture.swift desktop/Tests/BootObservationTests.swift -o build/desktop/BootObservationTests
build/desktop/BootObservationTests
