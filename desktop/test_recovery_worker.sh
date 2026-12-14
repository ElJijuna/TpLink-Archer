#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/driverkit build/desktop
python3 driverkit/bind_firmware.py
clang++ -std=c++17 -Wall -Wextra -Werror -Iinclude -Ibuild/driverkit/firmware -fsanitize=address,undefined -fno-omit-frame-pointer tests/driver_boot_recovery_ipc_test.cpp -o build/driverkit/driver-boot-recovery-ipc-test
xcrun swiftc -swift-version 5 -O -parse-as-library -D ARCHER_BOOT_RECOVERY_TESTING -module-cache-path build/desktop/test-cache desktop/ArcherControl/Boot*.swift desktop/Tests/BootControlFixture.swift desktop/Tests/BootRecoveryActivationFixture.swift desktop/Tests/BootRecoveryWorkerFixture.swift desktop/Tests/BootRecoveryWorkerTests.swift -o build/desktop/BootRecoveryWorkerTests
build/desktop/BootRecoveryWorkerTests
