#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/driverkit build/desktop
python3 driverkit/bind_firmware.py
clang++ -std=c++17 -Wall -Wextra -Werror -Iinclude -Ibuild/driverkit/firmware -fsanitize=address,undefined -fno-omit-frame-pointer tests/driver_boot_recovery_ipc_test.cpp -o build/driverkit/driver-boot-recovery-ipc-test
build/driverkit/driver-boot-recovery-ipc-test
xcrun swiftc -swift-version 5 -O -parse-as-library -D ARCHER_BOOT_RECOVERY_TESTING -module-cache-path build/desktop/test-cache desktop/ArcherControl/BootSessionStore.swift desktop/ArcherControl/BootIPC.swift desktop/ArcherControl/BootMetadataConnection.swift desktop/ArcherControl/BootObservationIPC.swift desktop/ArcherControl/BootBoundaryIPC.swift desktop/ArcherControl/BootRecoveryIPC.swift desktop/Tests/BootRecoveryIPCTests.swift -o build/desktop/BootRecoveryIPCTests
build/desktop/BootRecoveryIPCTests
