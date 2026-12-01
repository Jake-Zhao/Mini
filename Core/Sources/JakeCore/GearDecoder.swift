import Foundation

/// F56 gear position from BMW DID 0xDA2E (UDS ReadDataByIdentifier 0x22),
/// the gear source validated on the real car in the 2026-12-01 drive log:
/// every DA2E position byte was correlated with 1,166 Mode01 speed/RPM
/// samples (speed/RPM ratio rises monotonically with the byte; the D6
/// cruise band is tight). DID 0xD031 is rejected by this ECU
/// (NRC 0x31 for service 0x22, 0x11 for service 0x63) and is not used.
///
/// Positive response payload: `62 DA 2E [A] [B]`
/// - A: position enum — 0 = P, 1 = R, 2 = N, 3...9 = D1...D7 (7-speed DCT)
/// - B: lever-class echo — 0 = P, 1 = R, 2 = N, 3 = D
public enum F56GearDecoder {
    public static func decode(payload: [UInt8]) -> Gear? {
        guard payload.count >= 5, payload[0] == 0x62, payload[1] == 0xDA, payload[2] == 0x2E else { return nil }
        return gear(position: payload[3])
    }

    public static func gear(position a: UInt8) -> Gear? {
        switch a {
        case 0: return .park
        case 1: return .reverse
        case 2: return .neutral
        case 3...9: return .forward(Int(a) - 2)
        default: return nil
        }
    }

    public static func isNegativeResponse(payload: [UInt8]) -> Bool {
        payload.count >= 3 && payload[0] == 0x7F
    }
}

/// Parsing for ELM327 responses with headers on (ATH1). One response line is
/// a hex string: 3 hex digits of CAN id, then either
/// `[length][payload]` (e.g. `7E8 06 410C14420D38`) or
/// `[target][length][payload]` (e.g. `618 F1 05 62DA2E0803`).
public enum ELMFrameParser {
    public struct Frame: Equatable, Sendable {
        public let id: String
        public let payload: [UInt8]
        public init(id: String, payload: [UInt8]) { self.id = id; self.payload = payload }
    }

    public static func parse(line: String) -> Frame? {
        let hex = line.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard hex.count >= 7, hex.count % 2 == 1 else { return nil }
        let id = String(hex.prefix(3))
        guard id.allSatisfy({ $0.isHexDigit }) else { return nil }
        let rest = hex.dropFirst(3)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(rest.count / 2)
        var i = rest.startIndex
        while i < rest.endIndex {
            let j = rest.index(i, offsetBy: 2)
            guard let b = UInt8(rest[i..<j], radix: 16) else { return nil }
            bytes.append(b)
            i = j
        }
        if bytes.count >= 2, Int(bytes[0]) == bytes.count - 1 {
            return Frame(id: id, payload: Array(bytes.dropFirst()))
        }
        if bytes.count >= 3, Int(bytes[1]) == bytes.count - 2 {
            return Frame(id: id, payload: Array(bytes.dropFirst(2)))
        }
        return nil
    }

    /// All parseable frames in a raw ELM response (lines separated by CR/LF).
    public static func frames(in response: String) -> [Frame] {
        response.split(whereSeparator: { $0 == "\r" || $0 == "\n" }).compactMap { parse(line: String($0)) }
    }
}

/// Mode01 decoders beyond the speed-only `StandardSpeedDecoder`.
public enum Mode01Decoder {
    /// Combined `010C0D` payload `41 0C [rpmHi] [rpmLo] 0D [speed]`.
    /// Returns (rpm, speedKph); rpm has 0.25 resolution per SAE J1979.
    public static func decodeCombined(payload: [UInt8]) -> (rpm: Double, speedKph: Double)? {
        guard payload.count >= 6, payload[0] == 0x41, payload[1] == 0x0C, payload[4] == 0x0D else { return nil }
        let rpm = Double((Int(payload[2]) << 8) | Int(payload[3])) / 4.0
        return (rpm, Double(payload[5]))
    }

    /// RPM-only payload `41 0C [rpmHi] [rpmLo]`.
    public static func decodeRPM(payload: [UInt8]) -> Double? {
        guard payload.count >= 4, payload[0] == 0x41, payload[1] == 0x0C else { return nil }
        return Double((Int(payload[2]) << 8) | Int(payload[3])) / 4.0
    }
}
