import Foundation
import IOBluetooth
import Observation

/// Live state of the earbuds plus the Bluetooth plumbing that produces it.
///
/// Two independent links are involved:
///   - the baseband connection (`openConnection`/`closeConnection`), which is what the
///     power toggle in the UI drives, and
///   - the vendor RFCOMM control channel (`oppointeraction`), which carries noise-control
///     and per-bud battery. The latter only exists while the former is up.
@Observable
final class Buds: NSObject, IOBluetoothRFCOMMChannelDelegate, BudsDeviceProtocol {

    /// Raw protocol logging, off unless asked for — the buds push status every few seconds.
    static let isTracing = ProcessInfo.processInfo.environment["BUDSBAR_TRACE"] != nil

    /// SDP service UUID for OPPO/realme's `oppointeraction` control service.
    /// realme is an OPPO sub-brand and shares the protocol.
    private static let controlServiceUUID: [UInt8] = [
        0x00, 0x00, 0x07, 0x9a, 0xd1, 0x02, 0x11, 0xe1,
        0x9b, 0x23, 0x00, 0x02, 0x5b, 0x00, 0xa5, 0xa5,
    ]

    // MARK: - Published state

    static let fallbackName = "Earbuds"

    var name: String = Buds.fallbackName
    /// Guards the one-shot background lookup in `syncName`; cleared on a new link.
    private var hasReadDisplayName = false
    var isConnected = false
    /// True once the vendor control channel is open — noise control needs it.
    var isControlChannelOpen = false
    var battery = BatteryState()
    var placement = PlacementState()
    var mode: NoiseMode?
    /// Last reported ANC strength; nil until the first ANC report.
    var ancLevel: ANCLevel?
    var deviceInfo: DeviceInfoState = DeviceInfoState()
    /// Set while a connect/disconnect is in flight so the toggle can't be double-fired.
    var isBusy = false
    var isChangingNoiseMode: Bool { pendingNoiseCommand != nil }
    private(set) var pendingNoiseCommand: PendingNoiseCommand?
    private var commandTimeout: DispatchWorkItem?
    private var sessionID = UUID()
    private var channelAttemptID = UUID()
    private var isRunning = false
    private var connectObserver: IOBluetoothUserNotification?
    private var selectedAddress: String? = UserDefaults.standard.string(forKey: "selectedBudsAddress")

    var lastError: String?

    /// Set when the power toggle was used to switch the buds off.
    ///
    /// Sticky, and it outranks every other signal — including frames still arriving on the
    /// control channel. A worn earbud re-pages the Mac within a second of `closeConnection`
    /// and macOS brings the audio link straight back up, so anything that reads the link as
    /// evidence of intent ends up undoing the switch-off the user just asked for. Off means
    /// off until the toggle is used again; only `connect()` clears this.
    private(set) var isSwitchedOff = false

    /// Set when a connect the *user* asked for failed, so the item stays on screen with the
    /// error on it. Deliberately not `isSwitchedOff`: that flag also stops the auto-connect
    /// poll, and the user asked for on — the buds are routinely slow to accept the first page
    /// after being dropped, so the retry is exactly what recovers it.
    private var didFailUserConnect = false

    /// Whether the menu bar item should exist at all.
    ///
    /// Classic Bluetooth has no way to ask whether a device is nearby short of paging it,
    /// and paging *is* connecting — `remoteNameRequest` answers from cache, so it cannot
    /// tell a closed case from an open one. So availability is inferred rather than probed:
    /// either the buds are connected, or they were switched off deliberately and the user
    /// needs the toggle to switch them back on. Buds sitting in a shut case are neither, and
    /// the item disappears.
    ///
    /// Busy counts too — but only when the attempt is the user's. Flipping the toggle back
    /// on clears `isSwitchedOff` before the link exists, and without the busy term the item
    /// would vanish the moment it was flipped. The background retry must NOT get the same
    /// courtesy: against a shut case openConnection() blocks for the full page timeout, so
    /// counting auto attempts kept resurfacing the red icon for ~10s of every 20.
    /// With nothing paired the item stays put regardless, so the panel can say why instead
    /// of the app being invisible and looking broken.
    var isAvailable: Bool {
        !isPaired || isConnected || isSwitchedOff || didFailUserConnect
            || (isBusy && !isAutoConnecting)
    }

    /// True while the in-flight connect attempt came from the poll rather than the user.
    private var isAutoConnecting = false

    /// False when no paired device speaks the control protocol — nothing to drive.
    var isPaired: Bool { device != nil }

    /// Called whenever `isAvailable` or `isConnected` may have moved, so the status item can
    /// insert, remove, or recolour itself. A plain callback rather than observation: the
    /// owner is AppKit, not a SwiftUI view.
    var onStateChange: (() -> Void)?



    // MARK: - Private

    private var device: IOBluetoothDevice?
    private var channel: IOBluetoothRFCOMMChannel?
    private var rxBuffer: [UInt8] = []
    private var disconnectObserver: IOBluetoothUserNotification?
    /// True while `openControlChannel` has work in flight. See the note there.
    private var isOpening = false
    private var awaitingSDP = false
    private var sdpQueries: [UUID: SDPQueryDelegate] = [:]
    private var controlRetry = ControlChannelRetry()
    private var channelHealth = ControlChannelHealth()
    private var nextWriteID: UInt = 0
    private var pendingWrites: [UInt: PendingBluetoothWrite] = [:]

    /// Until when the link is taken as up on the strength of a positive event, whatever the
    /// `isConnected()` query says. The query lags several seconds behind an openConnection
    /// that has already returned success — the trace showed it still false through three
    /// deviceDidConnect callbacks — and the refresh that trusted it hid the menu bar item in
    /// the gap. Real evidence of a drop (deviceDidDisconnect) cancels the assertion early.
    private var linkAssertedUntil = Date.distantPast

    /// Covers the observed lag with slack; a wrong assertion self-corrects at the next poll.
    private static let linkAssertionGrace: TimeInterval = 10

    /// When a frame last arrived from the buds.
    ///
    /// This is the one unambiguous signal the app has. `isConnected()` under-reports, and
    /// `deviceDidDisconnect` fires on drops the data stream then carries on straight through
    /// — the trace showed battery and mode reports still landing while both the link and the
    /// channel were believed down. Bytes cannot arrive from earbuds that are not there.
    private var lastFrameAt = Date.distantPast

    /// How long the last frame counts for. The buds push status every few seconds unprompted,
    /// so a gap this long means they have genuinely gone rather than merely fallen quiet.
    private static let frameFreshness: TimeInterval = 8

    /// True while frames are arriving often enough to prove the buds are present.
    private var isStreamLive: Bool { Date().timeIntervalSince(lastFrameAt) < Self.frameFreshness }

    private func assertLinkUp() {
        isConnected = true
        didFailUserConnect = false
        linkAssertedUntil = Date().addingTimeInterval(Self.linkAssertionGrace)
    }
    private var pollTimer: Timer?
    private var ticks = 0

    init(forTesting: Bool = false) {
        super.init()
        guard !forTesting else { return }
        start()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        controlRetry = ControlChannelRetry()
        sessionID = UUID()
        hasReadDisplayName = false
        battery = BatteryState()
        placement = PlacementState()
        mode = nil
        ancLevel = nil
        name = Self.fallbackName
        device = nil
        deviceInfo = DeviceInfoState()
        if let initial = preferredDevice() {
            device = initial
            deviceInfo.bluetoothAddress = initial.addressString ?? ""
            deviceInfo.modelName = initial.nameOrAddress ?? Self.fallbackName
        }
        syncName()

        // Fires for *any* device connecting; we filter to ours or auto-switch to supported.
        connectObserver = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(deviceDidConnect(_:device:)))

        refreshConnectionState()

        // Two jobs at two rates. Re-reading the link is a local query, so it runs often and
        // keeps `isConnected` honest no matter which notification was missed. Actually
        // reaching for the buds pages the radio, so that only happens every tenth tick.
        pollTimer = Timer.scheduledTimer(
            withTimeInterval: Self.pollInterval, repeats: true
        ) { [weak self] _ in
            guard let self else { return }
            self.refreshConnectionState()
            self.ticks += 1
            if self.isControlChannelOpen && self.ticks % 3 == 0 {
                self.queryBattery()
                if self.mode == nil { self.queryNoiseMode() }
            }
            if self.ticks % Self.ticksPerConnectAttempt == 0 { self.attemptAutoConnect() }
        }
        pollTimer?.tolerance = Self.pollInterval / 2   // no deadline worth a forced wakeup
        attemptAutoConnect()
    }

    /// How often the link state is re-read. `isConnected()` is a local lookup, not a radio
    /// round trip, so this can be brisk — it sets how fast the menu bar item reacts to a
    /// case being shut.
    private static let pollInterval: TimeInterval = 2

    /// Connect attempts are the expensive part — a shut case answers with a page timeout —
    /// so they run every tenth poll, i.e. every 20s.
    /// ponytail: fixed interval, not a backoff. Tune these two before adding one.
    private static let ticksPerConnectAttempt = 10

    private func attemptAutoConnect() {
        guard isRunning, !isBusy, !isSwitchedOff else { return }
        if let bestDevice = preferredDevice(), bestDevice.addressString != device?.addressString,
           device == nil || !isConnected {
            switchDevice(to: bestDevice)
        }
        guard !isConnected else { return }
        connect(auto: true)
    }

    private func preferredDevice() -> IOBluetoothDevice? {
        if ProcessInfo.processInfo.environment["BUDSBAR_ADDRESS"] != nil { return Self.discoverDevice() }
        if let selectedAddress,
           let selected = Self.pairedCandidateDevices().first(where: { $0.addressString == selectedAddress }) {
            return selected
        }
        return Self.discoverDevice()
    }

    /// Checks if a device is a candidate earbud based on SDP services or vendor name heuristics.
    static func isCandidateDevice(_ device: IOBluetoothDevice) -> Bool {
        let uuid = IOBluetoothSDPUUID(bytes: controlServiceUUID, length: 16)
        if device.getServiceRecord(for: uuid) != nil {
            return true
        }
        if let services = device.services as? [IOBluetoothSDPServiceRecord] {
            for service in services {
                if let sName = service.getServiceName(), sName.localizedCaseInsensitiveContains("oppointeraction") {
                    return true
                }
            }
        }
        let name = (device.nameOrAddress ?? "").lowercased()
        let keywords = ["realme", "oppo", "oneplus", "enco"]
        return keywords.contains { name.contains($0) }
    }

    /// All paired candidate devices on this Mac.
    static func pairedCandidateDevices() -> [IOBluetoothDevice] {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            return []
        }
        let uuid = IOBluetoothSDPUUID(bytes: controlServiceUUID, length: 16)
        return paired.filter { dev in
            dev.getServiceRecord(for: uuid) != nil || isCandidateDevice(dev)
        }
    }

    /// Picks the best paired device, prioritizing active/connected earbuds.
    ///
    /// Matching on the service rather than on a hardcoded address means any earbuds
    /// speaking this protocol work, and no one's Bluetooth address ends up in the source.
    /// `BUDSBAR_ADDRESS` forces a specific one when several are paired.
    private static func discoverDevice() -> IOBluetoothDevice? {
        if let forced = ProcessInfo.processInfo.environment["BUDSBAR_ADDRESS"] {
            return IOBluetoothDevice(addressString: forced)
        }
        let candidates = pairedCandidateDevices()
        if candidates.isEmpty { return nil }

        let uuid = IOBluetoothSDPUUID(bytes: controlServiceUUID, length: 16)

        // 1. Prefer currently connected devices with the control SDP record
        if let connWithSDP = candidates.first(where: { $0.isConnected() && $0.getServiceRecord(for: uuid) != nil }) {
            return connWithSDP
        }

        // 2. Any currently connected candidate device
        if let connCandidate = candidates.first(where: { $0.isConnected() }) {
            return connCandidate
        }

        // 3. Paired device with cached SDP record
        if let withSDP = candidates.first(where: { $0.getServiceRecord(for: uuid) != nil }) {
            return withSDP
        }

        // 4. Fallback to first candidate device
        return candidates.first
    }

    /// Called at app termination. Releasing the RFCOMM channel matters: macOS grants one
    /// per device, and a channel left to the OS reaper can refuse the next launch its open.
    func shutdown() {
        isRunning = false
        controlRetry = ControlChannelRetry()
        sessionID = UUID()
        isBusy = false
        isAutoConnecting = false
        connectObserver?.unregister()
        connectObserver = nil
        lastFrameAt = .distantPast
        linkAssertedUntil = .distantPast
        isConnected = false
        pollTimer?.invalidate()
        pollTimer = nil
        testTimer?.invalidate()
        testTimer = nil
        disconnectObserver?.unregister()
        disconnectObserver = nil
        closeControlChannel()
    }

    func connect() {
        connect(auto: false)
    }

    func connect(auto: Bool) {
        guard isRunning, !isBusy, let device else { return }
        let session = sessionID
        isAutoConnecting = auto
        // Intent is cleared straight away — the user asked for on, so the auto-connect poll
        // must be free to keep retrying. What holds the menu bar item in place across the
        // attempt is `isBusy` being part of `isAvailable`, not this flag.
        isSwitchedOff = false
        isBusy = true
        // Background retries neither surface errors nor erase one the user is reading.
        if !auto {
            controlRetry = ControlChannelRetry()
            lastError = nil
        }
        onStateChange?()
        // openConnection blocks until the baseband link is up or times out.
        DispatchQueue.global(qos: .userInitiated).async {
            let result = device.isConnected() ? kIOReturnSuccess
                : device.openConnection(nil, withPageTimeout: 0, authenticationRequired: true)
            DispatchQueue.main.async {
                guard self.isRunning, self.sessionID == session else { return }
                self.isBusy = false
                self.isAutoConnecting = false
                if result == kIOReturnSuccess { self.assertLinkUp() }
                // A failed background attempt is the normal state of a shut case, not an
                // error to display when the item next appears. A failed USER attempt is
                // different: with `isSwitchedOff` already cleared and `isBusy` ending here,
                // every availability term would be false and the item would vanish out from
                // under the toggle the user just flipped. `didFailUserConnect` keeps the item
                // and shows the error while leaving the poll free to retry — parking it in
                // `isSwitchedOff` instead also switched the retry off, so one slow page left
                // the app stuck disconnected until the toggle was used again.
                if result != kIOReturnSuccess, !auto {
                    self.lastError = Self.describe(result)
                    self.didFailUserConnect = true
                }
                // Refresh on both outcomes: a failed attempt still ends `isBusy`, and the
                // status item has to be told, or it sits stale until the next poll.
                self.refreshConnectionState()
            }
        }
    }

    func disconnect() {
        guard !isBusy, let device else { return }
        let session = sessionID
        lastError = nil
        // The user asked for down — an earlier up-assertion must not outvote them while
        // closeConnection completes.
        linkAssertedUntil = .distantPast
        // Keeps the menu bar item present so the toggle can be switched back on, and stops
        // the auto-connect poll from undoing this a few seconds later.
        isSwitchedOff = true
        // Whatever arrived before this moment no longer counts as evidence of a live link.
        lastFrameAt = .distantPast
        didFailUserConnect = false
        isBusy = true
        onStateChange?()
        closeControlChannel()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = device.closeConnection()
            DispatchQueue.main.async {
                guard self.isRunning, self.sessionID == session else { return }
                self.isBusy = false
                if result != kIOReturnSuccess { self.lastError = Self.describe(result) }
                self.refreshConnectionState()
            }
        }
    }

    // MARK: - Connection tracking

    /// The one place the disconnect observer is written. Both `deviceDidConnect` and
    /// `refreshConnectionState` need to register it, and assigning over a live registration
    /// leaks it still armed — a later disconnect then fires every orphaned observer too.
    private func armDisconnectObserver(for device: IOBluetoothDevice) {
        disconnectObserver?.unregister()
        disconnectObserver = device.register(
            forDisconnectNotification: self,
            selector: #selector(deviceDidDisconnect(_:device:)))
    }

    @objc private func deviceDidConnect(_ notification: IOBluetoothUserNotification, device connected: IOBluetoothDevice) {
        DispatchQueue.main.async {
            guard self.isRunning, !self.isSwitchedOff, self.connectObserver === notification else { return }
            if connected.addressString == self.device?.addressString {
                self.armDisconnectObserver(for: connected)
                self.assertLinkUp()
                self.hasReadDisplayName = false
                self.refreshConnectionState()
            } else if !self.isBusy, !self.isConnected, self.selectedAddress == nil,
                      ProcessInfo.processInfo.environment["BUDSBAR_ADDRESS"] == nil,
                      Self.isCandidateDevice(connected) {
                self.switchDevice(to: connected)
            }
        }
    }

    @objc private func deviceDidDisconnect(_ notification: IOBluetoothUserNotification, device disconnected: IOBluetoothDevice) {
        DispatchQueue.main.async {
            guard self.isRunning, disconnected.addressString == self.device?.addressString,
                  self.disconnectObserver === notification else { return }
            self.disconnectObserver = nil
            self.controlRetry = ControlChannelRetry()
            self.linkAssertedUntil = .distantPast
            self.lastFrameAt = .distantPast
            self.closeControlChannel()
            self.refreshConnectionState()
        }
    }

    /// Dynamically switches active device tracking to a new Bluetooth device.
    func switchDevice(to newDevice: IOBluetoothDevice) {
        if device?.addressString == newDevice.addressString && isControlChannelOpen {
            return
        }
        controlRetry = ControlChannelRetry()
        sessionID = UUID()
        isBusy = false
        isAutoConnecting = false
        lastFrameAt = .distantPast
        linkAssertedUntil = .distantPast
        isConnected = false
        lastError = nil
        battery = BatteryState()
        placement = PlacementState()
        mode = nil
        ancLevel = nil
        disconnectObserver?.unregister()
        disconnectObserver = nil
        closeControlChannel()

        device = newDevice
        hasReadDisplayName = false
        name = newDevice.nameOrAddress ?? Self.fallbackName
        deviceInfo.bluetoothAddress = newDevice.addressString ?? ""
        deviceInfo.modelName = name
        armDisconnectObserver(for: newDevice)

        isSwitchedOff = false
        didFailUserConnect = false
        syncName()

        if newDevice.isConnected() {
            assertLinkUp()
            openControlChannel()
        }
        refreshConnectionState()
        onStateChange?()
    }

    var availableDevices: [DeviceEntry] {
        Self.pairedCandidateDevices().map { dev in
            DeviceEntry(
                name: dev.nameOrAddress ?? "Earbuds",
                address: dev.addressString ?? "",
                isConnected: dev.isConnected()
            )
        }
    }

    func selectDevice(address: String) {
        guard !isBusy else { return }
        if let target = Self.pairedCandidateDevices().first(where: { $0.addressString == address }) {
            selectedAddress = address
            UserDefaults.standard.set(address, forKey: "selectedBudsAddress")
            switchDevice(to: target)
        }
    }

    func scanForDevices() {
        guard !isBusy else { return }
        if let best = preferredDevice() {
            switchDevice(to: best)
        } else {
            clearSelectedDevice()
        }
    }

    func clearSelectedDevice() {
        controlRetry = ControlChannelRetry()
        sessionID = UUID()
        disconnectObserver?.unregister()
        disconnectObserver = nil
        closeControlChannel()
        device = nil
        selectedAddress = nil
        UserDefaults.standard.removeObject(forKey: "selectedBudsAddress")
        isBusy = false
        isAutoConnecting = false
        isSwitchedOff = false
        didFailUserConnect = false
        isConnected = false
        lastFrameAt = .distantPast
        linkAssertedUntil = .distantPast
        hasReadDisplayName = false
        name = Self.fallbackName
        deviceInfo = DeviceInfoState()
        battery = BatteryState()
        placement = PlacementState()
        mode = nil
        ancLevel = nil
        lastError = nil
        onStateChange?()
    }

    /// Mirrors the name macOS shows in the Bluetooth settings.
    ///
    /// That is not `IOBluetoothDevice.name`, which reports the name the earbuds advertise
    /// over the air — renaming a device in Bluetooth settings does not change what the
    /// hardware calls itself, so the two drift apart (here: "Realme Buds" on screen,
    /// "realme Buds T500 Pro" over the air). Only the Bluetooth daemon holds the display
    /// name; it is in no readable preference file or IORegistry entry, and
    /// `system_profiler` is the one interface that reports it.
    ///
    /// Spawning a process is far too slow for the 2s poll that calls this, so the lookup
    /// runs once in the background and is repeated only when a new link comes up — which
    /// is also when a rename would realistically be noticed. The advertised name stands in
    /// meanwhile, and the hardcoded default only shows before either has answered.
    private func syncName() {
        if let address = device?.addressString,
           let custom = UserDefaults.standard.string(forKey: "customBudsName.\(address)") {
            name = custom
            return
        }
        if name == Self.fallbackName, let advertised = device?.name, !advertised.isEmpty {
            name = advertised
            deviceInfo.modelName = advertised
        }

        guard !hasReadDisplayName else { return }
        hasReadDisplayName = true
        guard let address = device?.addressString else { return }
        deviceInfo.bluetoothAddress = address
        DispatchQueue.global(qos: .utility).async {
            guard let displayName = Self.displayNameFromSystemProfiler(address: address)
            else { return }
            DispatchQueue.main.async {
                guard self.isRunning, self.device?.addressString == address,
                      UserDefaults.standard.string(forKey: "customBudsName.\(address)") == nil else { return }
                if self.name != displayName {
                    self.name = displayName
                    self.deviceInfo.modelName = displayName
                    self.onStateChange?()
                }
            }
        }
    }

    /// Reads the name Bluetooth settings shows. Each device is a single-pair dictionary
    /// keyed by its display name, so the key is the value we want and the address inside
    /// identifies which entry is ours.
    private static func displayNameFromSystemProfiler(address: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType", "-json"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // Drain before waiting: a full pipe buffer would deadlock the child.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = root["SPBluetoothDataType"] as? [[String: Any]]
        else { return nil }

        let wanted = address.replacingOccurrences(of: "-", with: ":").uppercased()
        for section in sections {
            // Look in both lists so the name is right even when the buds are away.
            for listKey in ["device_connected", "device_not_connected"] {
                guard let list = section[listKey] as? [[String: Any]] else { continue }
                for entry in list {
                    for (displayName, raw) in entry {
                        guard let info = raw as? [String: Any],
                              let addr = info["device_address"] as? String,
                              addr.uppercased() == wanted
                        else { continue }
                        return displayName
                    }
                }
            }
        }
        return nil
    }

    func refreshConnectionState() {
        guard isRunning else { return }
        if let device, ProcessInfo.processInfo.environment["BUDSBAR_ADDRESS"] == nil,
           !device.isPaired() {
            clearSelectedDevice()
            return
        }
        syncName()
        resetUnresponsiveControlChannel(at: Date())
        // A live stream outranks everything else. `isConnected()` under-reports badly — it
        // goes false while the headset link is plainly still up, because the audio side holds
        // its own reference to a device this process has stopped connecting to — and the
        // assertion grace only papered over that for its ten seconds. Once it lapsed the
        // toggle flipped itself off, auto-connect asserted the link up again, and the two took
        // turns forever. The remaining terms are for the window before the first frame lands.
        //
        // A switch-off beats all of it. Frames keep arriving for a while after
        // `closeConnection` — believing them would put the app straight back into the loop
        // under a new name.
        let connected = !isSwitchedOff
            && (isStreamLive
                || isControlChannelOpen
                || (device?.isConnected() ?? false)
                || Date() < linkAssertedUntil)
        if connected != isConnected {
            FileHandle.standardError.write(Data((
                "LINK connected=\(connected) stream=\(isStreamLive) "
                + "channel=\(isControlChannelOpen) "
                + "available=\(connected || isSwitchedOff)\n").utf8))
        }
        isConnected = connected
        // `isSwitchedOff` is deliberately not touched here. It is user intent, and this
        // method is a state re-read that the poll calls every 2s — clearing the flag on
        // `connected` raced the poll against closeConnection(): the tick landing before the
        // link finished dropping saw connected=true, wiped the just-set flag, and the item
        // vanished once the drop completed. Intent is written only by connect()/disconnect()
        // and by deviceDidConnect (a genuine new link means the buds are on and in use).
        defer { onStateChange?() }
        if connected {
            // The connect notification only fires for connections made while we are running,
            // so buds already connected at launch would never get a disconnect observer —
            // and shutting the case would go unnoticed, leaving the menu bar item on screen.
            if disconnectObserver == nil, let device {
                armDisconnectObserver(for: device)
            }
            openControlChannel()
        } else {
            closeControlChannel()
            battery = BatteryState()
            placement = PlacementState()
            mode = nil
            ancLevel = nil
        }
    }

    func markControlChannelResponsive(at date: Date) {
        controlRetry = ControlChannelRetry()
        channelHealth.recordResponse(at: date)
        isControlChannelOpen = true
    }

    @discardableResult
    func resetUnresponsiveControlChannel(at date: Date) -> Bool {
        guard isControlChannelOpen, channelHealth.hasTimedOut(at: date) else { return false }
        lastFrameAt = .distantPast
        linkAssertedUntil = .distantPast
        closeControlChannel()
        battery = BatteryState()
        placement = PlacementState()
        mode = nil
        ancLevel = nil
        lastError = "Earbud controls stopped responding. Reconnecting…"
        return true
    }

    // MARK: - Vendor control channel

    private func openControlChannel() {
        // `channel` is not assigned until the async work below finishes, so it cannot on its
        // own tell a second caller that an open is already under way. Without `isOpening`,
        // reopening the panel during those few seconds starts a competing SDP query and a
        // second openRFCOMMChannelAsync, which collide — and every command sent meanwhile is
        // dropped by `send`, which reads as the whole app lagging.
        guard isRunning, !isSwitchedOff, channel == nil, !isOpening,
              controlRetry.isReady(at: Date()), let device else { return }
        isOpening = true
        let attempt = UUID()
        channelAttemptID = attempt

        // Cached service records do not prove this asynchronous query has finished.
        awaitingSDP = true
        let query = SDPQueryDelegate(attempt: attempt) { [weak self] attempt, device, status in
            self?.completeSDPQuery(attempt: attempt, device: device, status: status)
        }
        sdpQueries[attempt] = query
        let result = device.performSDPQuery(query)
        guard result == kIOReturnSuccess else {
            sdpQueries.removeValue(forKey: attempt)
            failControlOpen("Service discovery failed (\(Self.describe(result))).")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.channelAttemptID == attempt,
                  !self.isControlChannelOpen else { return }
            self.failControlOpen("The earbud control channel timed out.")
        }
    }

    private func completeSDPQuery(attempt: UUID, device queriedDevice: IOBluetoothDevice?, status: IOReturn) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.sdpQueries.removeValue(forKey: attempt)
            guard self.isRunning, !self.isSwitchedOff,
                  self.channelAttemptID == attempt, self.awaitingSDP, let queriedDevice,
                  queriedDevice.addressString == self.device?.addressString else { return }
            self.awaitingSDP = false
            defer { self.isOpening = false; self.onStateChange?() }
            guard status == kIOReturnSuccess else {
                self.failControlOpen("Service discovery failed (\(Self.describe(status))).")
                return
            }
            let uuid = IOBluetoothSDPUUID(bytes: Self.controlServiceUUID, length: 16)
            guard let record = queriedDevice.getServiceRecord(for: uuid) else {
                self.failControlOpen("The earbuds did not advertise the control service.")
                return
            }
            var channelID: BluetoothRFCOMMChannelID = 0
            guard record.getRFCOMMChannelID(&channelID) == kIOReturnSuccess else {
                self.failControlOpen("The control service has no RFCOMM channel.")
                return
            }
            var opened: IOBluetoothRFCOMMChannel?
            let result = queriedDevice.openRFCOMMChannelAsync(
                &opened, withChannelID: channelID, delegate: self)
            if result == kIOReturnSuccess, let opened {
                self.channel = opened
            } else {
                self.failControlOpen("Could not open earbud controls (\(Self.describe(result))).")
            }
        }
    }

    private func failControlOpen(_ reason: String) {
        closeControlChannel()
        controlRetry.recordFailure(at: Date())
        lastError = reason + (controlRetry.consecutiveFailures >= 2
            ? " Retrying automatically. If this persists, pair the earbuds again in Bluetooth Settings."
            : " Retrying automatically.")
        onStateChange?()
    }

    private func closeControlChannel() {
        channelAttemptID = UUID()
        isOpening = false
        awaitingSDP = false
        channelHealth = ControlChannelHealth()
        let closing = channel
        channel = nil
        isControlChannelOpen = false
        closing?.setDelegate(nil)
        closing?.close()
        pendingWrites.removeAll()
        rxBuffer.removeAll()
        finishNoiseCommand()
        testTimer?.invalidate()
        testTimer = nil
    }

    // MARK: - Noise control

    func set(mode requested: NoiseMode) {
        requestNoiseMode(requested, level: requested == .noiseCancellation ? (ancLevel ?? .strong) : nil)
    }

    func set(ancLevel requested: ANCLevel) {
        requestNoiseMode(.noiseCancellation, level: requested)
    }

    private func requestNoiseMode(_ requested: NoiseMode, level: ANCLevel?) {
        guard !isChangingNoiseMode else { return }
        guard isControlChannelOpen, !isBusy else {
            lastError = "Noise control is not connected yet."
            onStateChange?()
            return
        }
        let packet = BudsProtocol.encodeSetNoiseMode(requested, level: level)
        lastError = nil
        pendingNoiseCommand = PendingNoiseCommand(sequence: packet[6], mode: requested, level: level)
        guard send(packet) else { finishNoiseCommand(); onStateChange?(); return }
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.isChangingNoiseMode else { return }
            self.finishNoiseCommand()
            self.lastError = "The earbuds did not confirm the change. Try again."
            self.onStateChange?()
        }
        commandTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeout)
        // Some firmware ACKs a change without pushing its new state. Read it back;
        // only the returned mode may update the selected segment or confirm the command.
        let attempt = channelAttemptID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.channelAttemptID == attempt,
                  self.pendingNoiseCommand?.sequence == packet[6] else { return }
            self.queryNoiseMode()
        }
        onStateChange?()
    }

    private func finishNoiseCommand() {
        commandTimeout?.cancel()
        commandTimeout = nil
        pendingNoiseCommand = nil
    }

    @discardableResult
    private func send(_ packet: [UInt8]) -> Bool {
        guard let channel, isControlChannelOpen else { return false }
        if Self.isTracing {
            FileHandle.standardError.write(Data("TX \(BudsProtocol.hex(packet))\n".utf8))
        }
        nextWriteID &+= 1
        if nextWriteID == 0 { nextWriteID = 1 }
        let writeID = nextWriteID
        let write = PendingBluetoothWrite(packet: packet,
            noiseCommandID: packet[4] == 0x04 && packet[5] == 0x04 ? pendingNoiseCommand?.id : nil)
        pendingWrites[writeID] = write
        let result = channel.writeAsync(UnsafeMutableRawPointer(mutating: write.data.bytes),
            length: UInt16(write.data.length), refcon: UnsafeMutableRawPointer(bitPattern: writeID))
        if result != kIOReturnSuccess {
            pendingWrites.removeValue(forKey: writeID)
            lastError = "write failed: \(Self.describe(result))"
            return false
        }
        return true
    }

    func rename(to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let address = device?.addressString else { return }
        self.name = trimmed
        UserDefaults.standard.set(trimmed, forKey: "customBudsName.\(address)")
        onStateChange?()
    }

    func queryBattery() {
        guard isConnected, isControlChannelOpen else { return }
        send(BudsProtocol.encodeBatteryQuery())
        onStateChange?()
    }

    func queryNoiseMode() {
        guard isConnected, isControlChannelOpen else { return }
        send(BudsProtocol.encodeNoiseModeQuery())
        onStateChange?()
    }

    // MARK: - IOBluetoothRFCOMMChannelDelegate

    func rfcommChannelOpenComplete(_ channel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        guard isRunning, !isSwitchedOff, let channel, self.channel === channel else { return }
        defer { onStateChange?() }
        guard error == kIOReturnSuccess else {
            failControlOpen("Could not open earbud controls (\(Self.describe(error))).")
            return
        }
        markControlChannelResponsive(at: Date())
        lastError = nil
        if Self.isTracing {
            FileHandle.standardError.write(Data("CHANNEL open complete\n".utf8))
        }
        if ProcessInfo.processInfo.environment["BUDSBAR_TEST"] != nil {
            // Give the handshake sent below time to land first.
            let session = sessionID
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard self.isRunning, self.sessionID == session else { return }
                self.startModeTest()
            }
        }
        for packet in BudsProtocol.handshake() {
            send(packet)
        }
        // Read initial state after the handshake; opening the panel must not require
        // changing the mode first just to discover which segment should be selected.
        let attempt = channelAttemptID
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, self.channelAttemptID == attempt else { return }
            self.queryBattery()
            self.queryNoiseMode()
        }
    }

    func rfcommChannelData(_ channel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        guard isRunning, !isSwitchedOff, let channel, self.channel === channel,
              let dataPointer, dataLength > 0 else { return }
        let chunk = Array(UnsafeBufferPointer(
            start: dataPointer.assumingMemoryBound(to: UInt8.self), count: dataLength))

        // Only data from the current channel can assert a live link.
        let attempt = channelAttemptID
        if !isControlChannelOpen {
            markControlChannelResponsive(at: Date())
            refreshConnectionState()
        }
        guard self.channel === channel, channelAttemptID == attempt else { return }

        rxBuffer.append(contentsOf: chunk)
        // Raw trace, for decoding the payloads that are still unknown. Opt-in: the buds
        // push status every few seconds, so a shipped build would spew continuously.
        if Self.isTracing {
            FileHandle.standardError.write(Data("RX \(BudsProtocol.hex(chunk))\n".utf8))
        }

        // RFCOMM delivers arbitrary chunks; frames split across callbacks.
        let frames = BudsProtocol.drainFrames(from: &rxBuffer)
        for frame in frames {
            lastFrameAt = Date()
            channelHealth.recordResponse(at: lastFrameAt)
            // Full frame trace: logs every opcode the T310 sends, not just those
            // interpret() already recognises. Essential for mapping a new device.
            if Self.isTracing {
                let line = "FRAME opcode=\(String(format: "%04x", frame.opcode)) "
                    + "seq=\(frame.sequence) "
                    + "payload=\(BudsProtocol.hex(frame.payload))\n"
                FileHandle.standardError.write(Data(line.utf8))
            }
            if frame.opcode == 0x0081 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.queryBattery()
                }
            }
            apply(frame)
        }
    }

    func rfcommChannelClosed(_ channel: IOBluetoothRFCOMMChannel!) {
        guard let channel, self.channel === channel else { return }
        lastFrameAt = .distantPast
        if isControlChannelOpen {
            closeControlChannel()
            onStateChange?()
        } else {
            failControlOpen("The earbud control channel closed while connecting.")
        }
    }

    func rfcommChannelWriteComplete(_ channel: IOBluetoothRFCOMMChannel!, refcon: UnsafeMutableRawPointer!, status error: IOReturn) {
        guard let channel, self.channel === channel, let refcon,
              let write = pendingWrites.removeValue(forKey: UInt(bitPattern: refcon)) else { return }
        guard error != kIOReturnSuccess else { return }
        if write.affects(pendingNoiseCommand) { finishNoiseCommand() }
        lastError = "Bluetooth write failed: \(Self.describe(error))"
        onStateChange?()
    }

    func apply(_ frame: BudsProtocol.Frame) {
        defer { onStateChange?() }
        if let command = pendingNoiseCommand {
            switch command.response(to: frame) {
            case .rejected:
                finishNoiseCommand()
                lastError = "The earbuds rejected this noise-control setting."
            case .confirmed:
                finishNoiseCommand()
                lastError = nil
            case .unrelated: break
            }
        }
        let isBatteryPayload = (frame.opcode == BudsProtocol.opcodeBatteryReport && frame.payload.first == 0x00) ||
            (frame.opcode == BudsProtocol.opcodeStatusReport && frame.payload.first == 0x01)
        if isBatteryPayload {
            // Only explicit flags are evidence of charging. Pair order does not identify
            // a docked earbud, and missing slots must preserve their own state.
            for (id, value) in BudsProtocol.extractBatteryPairs(from: frame.payload) {
                let charging = (value & 0x80) != 0
                switch id {
                case 1: battery.isLeftCharging = charging
                case 2: battery.isRightCharging = charging
                case 3: battery.isEnclosureCharging = charging
                default: break
                }
            }
        }
        for update in BudsProtocol.interpret(frame) {
            switch update {
            case .noiseMode(let value):
                if mode != value {
                    // Not logging `value.wire` — for ANC that is the default level's byte,
                    // not the one that arrived. The LEVEL line below carries that detail.
                    FileHandle.standardError.write(Data("MODE reported \(value.label)\n".utf8))
                }
                mode = value
            case .ancLevel(let value):
                if ancLevel != value {
                    FileHandle.standardError.write(
                        Data("LEVEL reported \(value?.label ?? "unknown (Smart)")\n".utf8))
                }
                ancLevel = value
            case .battery(let slot, let level):
                if Self.isTracing {
                    FileHandle.standardError.write(
                        Data("BATTERY \(slot) \(level.map(String.init) ?? "unknown")%\n".utf8))
                }
                // Assigned, not merged: nil here means the buds reported the slot as
                // unknown, and a slot they did not mention produces no update at all.
                switch slot {
                case .left: battery.left = level
                case .right: battery.right = level
                case .enclosure: battery.enclosure = level
                }

            case .placement(let slot, let where_):
                if slot == .left {
                    guard placement.left != where_ else { break }
                    FileHandle.standardError.write(Data("PLACEMENT left \(where_)\n".utf8))
                    placement.left = where_
                } else if slot == .right {
                    guard placement.right != where_ else { break }
                    FileHandle.standardError.write(Data("PLACEMENT right \(where_)\n".utf8))
                    placement.right = where_
                }

            }
        }
    }

    // MARK: - Mode cycle test

    /// Drives every mode and every ANC level in turn so the commands can be verified end to
    /// end against the notifications the buds send back. Runs only under BUDSBAR_TEST=1.
    private var testQueue: [(label: String, send: () -> Void)] = []
    private var testTimer: Timer?

    private func startModeTest() {
        guard isControlChannelOpen else { return }
        testQueue = ANCLevel.allCases.map { level in
            ("ANC \(level.label), value \(level.wire)", { [weak self] in self?.set(ancLevel: level) })
        } + [
            ("Transparency", { [weak self] in self?.set(mode: .transparency) }),
            ("Off", { [weak self] in self?.set(mode: .off) }),
        ]
        testTimer?.invalidate()
        testLog("cycling modes, waiting for each confirmation or timeout")
        testTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard let next = self.testQueue.first else {
                self.testLog("mode cycle complete")
                self.testTimer?.invalidate()
                self.testTimer = nil
                return
            }
            guard !self.isChangingNoiseMode else { return }
            self.testQueue.removeFirst()
            self.testLog("commanding \(next.label)")
            next.send()
        }
    }

    private func testLog(_ message: String) {
        FileHandle.standardError.write(Data("TEST \(message)\n".utf8))
    }

    // MARK: - Errors

    private static func describe(_ code: IOReturn) -> String {
        switch code {
        case kIOReturnSuccess: return "ok"
        case kIOReturnTimeout: return "timed out — buds asleep, in the case, or out of range"
        case kIOReturnNoDevice: return "device not found"
        case kIOReturnBusy: return "busy"
        case kIOReturnExclusiveAccess: return "already in use by another app"
        case kIOReturnNotOpen: return "not open"
        default: return "IOReturn \(code)"
        }
    }
}

/// Each asynchronous discovery retains its original identity even after a retry starts.
final class SDPQueryDelegate: NSObject {
    let attempt: UUID
    private let completion: (UUID, IOBluetoothDevice?, IOReturn) -> Void

    init(attempt: UUID, completion: @escaping (UUID, IOBluetoothDevice?, IOReturn) -> Void) {
        self.attempt = attempt
        self.completion = completion
    }

    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        completion(attempt, device, status)
    }
}
