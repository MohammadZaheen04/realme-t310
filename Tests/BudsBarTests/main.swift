import Foundation
import IOBluetooth

struct ProtocolTests {
    private func frame(_ payload: [UInt8], opcode: UInt16 = 0x0402, sequence: UInt8 = 1) -> BudsProtocol.Frame {
        let raw = BudsProtocol.makeFrame(0, 0, UInt8(opcode >> 8), UInt8(opcode & 0xff), sequence: sequence, payload: payload)
        var buffer = raw
        return BudsProtocol.drainFrames(from: &buffer)[0]
    }

    func testControlOpenRetryDelays() {
        var retry = ControlChannelRetry()
        var now = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(retry.isReady(at: now))
        for delay: TimeInterval in [2, 4, 8, 16, 32, 60, 60] {
            retry.recordFailure(at: now)
            now = now.addingTimeInterval(delay)
            XCTAssertFalse(retry.isReady(at: now.addingTimeInterval(-1)))
            XCTAssertTrue(retry.isReady(at: now))
        }
    }

    func testControlChannelTimeoutAndRecovery() {
        var health = ControlChannelHealth()
        let start = Date(timeIntervalSince1970: 1000)
        health.recordResponse(at: start)
        XCTAssertFalse(health.hasTimedOut(at: start.addingTimeInterval(19)))
        XCTAssertTrue(health.hasTimedOut(at: start.addingTimeInterval(20)))
        health.recordResponse(at: start.addingTimeInterval(18))
        XCTAssertFalse(health.hasTimedOut(at: start.addingTimeInterval(20)))
        XCTAssertTrue(health.hasTimedOut(at: start.addingTimeInterval(38)))
    }

    func testStaleControlChannelClearsReportedState() {
        let buds = Buds(forTesting: true)
        buds.isControlChannelOpen = true
        buds.battery = BatteryState(left: 90, right: 80, enclosure: 70)
        buds.placement = PlacementState(left: .inUse, right: .inUse)
        buds.mode = .noiseCancellation
        buds.ancLevel = .adaptive
        XCTAssertTrue(buds.resetUnresponsiveControlChannel(at: Date()))
        XCTAssertFalse(buds.isControlChannelOpen)
        XCTAssertEqual(buds.battery, BatteryState())
        XCTAssertEqual(buds.placement, PlacementState())
        XCTAssertNil(buds.mode)
        XCTAssertNil(buds.ancLevel)
        XCTAssertNotNil(buds.lastError)
        XCTAssertFalse(buds.resetUnresponsiveControlChannel(at: Date()))
    }

    func testWriteFailureOnlyAffectsItsOwnCommand() {
        let command = PendingNoiseCommand(sequence: 42, mode: .transparency, level: nil)
        let batteryWrite = PendingBluetoothWrite(packet: [6, 1], noiseCommandID: nil)
        let modeWrite = PendingBluetoothWrite(packet: [4, 4], noiseCommandID: command.id)
        XCTAssertFalse(batteryWrite.affects(command))
        XCTAssertTrue(modeWrite.affects(command))
        XCTAssertFalse(modeWrite.affects(nil))
        // Sequence numbers wrap; a late completion must not cancel a later command.
        let laterCommand = PendingNoiseCommand(sequence: 42, mode: .transparency, level: nil)
        XCTAssertFalse(modeWrite.affects(laterCommand))
        XCTAssertEqual(modeWrite.data as Data, Data([4, 4]))
    }

    func testDiscoveryRepliesKeepOriginalAttempt() {
        let first = UUID(), second = UUID()
        var current = first
        var accepted: [UUID] = []
        let completion: (UUID, IOBluetoothDevice?, IOReturn) -> Void = { attempt, _, _ in
            if attempt == current { accepted.append(attempt) }
        }
        let oldQuery = SDPQueryDelegate(attempt: first, completion: completion)
        current = second
        let newQuery = SDPQueryDelegate(attempt: second, completion: completion)
        oldQuery.sdpQueryComplete(nil, status: 0)
        XCTAssertTrue(accepted.isEmpty)
        newQuery.sdpQueryComplete(nil, status: 0)
        XCTAssertEqual(accepted, [second])
    }

    func testEarlyDataInitializesChannelHealth() {
        let buds = Buds(forTesting: true)
        let now = Date()
        buds.markControlChannelResponsive(at: now)
        XCTAssertTrue(buds.isControlChannelOpen)
        XCTAssertFalse(buds.resetUnresponsiveControlChannel(at: now))
        XCTAssertTrue(buds.resetUnresponsiveControlChannel(at: now.addingTimeInterval(20)))
    }

    func testClearingDeviceResetsConnectionAndReadings() {
        let savedSelection = UserDefaults.standard.object(forKey: "selectedBudsAddress")
        defer {
            if let savedSelection { UserDefaults.standard.set(savedSelection, forKey: "selectedBudsAddress") }
            else { UserDefaults.standard.removeObject(forKey: "selectedBudsAddress") }
        }
        let buds = Buds(forTesting: true)
        buds.isConnected = true
        buds.isBusy = true
        buds.markControlChannelResponsive(at: Date())
        buds.battery = BatteryState(left: 90)
        buds.mode = .transparency
        buds.name = "Old earbuds"
        var notifications = 0
        buds.onStateChange = { notifications += 1 }
        buds.clearSelectedDevice()
        XCTAssertFalse(buds.isPaired)
        XCTAssertFalse(buds.isConnected)
        XCTAssertFalse(buds.isControlChannelOpen)
        XCTAssertFalse(buds.isBusy)
        XCTAssertEqual(buds.battery, BatteryState())
        XCTAssertNil(buds.mode)
        XCTAssertEqual(buds.name, Buds.fallbackName)
        XCTAssertTrue(buds.isAvailable)
        XCTAssertEqual(notifications, 1)
    }

    func testRecordedTraffic() {
        BudsProtocol.selfCheck()
    }

    func testEveryPossibleFragmentBoundary() {
        let packet = frame([1, 3, 1, 100, 2, 75, 3, 50]).raw
        for boundary in 0..<packet.count {
            var buffer = Array(packet.prefix(boundary))
            XCTAssertTrue(BudsProtocol.drainFrames(from: &buffer).isEmpty)
            buffer += packet.dropFirst(boundary)
            XCTAssertEqual(BudsProtocol.drainFrames(from: &buffer).count, 1)
            XCTAssertTrue(buffer.isEmpty)
        }
    }

    func testCorruptHeaderDoesNotBlockFollowingFrame() {
        var buffer: [UInt8] = [0xaa, 0xff, 0, 0, 4, 2, 1, 0, 0]
        buffer += frame([3, 1, 1, 2]).raw
        let frames = BudsProtocol.drainFrames(from: &buffer)
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(BudsProtocol.interpret(frames[0]), [.noiseMode(.transparency)])
        XCTAssertTrue(buffer.isEmpty)
    }

    func testTruncatedAndInvalidBatteryReportsAreIgnored() {
        XCTAssertTrue(BudsProtocol.interpret(frame([1, 3, 1, 50])).isEmpty)
        XCTAssertTrue(BudsProtocol.extractBatteryPairs(from: [0, 3, 1, 50]).isEmpty)
        XCTAssertTrue(BudsProtocol.interpret(frame([1, 1, 1, 127])).isEmpty)
        XCTAssertTrue(BudsProtocol.interpret(frame([1, 1, 1, 50], opcode: 0x0681)).isEmpty)
        XCTAssertTrue(BudsProtocol.interpret(frame([4, 1, 1, 50])).isEmpty)
        XCTAssertTrue(BudsProtocol.interpret(frame([1, 1, 9, 50])).isEmpty)
    }

    func testBatteryOrderDoesNotInventChargingOrPlacement() {
        let buds = Buds(forTesting: true)
        buds.placement = PlacementState(left: .inUse, right: .inUse)
        buds.apply(frame([0, 3, 1, 20, 2, 50, 3, 60], opcode: 0x0681))
        XCTAssertFalse(buds.battery.isLeftCharging)
        XCTAssertFalse(buds.battery.isRightCharging)
        XCTAssertEqual(buds.placement, PlacementState(left: .inUse, right: .inUse))
        let expected = buds.battery
        buds.apply(frame([0, 3, 2, 50, 1, 20, 3, 60], opcode: 0x0681))
        XCTAssertEqual(buds.battery, expected)
    }

    func testExplicitChargingFlagsAndPartialUpdates() {
        let buds = Buds(forTesting: true)
        buds.apply(frame([0, 3, 1, 0x94, 2, 50, 3, 0x8a], opcode: 0x0681))
        XCTAssertEqual(buds.battery.left, 20)
        XCTAssertTrue(buds.battery.isLeftCharging)
        XCTAssertFalse(buds.battery.isRightCharging)
        XCTAssertTrue(buds.battery.isEnclosureCharging)
        buds.apply(frame([1, 1, 2, 40]))
        XCTAssertTrue(buds.battery.isLeftCharging)
        XCTAssertTrue(buds.battery.isEnclosureCharging)
        buds.apply(frame([1, 1, 1, 20]))
        XCTAssertFalse(buds.battery.isLeftCharging)
    }

    func testUnknownCaseClearsPreviousReading() {
        let buds = Buds(forTesting: true)
        buds.battery.enclosure = 90
        buds.apply(frame([1, 1, 3, 0]))
        XCTAssertNil(buds.battery.enclosure)
    }

    func testReportsNotifyImmediately() {
        let buds = Buds(forTesting: true)
        var notifications = 0
        buds.onStateChange = { notifications += 1 }
        buds.apply(frame([3, 1, 1, 0x20]))
        XCTAssertEqual(buds.mode, .noiseCancellation)
        XCTAssertEqual(buds.ancLevel, .adaptive)
        XCTAssertEqual(notifications, 1)
    }

    func testDisconnectedCommandCannotClaimSuccess() {
        let buds = Buds(forTesting: true)
        buds.set(mode: .transparency)
        XCTAssertNil(buds.mode)
        XCTAssertFalse(buds.isChangingNoiseMode)
        XCTAssertNotNil(buds.lastError)
    }

    func testCommandRequiresMatchingReportNotJustACK() {
        let command = PendingNoiseCommand(sequence: 42, mode: .noiseCancellation, level: .adaptive)
        XCTAssertEqual(command.response(to: frame([0], opcode: 0x0484, sequence: 42)), .unrelated)
        XCTAssertEqual(command.response(to: frame([1], opcode: 0x0484, sequence: 41)), .unrelated)
        XCTAssertEqual(command.response(to: frame([1], opcode: 0x0484, sequence: 42)), .rejected)
        XCTAssertEqual(command.response(to: frame([], opcode: 0x0484, sequence: 42)), .unrelated)
        XCTAssertEqual(command.response(to: frame([3, 1, 1, 8])), .unrelated)
        XCTAssertEqual(command.response(to: frame([3, 1, 1, 0x20])), .confirmed)
    }

    func testAllModeEncoders() {
        for level in ANCLevel.allCases {
            let packet = BudsProtocol.encodeSetNoiseMode(.noiseCancellation, level: level)
            XCTAssertEqual(Array(packet.suffix(3)), [1, 1, level.wire])
            XCTAssertEqual(NoiseMode(wire: level.wire), .noiseCancellation)
            XCTAssertEqual(ANCLevel(wire: level.wire), level)
        }
        XCTAssertEqual(BudsProtocol.encodeSetNoiseMode(.off, level: .adaptive).last, 1)
        XCTAssertEqual(BudsProtocol.encodeSetNoiseMode(.transparency, level: .adaptive).last, 2)
    }

    func testNoiseModeQueryAndInitialReports() {
        var packet = BudsProtocol.encodeNoiseModeQuery()
        let query = BudsProtocol.drainFrames(from: &packet)[0]
        XCTAssertEqual(query.opcode, 0x0c01)
        XCTAssertEqual(query.payload, [1, 1])
        XCTAssertTrue(BudsProtocol.interpret(query).isEmpty)

        let buds = Buds(forTesting: true)
        for value: UInt8 in [1, 2, 4, 8, 0x10, 0x20] {
            for highByte: [UInt8] in [[], [0]] {
                buds.apply(frame([0, 1, 1, value] + highByte, opcode: 0x0c81))
                XCTAssertEqual(buds.mode, NoiseMode(wire: value))
                if NoiseMode(wire: value) == .noiseCancellation {
                    XCTAssertEqual(buds.ancLevel, ANCLevel(wire: value))
                }
                buds.apply(frame([3, 1, 1, value] + highByte))
                XCTAssertEqual(buds.mode, NoiseMode(wire: value))
            }
        }
        let command = PendingNoiseCommand(sequence: 42, mode: .noiseCancellation, level: .adaptive)
        XCTAssertEqual(command.response(to: frame([0, 1, 1, 0x20, 0], opcode: 0x0c81)), .confirmed)
        XCTAssertEqual(command.response(to: frame([0, 1, 1, 8], opcode: 0x0c81)), .unrelated)
    }

    func testInvalidModeReportsDoNotChangeSelection() {
        let buds = Buds(forTesting: true)
        buds.apply(frame([3, 1, 1, 0x20]))
        for payload: [UInt8] in [[], [0], [0, 1, 1], [1, 1, 1, 2],
                                [0, 2, 1, 2], [0, 1, 2, 2], [0, 1, 1, 3],
                                [0, 1, 1, 2, 1], [0, 1, 1, 2, 0, 0]] {
            buds.apply(frame(payload, opcode: 0x0c81))
        }
        for payload: [UInt8] in [[3, 4, 1, 8, 0], [3, 2, 1, 2], [3, 1, 1, 2, 1]] {
            buds.apply(frame(payload))
        }
        XCTAssertEqual(buds.mode, .noiseCancellation)
        XCTAssertEqual(buds.ancLevel, .adaptive)
        buds.isConnected = false
        buds.queryNoiseMode()
        XCTAssertEqual(buds.mode, .noiseCancellation)
    }
    func testRejectedAndMalformedPacketsPreserveState() {
        let buds = Buds(forTesting: true)
        buds.battery = BatteryState(left: 55, right: 65, enclosure: 75, isLeftCharging: true)
        buds.placement = PlacementState(left: .inCase, right: .inUse)
        let before = buds.battery
        buds.apply(frame([1, 1, 1, 80], opcode: 0x0681))
        buds.apply(frame([1, 3, 1, 50]))
        XCTAssertEqual(buds.battery, before)
        XCTAssertEqual(buds.placement, PlacementState(left: .inCase, right: .inUse))
    }

    func testOffPreservesPreviouslyReportedANCStrength() {
        let buds = Buds(forTesting: true)
        buds.apply(frame([3, 1, 1, 0x20]))
        buds.apply(frame([3, 1, 1, 1]))
        XCTAssertEqual(buds.mode, .off)
        XCTAssertEqual(buds.ancLevel, .adaptive)
    }

    func testMockRestoresConsistentConnectionAndGuardsControls() {
        let suiteName = "BudsBarTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: "mock_isConnected")
        let mock = MockBudsDevice(defaults: defaults)
        XCTAssertFalse(mock.isConnected)
        XCTAssertFalse(mock.isControlChannelOpen)
        let oldMode = mock.mode
        mock.set(mode: .transparency)
        XCTAssertEqual(mock.mode, oldMode)
        mock.connect()
        XCTAssertTrue(mock.isBusy)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(mock.isConnected)
        XCTAssertTrue(mock.isControlChannelOpen)
        XCTAssertFalse(mock.isBusy)
        for level in ANCLevel.allCases {
            mock.set(ancLevel: level)
            XCTAssertEqual(mock.mode, .noiseCancellation)
            XCTAssertEqual(mock.ancLevel, level)
        }
        for mode in NoiseMode.allCases {
            mock.set(mode: mode)
            XCTAssertEqual(mock.mode, mode)
        }
        mock.rename(to: "  Desk earbuds  ")
        XCTAssertEqual(mock.name, "Desk earbuds")
        mock.rename(to: "   ")
        XCTAssertEqual(mock.name, "Desk earbuds")
        XCTAssertEqual(MockBudsDevice(defaults: defaults).name, "Desk earbuds")
        mock.disconnect()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(mock.isConnected)
        XCTAssertFalse(mock.isControlChannelOpen)
        XCTAssertFalse(mock.isBusy)
    }

    func testSimulationManagerDoesNotStartLiveHardware() {
        let manager = BudsManager(useMockDevice: true)
        XCTAssertFalse(manager.realBuds.isPaired)
        XCTAssertFalse(manager.realBuds.isConnected)
        manager.mockBuds.battery.left = 17
        manager.mockBuds.onStateChange?()
        XCTAssertEqual(manager.battery.left, 17)
        for mode in NoiseMode.allCases {
            manager.mockBuds.mode = mode
            manager.mockBuds.onStateChange?()
            XCTAssertEqual(manager.mode, mode)
        }
        for level in ANCLevel.allCases {
            manager.mockBuds.ancLevel = level
            manager.mockBuds.onStateChange?()
            XCTAssertEqual(manager.ancLevel, level)
        }
        manager.realBuds.apply(frame([1, 1, 1, 80]))
        XCTAssertEqual(manager.battery.left, 17)
        manager.shutdown()
    }

}

private var failures = 0
private func XCTAssertTrue(_ value: @autoclosure () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
    if !value() { failures += 1; print("FAIL \(file):\(line)") }
}
private func XCTAssertFalse(_ value: @autoclosure () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(!value(), file: file, line: line)
}
private func XCTAssertEqual<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #filePath, line: UInt = #line) {
    if actual != expected { failures += 1; print("FAIL \(file):\(line): \(actual) != \(expected)") }
}
private func XCTAssertNil<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(value == nil, file: file, line: line)
}
private func XCTAssertNotNil<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(value != nil, file: file, line: line)
}

let suite = ProtocolTests()
suite.testControlOpenRetryDelays()
suite.testControlChannelTimeoutAndRecovery()
suite.testStaleControlChannelClearsReportedState()
suite.testWriteFailureOnlyAffectsItsOwnCommand()
suite.testDiscoveryRepliesKeepOriginalAttempt()
suite.testEarlyDataInitializesChannelHealth()
suite.testClearingDeviceResetsConnectionAndReadings()
suite.testRecordedTraffic()
suite.testEveryPossibleFragmentBoundary()
suite.testCorruptHeaderDoesNotBlockFollowingFrame()
suite.testTruncatedAndInvalidBatteryReportsAreIgnored()
suite.testBatteryOrderDoesNotInventChargingOrPlacement()
suite.testExplicitChargingFlagsAndPartialUpdates()
suite.testUnknownCaseClearsPreviousReading()
suite.testReportsNotifyImmediately()
suite.testDisconnectedCommandCannotClaimSuccess()
suite.testCommandRequiresMatchingReportNotJustACK()
suite.testAllModeEncoders()
suite.testNoiseModeQueryAndInitialReports()
suite.testInvalidModeReportsDoNotChangeSelection()
suite.testRejectedAndMalformedPacketsPreserveState()
suite.testOffPreservesPreviouslyReportedANCStrength()
suite.testMockRestoresConsistentConnectionAndGuardsControls()
suite.testSimulationManagerDoesNotStartLiveHardware()
print("Ran 24 regression groups; \(failures) failures")
exit(failures == 0 ? 0 : 1)
