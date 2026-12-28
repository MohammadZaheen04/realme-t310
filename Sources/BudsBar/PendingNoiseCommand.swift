import Foundation

/// A successful transport write or ACK does not prove the requested mode is active.
/// Keep displaying reported state until a matching status notification arrives.
struct PendingNoiseCommand {
    let id = UUID()
    let sequence: UInt8
    let mode: NoiseMode
    let level: ANCLevel?

    enum Response { case unrelated, rejected, confirmed }

    func response(to frame: BudsProtocol.Frame) -> Response {
        if frame.opcode == BudsProtocol.opcodeNoiseModeAck,
           frame.sequence == sequence, let status = frame.payload.first {
            return status == 0 ? .unrelated : .rejected
        }
        let updates = BudsProtocol.interpret(frame)
        guard updates.contains(.noiseMode(mode)) else { return .unrelated }
        if mode == .noiseCancellation, !updates.contains(.ancLevel(level)) {
            return .unrelated
        }
        return .confirmed
    }
}

/// Retain each write's storage until completion and identify its originating command.
struct PendingBluetoothWrite {
    let data: NSData
    let noiseCommandID: UUID?

    init(packet: [UInt8], noiseCommandID: UUID?) {
        data = NSData(data: Data(packet))
        self.noiseCommandID = noiseCommandID
    }

    func affects(_ command: PendingNoiseCommand?) -> Bool {
        guard let noiseCommandID, let command else { return false }
        return noiseCommandID == command.id
    }
}

/// Battery polling runs every six seconds. Allow several missed replies before recovery.
struct ControlChannelHealth {
    private var lastResponseAt = Date.distantPast
    static let responseTimeout: TimeInterval = 20

    mutating func recordResponse(at date: Date) { lastResponseAt = date }

    func hasTimedOut(at date: Date) -> Bool {
        date.timeIntervalSince(lastResponseAt) >= Self.responseTimeout
    }
}

/// Polling and reopening the panel share a retry deadline for the current link.
struct ControlChannelRetry {
    private(set) var consecutiveFailures = 0
    private var nextAttempt = Date.distantPast

    mutating func recordFailure(at date: Date) {
        let delays: [TimeInterval] = [2, 4, 8, 16, 32, 60]
        let delay = delays[min(consecutiveFailures, delays.count - 1)]
        consecutiveFailures = min(consecutiveFailures + 1, delays.count)
        nextAttempt = date.addingTimeInterval(delay)
    }

    func isReady(at date: Date) -> Bool { date >= nextAttempt }
}
