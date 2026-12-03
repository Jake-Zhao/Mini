import Foundation

public enum OBDInputError: Error, Equatable { case overflow, malformed, notSupported, ambiguousECU }
public struct ELMPromptFramer {
    public var limit: Int
    private var bytes: [UInt8] = []
    private var overflowed = false
    public init(limit: Int = 16384) { self.limit = limit }
    public mutating func reset() { bytes.removeAll(keepingCapacity: true); overflowed = false }

    enum Step {
        case collecting, overflowStarted
        case prompt([UInt8]?) // nil means an oversized frame drained through its prompt
    }

    mutating func accept(_ byte: UInt8) -> Step {
        if byte == 0x3E {
            let result: Step = .prompt(overflowed ? nil : bytes)
            reset()
            return result
        }
        guard !overflowed else { return .collecting }
        guard bytes.count < limit else {
            overflowed = true
            return .overflowStarted
        }
        bytes.append(byte)
        return .collecting
    }

    public mutating func append(_ input: [UInt8]) throws -> [[UInt8]] {
        var frames: [[UInt8]] = []
        for byte in input {
            switch accept(byte) {
            case let .prompt(frame?): if !frame.isEmpty { frames.append(frame) }
            case .overflowStarted: reset(); throw OBDInputError.overflow
            default: break
            }
        }
        return frames
    }
}
public enum StandardSpeedDecoder {
    public static func decode(payload: [UInt8]) throws -> Double {
        guard payload.count >= 3, payload[0] == 0x41, payload[1] == 0x0D else { throw OBDInputError.malformed }
        return Double(payload[2])
    }
    public static func supportedPIDs(base: UInt8, payload: [UInt8]) throws -> Set<UInt8> {
        guard payload.count == 6, payload[0] == 0x41, payload[1] == base else { throw OBDInputError.malformed }
        let mask = payload[2...5].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return Set((0..<32).compactMap { n in
            let pid = Int(base) + n + 1
            return pid <= 255 && (mask & (1 << (31 - n))) != 0 ? UInt8(pid) : nil
        })
    }
}
public protocol LiveTelemetrySource: Sendable {
    func start() async throws
    func snapshots() -> AsyncStream<Telemetry>
    func stop() async
}
