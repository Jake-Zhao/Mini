import Foundation

public enum Origin: String, Codable, Sendable { case demo, live, replay }
public enum Quality: String, Codable, Sendable { case valid, stale, unavailable, unsupported, malformed }
public struct Reading<T: Equatable & Sendable>: Equatable, Sendable {
    public var value: T
    public var time: Double
    public var epoch: UInt64
    public var origin: Origin
    public var quality: Quality
    public let ecu: String?
    public init(_ value: T, time: Double, epoch: UInt64, origin: Origin, quality: Quality = .valid, ecu: String? = nil) {
        self.value = value; self.time = time; self.epoch = epoch; self.origin = origin; self.quality = quality; self.ecu = ecu
    }
    public func isFresh(now: Double, epoch: UInt64, origin: Origin, ttl: Double) -> Bool {
        let age = now - time
        return quality == .valid && self.epoch == epoch && self.origin == origin && age.isFinite && age >= 0 && age <= ttl
    }
}
public enum Gear: Equatable, Sendable {
    case unknown, park, reverse, neutral, drive, forward(Int)
    public var text: String {
        switch self {
        case .unknown: return "-"
        case .park: return "P"
        case .reverse: return "R"
        case .neutral: return "N"
        case .drive: return "D"
        case .forward(let n): return (1...10).contains(n) ? "D\(n)" : "-"
        }
    }
}
public enum Brake: Equatable, Sendable { case unknown, released, pressed }
public struct Telemetry: Sendable {
    static let mode01TTL = 1.5

    public var epoch: UInt64
    public var origin: Origin
    public var speed: Reading<Double>?
    public var gear: Reading<Gear>?
    public var brake: Reading<Brake>?
    public var rpm: Reading<Double>?
    var fuelRateLPerHour: Reading<Double>?
    public init(epoch: UInt64 = 1, origin: Origin = .demo, speed: Reading<Double>? = nil, gear: Reading<Gear>? = nil, brake: Reading<Brake>? = nil, rpm: Reading<Double>? = nil) {
        self.epoch = epoch; self.origin = origin; self.speed = speed; self.gear = gear; self.brake = brake; self.rpm = rpm
    }
    public func resolve(at now: Double) -> HUDState {
        let v = speed.flatMap { reading -> Double? in
            guard reading.isFresh(now: now, epoch: epoch, origin: origin, ttl: Self.mode01TTL), reading.value.isFinite, (0...255).contains(reading.value) else { return nil }
            return reading.value
        }
        let gearTTL = origin == .live ? OBDPollState.liveGearTTL : 1.0
        let g = gear.flatMap { $0.isFresh(now: now, epoch: epoch, origin: origin, ttl: gearTTL) ? $0.value : nil } ?? .unknown
        let b = brake.flatMap { $0.isFresh(now: now, epoch: epoch, origin: origin, ttl: 0.25) ? $0.value : nil } ?? .unknown
        let r = rpm.flatMap { reading -> Double? in
            guard reading.isFresh(now: now, epoch: epoch, origin: origin, ttl: Self.mode01TTL), reading.value.isFinite, (0...10000).contains(reading.value) else { return nil }
            return reading.value
        }
        let consumption = fuelRateLPerHour.flatMap { rate -> Double? in
            guard origin == .live, let v, let ecu = speed?.ecu, rate.ecu == ecu,
                  rate.isFresh(now: now, epoch: epoch, origin: origin, ttl: Self.mode01TTL) else { return nil }
            return FuelRate.litersPer100Km(rate: rate.value, speedKph: v)
        }
        return HUDState(speedKph: v, gear: g, brake: b, origin: origin, rpm: r, fuelLPer100Km: consumption)
    }
}
public struct HUDState: Equatable, Sendable {
    public let speedKph: Double?
    public let gear: Gear
    public let brake: Brake
    public let origin: Origin
    public let rpm: Double?
    public let fuelLPer100Km: Double?
    public init(speedKph: Double?, gear: Gear, brake: Brake, origin: Origin, rpm: Double? = nil, fuelLPer100Km: Double? = nil) {
        self.speedKph = speedKph; self.gear = gear; self.brake = brake; self.origin = origin; self.rpm = rpm
        self.fuelLPer100Km = fuelLPer100Km
    }
    public var speedText: String { speedKph.map { String(Int($0.rounded())) } ?? "-" }
    public var gearText: String { gear.text }
    public var rpmText: String { rpm.map { String(Int($0.rounded())) } ?? "-" }
    public var brakeOn: Bool { brake == .pressed }
}
public final class TelemetryMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var telemetry = Telemetry()
    public init() {}
    public func publish(_ value: Telemetry) { lock.lock(); telemetry = value; lock.unlock() }
    public func read() -> Telemetry { lock.lock(); defer { lock.unlock() }; return telemetry }
}
