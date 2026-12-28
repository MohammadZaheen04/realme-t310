# Realme TWS Mac Controller

A macOS menu bar controller for paired realme / OPPO / OnePlus earbuds that expose the
`oppointeraction` RFCOMM service. Fork of
[aniket-2308/Realme-TWS-Mac-Controller](https://github.com/aniket-2308/Realme-TWS-Mac-Controller).

The noise-mode mapping was captured on **realme Buds T500 Pro**. Battery reply fixtures also
cover **T310** traffic. A matching brand name helps discovery; it does **not** establish that
all commands work on that model. Controls require the vendor service, and other models or
firmware may reject settings or use different mode values.

## Supported controls

- ANC, Off, and Transparency.
- Light, Medium, Strong, and Adaptive ANC (subject to device support).
- Left, right, and case battery readings; explicit charging flags and placement reports.
- Connect/disconnect, automatic reconnect, manual battery refresh, and paired-device selection.
- A local display name saved separately for each device.
- Bluetooth Settings shortcut for pairing, system renaming, and unpairing.
- Optional hiding when earbuds are unavailable. The menu bar item stays accessible by default.
- An isolated simulation mode for trying the UI without a Bluetooth connection.

A command is shown as pending until the earbuds report the requested mode. A successful
write or ACK alone does not change the displayed selection. Rejection and confirmation
timeouts are shown in the panel. External mode changes also update the panel.

The current mode is read on connection, when opening the panel, and after a mode change.
If the control channel receives no complete frame for 20 seconds despite polling, the app
closes it, clears stale readings, and retries discovery.

Its button has a solid highlight and checkmark, with the reported mode and ANC level
shown above the controls. The refresh button beside that status requests another reading.
If no usable status has arrived, the panel explicitly says it is waiting for the earbuds.

A dash means the device did not report a usable battery level. In captured traffic, zero
means unknown/asleep; missing slots preserve their latest reading within the current
connection. An explicit unknown case report clears the old case reading. Values are not
restored from a previous connection or copied from one aggregate percentage into both buds.
Charging is never inferred from packet order, and placement comes from placement reports.

**EQ, touch gestures, game mode, find-my-buds, multipoint configuration, firmware updates,
and transparency strength are not implemented.** They need device-specific captures and
verification before becoming controls. The app does not query firmware version or unpair
devices; use Bluetooth Settings to forget a device.

## Install

[![Download](https://img.shields.io/badge/Download-Realme%20TWS%20Mac%20Controller-blue?style=for-the-badge&logo=apple)](https://github.com/MohammadZaheen04/realme-t310/releases/latest/download/Realme-TWS-Mac-Controller.zip)

Or paste this into Terminal — it downloads the latest release, installs it into
`/Applications`, and launches it:

```sh
curl -fsSL https://raw.githubusercontent.com/MohammadZaheen04/realme-t310/main/install.sh | sh
```

The build is ad-hoc signed, not notarised. The script validates the downloaded bundle and signature before replacing an existing install,
and restores the previous app if replacement or launch fails. It clears the quarantine flag for you;
if you download the zip by hand instead, macOS will refuse to open it until you run:

```sh
xattr -dr com.apple.quarantine "/Applications/Realme TWS Mac Controller.app"
```

The download needs no toolchain — the [build requirements](#build-and-run) below apply to building
from source.

## Build and run

Requires macOS 26+ and Swift 6.2+. Some Command Line Tools installations lack the SwiftUI
macro plugin; the package can locate it in an installed `/Applications/Xcode*.app` when needed.
The current Command Line Tools on the development Mac compile the app without Xcode.

```sh
bash build.sh              # release; pass debug for a debug build
open "Realme TWS Mac Controller.app"
```

The script creates and ad-hoc signs the app in the project directory. It does not replace
a copy already installed in `/Applications`. The bundle identifier stays fixed to preserve
Bluetooth permission across rebuilds, although macOS may ask again after re-signing.

Earbuds must already be paired with macOS. Open the case or wear the buds, then choose
**Connect**. The device menu offers **Switch Device** and **Refresh Paired Devices**.
A selected device is remembered; selecting it does not disconnect another device's audio.
**Rename in This App** changes only this controller's display name.

Environment variables:

| Variable | Effect |
|---|---|
| `BUDSBAR_TRACE=1` | Log received/sent protocol frames. |
| `BUDSBAR_TEST=1` | Opt into a live mode cycle. Changes ANC strengths, Transparency, then Off. |
| `BUDSBAR_ADDRESS=aa-bb-…` | Force a device address at discovery/startup. |
| `BUDSBAR_MOCK=1` | Start with sample data; no live Bluetooth monitoring. |

Simulation can also be selected in the device menu. Switching to it stops live polling,
notifications, and the control channel without intentionally disconnecting the audio link.
Switching back resumes live monitoring. An already-started OS connection request cannot be
cancelled, but its late completion is ignored after switching sessions.

## Verification

Run the hardware-free regression suite with Command Line Tools and Python 3; XCTest is not required:

```sh
bash Tools/test.sh
```

The suite covers captured traffic, every split point in a frame, coalesced frames, corrupt
headers, invalid/truncated reports, all noise-mode encoders, explicit charging flags,
missing battery slots, unknown case readings, immediate state notifications, ACK matching,
rejection, disconnected controls, mock connection transitions, local mock naming, and
simulation isolation, channel response timeouts, and write-completion isolation. Installer
checks use temporary directories and simulated download/validation commands to exercise
replacement and rollback failures. The suite does not page or command physical earbuds.

Preview the actual SwiftUI panel using sample data:

```sh
bash Tools/preview.sh
bash Tools/preview.sh --snapshots  # .build/ui-review/*.png
```

The preview renders the connected panel in light/dark appearances and the disconnected
state. Its menu actions are functional; keep simulation selected for a hardware-free review.

For physical validation, launch the built app and check:

1. Connection, disconnection, case closing/reopening, and reconnect.
2. Each noise mode and ANC strength; compare the audible result and realme Link.
3. A phone-side mode change appearing in this app.
4. Battery and charging with either bud docked, both docked, and the case asleep.
5. Switching between two paired supported devices without carrying old state across.
6. A busy control channel, unavailable device, or unsupported setting producing useful feedback.

`BUDSBAR_TEST=1` is an optional live test, not an automated pass/fail suite. It waits for
pending commands to finish or time out before advancing, logs reports, and ends at Off.
It cannot establish that a protocol mapping is correct for an untested model by itself.

## Protocol notes

Control service UUID: `0000079A-D102-11E1-9B23-00025B00A5A5` (`oppointeraction`).
The RFCOMM channel is resolved from SDP; it is not hardcoded.

```text
aa <len> 00 00 <category> <subcommand> <sequence> <payload length: u16le> <payload…>
```

`len` counts bytes after itself, so the total is `len + 2`. There is no trailing checksum.
An ACK echoes the sequence and sets the high bit on the subcommand. Its first payload
byte is the status (`00` accepted; a nonzero value is rejection).

| Command | Category / subcommand | Payload |
|---|---|---|
| Hello | `00 01` | empty |
| Battery query | `06 01` | empty |
| Noise mode query | `0c 01` | `01 01` |
| Set noise control | `04 04` | `01 01 <mode>` |

Captured noise values:

| Byte | Mode |
|---|---|
| `01` | Off |
| `02` | Transparency |
| `04` | ANC Light / Mild |
| `08` | ANC Strong / Max |
| `10` | ANC Medium / Moderate |
| `20` | ANC Adaptive / Smart |

ANC strength is the mode byte, not a separate setting. These values differ from some
published OnePlus mappings. Adaptive's effective-level echo (`03` block with count `4`
but one pair) is ignored so it does not overwrite the selected Adaptive mode.

Unsolicited `04 02` status payloads are `<type> <count> <id> <value> …`:

| Type | Interpretation |
|---|---|
| `01` | Battery slots: 1 left, 2 right, 3 case; low 7 bits percentage, high bit charging. |
| `02` | Placement: 1 left, 2 right; `00` in case, `03` in use. Unknown values ignored. |
| `03` | Noise mode: one pair, ID `01`, value from the table above. |

Read-only mode queries use OPOv1 command `0x010c` (wire bytes `0c 01`); replies use
`0c 81` and payload `00 01 01 <mode>`, optionally followed by a zero high byte.
Two-byte noise notifications are accepted with the same zero high byte. Rejected replies,
hold-cycle settings, effective Adaptive levels, and unknown masks do not change selection.
This read format is documented in [QuickBuds' protocol research](https://github.com/MageshwarSV/QuickBuds/blob/main/docs/PROTOCOL.md#5-anc-noise-control);
it still needs physical validation on each target model.

Captured battery-query replies use opcode `06 81` and payload
`00 <count> <id> <value> …`. Incomplete lists, rejected replies, unknown slots, and
percentages above 100 are ignored. Absent slots are distinct from explicit unknown values.

## Capturing additional features

Before implementing a new command, capture that exact feature on the target model:

1. Enable Android's Bluetooth HCI snoop log in Developer Options.
2. Connect the buds in realme Link and perform one action at a time, recording timestamps.
3. Export the log (for example through `adb bugreport`) and inspect RFCOMM traffic in Wireshark.
4. Match requests, ACKs, and subsequent status reports; verify both enabling and disabling.
5. Add packet fixtures and model-specific support before exposing a new UI control.

`Tools/sniff.swift` is a separate read-only RFCOMM logger. On multipoint devices it can
observe notifications while the phone changes settings; it does not intercept the phone's
outgoing connection. Quit this controller before using it. Resolve the correct service
channel for your model rather than assuming it is always 15.

Never send speculative commands to the `BESOTA` firmware-update service. The supplied
sniffer refuses channel 13, which is that service on the originally tested hardware.

## Source layout

```text
Sources/BudsBar/
  App.swift                 Menu bar item and popover lifecycle
  BudsDeviceProtocol.swift  Shared device interface and state models
  Buds.swift                Live transport, discovery, and reported state
  Protocol.swift            Frame codec and captured-traffic self-check
  PendingNoiseCommand.swift Command confirmation / rejection matching
  BudsManager.swift         Live/simulation selection and state forwarding
  MockBudsDevice.swift      Simulated controls
  PanelView.swift           SwiftUI panel
Tests/BudsBarTests/main.swift Hardware-free regression runner
Tools/test.sh               Compile and run regressions
Tools/preview.swift         Standalone UI review
Tools/sniff.swift           Read-only protocol logger
```

## Credits and license

Protocol research: [Cracking OPOv1](https://aasheesh.vercel.app/blog/oneplus-buds) and
[AasheeshLikePanner/cracked-oneplus-buds](https://github.com/AasheeshLikePanner/cracked-oneplus-buds).
The realme notification mapping was captured separately against the T500 Pro.

MIT — see [LICENSE](LICENSE). Not affiliated with realme, OPPO, OnePlus, or BBK Electronics.
