#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/driverkit build/desktop
python3 driverkit/bind_firmware.py
clang++ -std=c++17 -Wall -Wextra -Werror -Iinclude -Ibuild/driverkit/firmware -fsanitize=address,undefined -fno-omit-frame-pointer tests/driver_boot_recovery_ipc_test.cpp -o build/driverkit/driver-boot-recovery-ipc-test
xcrun swiftc -swift-version 5 -O -parse-as-library -D ARCHER_BOOT_RECOVERY_TESTING -module-cache-path build/desktop/test-cache desktop/ArcherControl/Boot*.swift desktop/Tests/BootControlFixture.swift desktop/Tests/BootRecoveryActivationFixture.swift desktop/Tests/BootRecoveryActivationTests.swift -o build/desktop/BootRecoveryActivationTests
build/desktop/BootRecoveryActivationTests
cat > build/desktop/RecoveryPermitMustNotCompile.swift <<'SWIFT'
import Foundation
func mustNotMint(_ store:BootSessionStore,_ claim:BootRecoveryStoreClaim,_ binding:BootDeviceBinding) {
    _ = BootRecoveryConnectionPermit(store:store,claim:claim,binding:binding,nonce:Data(repeating:1,count:16),deadline:100,now:{0},verify:{0})
}
SWIFT
if xcrun swiftc -swift-version 5 -typecheck -module-cache-path build/desktop/test-cache desktop/ArcherControl/Boot*.swift build/desktop/RecoveryPermitMustNotCompile.swift > build/desktop/recovery-permit-compiler.log 2>&1; then
    echo 'ERROR: caller can construct a live recovery permit' >&2
    exit 1
fi
rg -q "initializer is inaccessible due to 'fileprivate' protection level" build/desktop/recovery-permit-compiler.log
echo 'Compiler: live permit cannot be constructed outside its connection file'
