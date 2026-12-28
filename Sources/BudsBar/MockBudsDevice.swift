import Foundation
import Observation

/// Mock device implementation conforming to `BudsDeviceProtocol` for testing the verified
/// features with simulated data.
@Observable
public final class MockBudsDevice: BudsDeviceProtocol {

    // MARK: - Published State

    public var name: String = "realme Buds Air 6 Pro"
    public var isPaired: Bool = true
    public var isConnected: Bool = true
    public var isAvailable: Bool = true
    public var isControlChannelOpen: Bool = true
    public var isBusy: Bool = false
    public var isChangingNoiseMode: Bool { false }
    public var lastError: String?

    public var battery: BatteryState = BatteryState(
        left: 85,
        right: 90,
        enclosure: 65,
        isLeftCharging: false,
        isRightCharging: false,
        isEnclosureCharging: true
    )

    public var placement: PlacementState = PlacementState(
        left: .inUse,
        right: .inUse
    )

    public var mode: NoiseMode? = .noiseCancellation
    public var ancLevel: ANCLevel? = .medium

    public var deviceInfo: DeviceInfoState = DeviceInfoState(
        modelName: "realme Buds Air 6 Pro",
        bluetoothAddress: "00:00:00:00:00:00",
        firmwareVersion: "v1.1.0.48"
    )

    public var availableDevices: [DeviceEntry] {
        [
            DeviceEntry(
                name: self.name,
                address: deviceInfo.bluetoothAddress,
                isConnected: isConnected
            )
        ]
    }

    public var onStateChange: (() -> Void)?

    // MARK: - Persistence Keys

    private enum Keys {
        static let name = "mock_deviceName"
        static let mode = "mock_noiseMode"
        static let ancLevel = "mock_ancLevel"
        static let isConnected = "mock_isConnected"
    }

    // MARK: - Init & Persistence

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadPersistedSettings()
        isControlChannelOpen = isConnected
    }

    private func loadPersistedSettings() {

        if let savedName = defaults.string(forKey: Keys.name), !savedName.isEmpty {
            self.name = savedName
        }
        if let savedModeRaw = defaults.string(forKey: Keys.mode),
           let savedMode = NoiseMode(rawValue: savedModeRaw) {
            self.mode = savedMode
        }
        if let savedLevelRaw = defaults.string(forKey: Keys.ancLevel),
           let savedLevel = ANCLevel(rawValue: savedLevelRaw) {
            self.ancLevel = savedLevel
        }
        if defaults.object(forKey: Keys.isConnected) != nil {
            self.isConnected = defaults.bool(forKey: Keys.isConnected)
        }
    }

    // MARK: - Actions

    public func connect() {
        guard !isBusy else { return }
        isBusy = true
        lastError = nil
        onStateChange?()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.isConnected = true
            self.isControlChannelOpen = true
            self.isBusy = false
            self.defaults.set(true, forKey: Keys.isConnected)
            self.onStateChange?()
        }
    }

    public func disconnect() {
        guard !isBusy else { return }
        isBusy = true
        onStateChange?()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.isConnected = false
            self.isControlChannelOpen = false
            self.isBusy = false
            self.defaults.set(false, forKey: Keys.isConnected)
            self.onStateChange?()
        }
    }

    public func rename(to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        self.name = trimmed
        defaults.set(trimmed, forKey: Keys.name)
        onStateChange?()
    }

    public func selectDevice(address: String) {
        // Mock device selection
        onStateChange?()
    }

    public func scanForDevices() {
        // Mock scan
        onStateChange?()
    }

    public func set(mode: NoiseMode) {
        guard isConnected, isControlChannelOpen, !isBusy else { return }
        self.mode = mode
        if mode == .noiseCancellation && self.ancLevel == nil {
            self.ancLevel = .medium
        }
        defaults.set(mode.rawValue, forKey: Keys.mode)
        onStateChange?()
    }

    public func set(ancLevel: ANCLevel) {
        guard isConnected, isControlChannelOpen, !isBusy else { return }
        self.mode = .noiseCancellation
        self.ancLevel = ancLevel
        defaults.set(NoiseMode.noiseCancellation.rawValue, forKey: Keys.mode)
        defaults.set(ancLevel.rawValue, forKey: Keys.ancLevel)
        onStateChange?()
    }

    public func refreshConnectionState() {
        onStateChange?()
    }

    public func queryBattery() {
        // Mock query preserves battery values
    }

    public func queryNoiseMode() {
        onStateChange?()
    }
}
