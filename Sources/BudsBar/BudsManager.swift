import Foundation
import Observation

/// Unified manager conforming to `BudsDeviceProtocol` that acts as the single entry point
/// for device communication, providing seamless switching between real Bluetooth hardware
/// and the interactive mock implementation.
@Observable
final class BudsManager: BudsDeviceProtocol {

    static let shared = BudsManager()

    let realBuds: Buds
    let mockBuds: MockBudsDevice

    var useMockDevice: Bool {
        didSet {
            guard useMockDevice != oldValue else { return }
            if useMockDevice { realBuds.shutdown() } else { realBuds.start() }
            UserDefaults.standard.set(useMockDevice, forKey: "budsbar_use_mock_device")
            syncWithActiveDevice()
            onStateChange?()
        }
    }

    var activeDevice: any BudsDeviceProtocol {
        useMockDevice ? mockBuds : realBuds
    }

    // MARK: - Forwarded Observable State

    var name: String = ""
    var isPaired: Bool = false
    var isConnected: Bool = false
    var isAvailable: Bool = false
    var isControlChannelOpen: Bool = false
    var isBusy: Bool = false
    var isChangingNoiseMode: Bool = false
    var lastError: String?

    var battery: BatteryState = BatteryState()
    var placement: PlacementState = PlacementState()

    var mode: NoiseMode?
    var ancLevel: ANCLevel?

    var deviceInfo: DeviceInfoState = DeviceInfoState()

    var onStateChange: (() -> Void)?

    init(useMockDevice override: Bool? = nil) {
        let envForcedMock = ProcessInfo.processInfo.environment["BUDSBAR_MOCK"] != nil
        let savedMock = UserDefaults.standard.object(forKey: "budsbar_use_mock_device") as? Bool
        // Default to real hardware; make mock opt-in via setting or environment variable.
        let useMock = override ?? (envForcedMock || (savedMock ?? false))
        self.useMockDevice = useMock
        self.realBuds = Buds(forTesting: useMock)
        self.mockBuds = MockBudsDevice()

        // Hook up state callbacks from both backends
        self.realBuds.onStateChange = { [weak self] in
            guard let self, !self.useMockDevice else { return }
            self.syncWithActiveDevice()
            self.onStateChange?()
        }

        self.mockBuds.onStateChange = { [weak self] in
            guard let self, self.useMockDevice else { return }
            self.syncWithActiveDevice()
            self.onStateChange?()
        }

        syncWithActiveDevice()
    }

    func syncWithActiveDevice() {
        let dev = activeDevice
        self.name = dev.name
        self.isPaired = dev.isPaired
        self.isConnected = dev.isConnected
        self.isAvailable = dev.isAvailable
        self.isControlChannelOpen = dev.isControlChannelOpen
        self.isBusy = dev.isBusy
        self.isChangingNoiseMode = dev.isChangingNoiseMode
        self.lastError = dev.lastError

        self.battery = dev.battery
        self.placement = dev.placement

        self.mode = dev.mode
        self.ancLevel = dev.ancLevel

        self.deviceInfo = dev.deviceInfo
    }

    // MARK: - Forwarded Methods

    func connect() {
        activeDevice.connect()
        syncWithActiveDevice()
    }

    func disconnect() {
        activeDevice.disconnect()
        syncWithActiveDevice()
    }

    func rename(to newName: String) {
        activeDevice.rename(to: newName)
        syncWithActiveDevice()
    }

    var availableDevices: [DeviceEntry] {
        activeDevice.availableDevices
    }

    func selectDevice(address: String) {
        activeDevice.selectDevice(address: address)
        syncWithActiveDevice()
    }

    func scanForDevices() {
        activeDevice.scanForDevices()
        syncWithActiveDevice()
    }

    func set(mode: NoiseMode) {
        activeDevice.set(mode: mode)
        syncWithActiveDevice()
    }

    func set(ancLevel: ANCLevel) {
        activeDevice.set(ancLevel: ancLevel)
        syncWithActiveDevice()
    }

    func refreshConnectionState() {
        activeDevice.refreshConnectionState()
        syncWithActiveDevice()
    }

    func queryBattery() {
        activeDevice.queryBattery()
        syncWithActiveDevice()
    }

    func queryNoiseMode() {
        activeDevice.queryNoiseMode()
        syncWithActiveDevice()
    }

    func shutdown() {
        realBuds.shutdown()
    }
}
