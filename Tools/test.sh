#!/bin/bash
# Hardware-free regression suite. Works with Command Line Tools; no XCTest required.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/regression
swiftc -swift-version 5 -g -o .build/regression/BudsBarTests \
  Sources/BudsBar/BudsDeviceProtocol.swift Sources/BudsBar/Protocol.swift \
  Sources/BudsBar/PendingNoiseCommand.swift Sources/BudsBar/Buds.swift \
  Sources/BudsBar/MockBudsDevice.swift Sources/BudsBar/BudsManager.swift \
  Tests/BudsBarTests/main.swift
.build/regression/BudsBarTests

python3 Tests/InstallerTests/test_install.py
