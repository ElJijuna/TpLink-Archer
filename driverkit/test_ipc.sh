#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/driverkit build/desktop
clang++ -std=c++17 -Wall -Wextra -Werror -Iinclude -fsanitize=address,undefined -fno-omit-frame-pointer tests/driver_boot_ipc_test.cpp -o build/driverkit/driver-boot-ipc-test
./build/driverkit/driver-boot-ipc-test
xcrun swiftc -swift-version 5 -O -parse-as-library -module-cache-path build/desktop/test-cache desktop/ArcherControl/BootSessionStore.swift desktop/ArcherControl/BootIPC.swift desktop/Tests/BootIPCTests.swift -o build/desktop/BootIPCTests
./build/desktop/BootIPCTests
