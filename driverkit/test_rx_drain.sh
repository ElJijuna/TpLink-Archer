#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/driverkit
python3 driverkit/bind_firmware.py
clang++ -std=c++17 -Wall -Wextra -Werror -Iinclude -Ibuild/driverkit/firmware -fsanitize=address,undefined -fno-omit-frame-pointer tests/driver_boot_rx_drain_test.cpp -o build/driverkit/driver-boot-rx-drain-test
./build/driverkit/driver-boot-rx-drain-test
