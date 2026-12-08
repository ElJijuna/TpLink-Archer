#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/desktop
xcrun swiftc -swift-version 5 -O -parse-as-library -D ARCHER_BOOT_RECOVERY_TESTING -module-cache-path build/desktop/test-cache desktop/ArcherControl/BootSessionStore.swift desktop/Tests/BootRecoveryTransactionTests.swift -o build/desktop/BootRecoveryTransactionTests
build/desktop/BootRecoveryTransactionTests
xcrun swiftc -swift-version 5 -O -parse-as-library -module-cache-path build/desktop/test-cache desktop/ArcherControl/BootSessionStore.swift desktop/Tests/BootRecoveryProductionTests.swift -o build/desktop/BootRecoveryProductionTests
build/desktop/BootRecoveryProductionTests
cat > build/desktop/RecoveryIssuerMustNotCompile.swift <<'SWIFT'
import Foundation
func mustNotExist(_ store:BootSessionStore,_ binding:BootDeviceBinding) throws {
    _ = try store._testAuthorizeRecovery(binding:binding,nonce:Data(repeating:1,count:16))
}
SWIFT
if xcrun swiftc -swift-version 5 -typecheck -module-cache-path build/desktop/test-cache desktop/ArcherControl/BootSessionStore.swift build/desktop/RecoveryIssuerMustNotCompile.swift > build/desktop/recovery-production-compiler.log 2>&1; then
  echo 'ERROR: test issuer leaked into production build' >&2
  exit 1
fi
rg -q "has no member '_testAuthorizeRecovery'" build/desktop/recovery-production-compiler.log
echo 'Production compiler: test authorization factory unavailable'
