#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/driverkit
clang++ -std=c++17 -Wall -Wextra -Werror -Iinclude -fsanitize=address,undefined -fno-omit-frame-pointer tests/driver_boot_recovery_test.cpp -o build/driverkit/driver-boot-recovery-test
build/driverkit/driver-boot-recovery-test
