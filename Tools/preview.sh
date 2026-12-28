#!/bin/bash
# Standalone UI review using simulated data. Does not launch the live controller.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ui-review
swiftc -swift-version 5 -o .build/ui-review/PanelPreview \
  Sources/BudsBar/BudsDeviceProtocol.swift Sources/BudsBar/Protocol.swift \
  Sources/BudsBar/PendingNoiseCommand.swift Sources/BudsBar/Buds.swift \
  Sources/BudsBar/MockBudsDevice.swift Sources/BudsBar/BudsManager.swift \
  Sources/BudsBar/PanelView.swift Tools/preview.swift
.build/ui-review/PanelPreview "$@"
