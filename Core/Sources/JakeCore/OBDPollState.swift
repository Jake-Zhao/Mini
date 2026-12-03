import Foundation

/// The read-only ELM command sequence and vehicle-data policy. A prompt with
/// no usable ECU payload affects only the corresponding readings, never BLE.
public struct OBDPollState {
    public static let gearPollInterval = 2.5
    public static let liveGearTTL = 4.0 // cadence + allowance for a busy command and header setup

    public struct Query: Equatable, Sendable {
        public let command: String
        public let timeout: Double
    }

    public enum Work: Equatable, Sendable {
        case write(Query)
        case wait(until: Double)
    }

    /// Kept by the caller across automatic reconnects to the same adapter.
    public enum GearRecovery: Equatable, Sendable {
        case available, cooldown, suspended
    }

    public struct Report {
        public let category: String
        public let detail: String
        public var status: String? = nil
        public var readingsChanged = false
        public var gearRestored = false
    }

    private enum FuelQuery: String {
        case page20 = "0120", page40 = "0140", rate = "015E"

        var capability: (base: UInt8, requiredPID: UInt8, next: Self)? {
            switch self {
            case .page20: return (0x20, 0x40, .page40)
            case .page40: return (0x40, 0x5E, .rate)
            case .rate: return nil
            }
        }
    }

    private enum Phase {
        case setup(Int), poll, mode01, fuel(FuelQuery, ecu: String)
        case gearFilterProbe, gearSetup(Int), gear, gearRestore(Int)
    }

    private static let setup = ["ATZ", "ATE0", "ATL0", "ATH1", "ATSP0", "ATM0", "ATS0", "ATAT1", "ATAL", "ATST64", "0100", "ATSH 7DF"]
    private static let gearECU = "618"
    // The F56 uses ISO-TP extended addressing for DA2E. The ELM adds 0x18;
    // the UDS command itself stays 22DA2E. Functional Mode 01 must not inherit it.
    private static let gearSetup = ["ATSH 6F1", "ATCEA 18", "ATFCSH 6F1", "ATFCSD 300000", "ATFCSM1", "ATCRA \(gearECU)"]
    private static let restoreReceiveFilter = "ATCRA"
    private static let gearRestore = ["ATCEA", "ATFCSM0", restoreReceiveFilter, "ATSH 7DF"]
    private static let gearRetryDelay = 10.0
    private static let fuelTimeout = 0.6
    private static let fuelPollInterval = 0.8
    private static let fuelRetryDelay = 10.0

    public private(set) var telemetry: Telemetry
    private var phase: Phase = .setup(0)
    private var resumeAt = 0.0
    private var nextGear = 0.0
    private var nextMode01 = 0.0
    private var mode01ReadyAt = 0.0
    // A gear round still owns the link while recovering its functional settings.
    private var gearStartedAt: Double?
    private var initFailures = 0
    private var mode01Misses = 0
    private var fuelQueries: [String: FuelQuery] = [:]
    private var nextFuel = 0.0
    private var needsGearFilterProbe = false
    // One fast recheck per confirmed gear, only after a fresh functional speed reply.
    private enum GearRecheck { case unavailable, armed, afterSpeed }
    private var gearRecheck: GearRecheck = .unavailable

    private func hasFreshGear(at now: Double) -> Bool {
        telemetry.gear?.isFresh(now: now, epoch: telemetry.epoch, origin: .live, ttl: Self.liveGearTTL) == true
    }

    public init(epoch: UInt64) {
        telemetry = Telemetry(epoch: epoch, origin: .live)
    }

    public mutating func clearReadings() {
        gearRecheck = .unavailable
        telemetry = Telemetry(epoch: telemetry.epoch, origin: .live)
    }

    /// At an elapsed deadline clear only the readings whose command failed,
    /// unless a configuration reply was lost and the bus context is unknown.
    public mutating func promptTimedOut() {
        switch phase {
        case .mode01: clearMode01Readings()
        case .fuel: telemetry.fuelRateLPerHour = nil
        case .gear: telemetry.gear = nil; gearRecheck = .unavailable
        default: clearReadings()
        }
    }

    /// A late reply is never decoded. A read does not change the bus context;
    /// after a setup timeout, re-establish it before sending vehicle reads.
    public mutating func resumeAfterDrain(at now: Double) -> Report {
        let discarded = ELMCommandChannel.Payload.malformed("reply after deadline, discarded")
        switch phase {
        case .mode01, .gear, .fuel: return reply(discarded, at: now)
        default:
            let delay = retryInitialization(at: now)
            return Report(category: "INIT", detail: "configuration reply after deadline; ELM reinit in \(delay)s",
                          status: "BLE 已连接 · 重新初始化 ELM", readingsChanged: true)
        }
    }

    private mutating func retryInitialization(at now: Double) -> Double {
        if case let .gearRestore(i) = phase, Self.gearRestore[i] == Self.restoreReceiveFilter {
            needsGearFilterProbe = true
        }
        phase = .setup(0)
        clearReadings()
        initFailures = min(initFailures + 1, 4)
        let delay = [0.5, 1.0, 2.0, 4.0][initFailures - 1]
        resumeAt = now + delay
        return delay
    }

    /// Allow one delayed gear retry after a link lost during a gear round.
    /// A second loss suspends gear until an explicit LIVE restart.
    public func gearRecoveryAfterLostPrompt(_ previous: GearRecovery) -> GearRecovery {
        guard gearStartedAt != nil else { return previous }
        return previous == .available ? .cooldown : .suspended
    }

    public mutating func next(at now: Double, gearRecovery: GearRecovery = .available) -> Work {
        if now < resumeAt { return .wait(until: resumeAt) }
        let gearAt: Double = switch gearRecovery {
        case .available: nextGear
        case .cooldown: max(nextGear, mode01ReadyAt + Self.gearRetryDelay)
        case .suspended: .infinity
        }
        // An optional write deferred by BLE backpressure must yield again.
        if case .fuel = phase { phase = .poll }
        if case .poll = phase {
            if now >= gearAt {
                phase = needsGearFilterProbe ? .gearFilterProbe : .gearSetup(0)
                gearStartedAt = now
                nextGear = now + Self.gearPollInterval
            } else if now >= nextMode01 {
                phase = .mode01
            } else if let fuel = fuelQuery(at: now, before: gearAt) {
                phase = .fuel(fuel.query, ecu: fuel.ecu)
            }
        }
        switch phase {
        case let .setup(i):
            let command = Self.setup[i]
            let timeout = command == "ATZ" ? 2.5 : (command == "0100" ? 8.0 : 1.0)
            return .write(Query(command: command, timeout: timeout))
        case .mode01: return .write(Query(command: "010C0D", timeout: 1.5))
        case let .fuel(command, _): return .write(Query(command: command.rawValue, timeout: Self.fuelTimeout))
        case .gearFilterProbe: return .write(Query(command: Self.restoreReceiveFilter, timeout: 1.0))
        case let .gearSetup(i): return .write(Query(command: Self.gearSetup[i], timeout: 1.0))
        case .gear: return .write(Query(command: "22DA2E", timeout: 1.5))
        case let .gearRestore(i): return .write(Query(command: Self.gearRestore[i], timeout: 1.0))
        case .poll: return .wait(until: min(gearAt, nextMode01))
        }
    }

    public mutating func reply(_ payload: ELMCommandChannel.Payload, at now: Double) -> Report {
        switch phase {
        case let .setup(i):
            let command = Self.setup[i]
            let category = "INIT"
            if command == "ATZ" {
                guard let banner = ELMCommandChannel.resetBanner(payload) else { return rejectedSetup(command, payload, at: now) }
                phase = .setup(i + 1)
                return Report(category: category, detail: "ATZ -> \(banner)")
            }
            if command == "0100" {
                // A completed capability probe can legitimately answer NO DATA.
                // It is not a fault of the BLE link or a reason to repeat ATZ.
                let masks = frames(payload).compactMap { frame -> (ecu: String, pids: Set<UInt8>)? in
                    guard let pids = try? StandardSpeedDecoder.supportedPIDs(base: 0, payload: frame.payload) else { return nil }
                    return (frame.id, pids)
                }
                fuelQueries.removeAll()
                nextFuel = now
                for (ecu, pages) in Dictionary(grouping: masks, by: { $0.ecu }) {
                    // Standard 11-bit CAN Mode 01 reply addresses for functional header 7DF.
                    if ("7E8"..."7EF").contains(ecu), pages.allSatisfy({ $0.pids.contains(0x20) }) {
                        fuelQueries[ecu] = .page20
                    }
                }
                let ecuMasks = masks.map { ecu, pids in
                    "\(ecu)={\(pids.sorted().map { String(format: "%02X", $0) }.joined(separator: ","))}"
                }
                phase = .setup(i + 1)
                let detail = ecuMasks.isEmpty ? missing(payload) : ecuMasks.joined(separator: " ")
                return Report(category: category, detail: "0100 -> \(detail)")
            }
            let ok = isOK(payload)
            if !ok, ["ATH1", "ATSP0", "ATSH 7DF"].contains(command) {
                return rejectedSetup(command, payload, at: now)
            }
            if i + 1 == Self.setup.count {
                // ATZ and functional setup have restored the CAN settings.
                // The first vehicle query in this context must be Mode01.
                gearStartedAt = nil
                mode01ReadyAt = now
                phase = .mode01
                if initFailures > 0 { nextGear = max(nextGear, now + Self.gearRetryDelay) }
                return Report(category: category, detail: "\(command) -> OK; ELM ready",
                              status: "BLE 已连接 · 等待 ECU 数据")
            }
            phase = .setup(i + 1)
            return Report(category: category, detail: "\(command) -> \(ok ? "OK" : "optional setting rejected: \(missing(payload))")")

        case .mode01:
            phase = .poll
            let recheckAfterSpeed = gearRecheck == .afterSpeed
            if recheckAfterSpeed { gearRecheck = .unavailable }
            let candidates = frames(payload)
            for frame in candidates {
                if let value = Mode01Decoder.decodeCombined(payload: frame.payload) {
                    let epoch = telemetry.epoch
                    if telemetry.speed?.ecu != frame.id || !FuelRate.allowsSpeed(value.speedKph) {
                        telemetry.fuelRateLPerHour = nil
                    }
                    telemetry.speed = Reading(value.speedKph, time: now, epoch: epoch, origin: .live, ecu: frame.id)
                    telemetry.rpm = Reading(value.rpm, time: now, epoch: epoch, origin: .live, ecu: frame.id)
                    mode01Misses = 0
                    initFailures = 0
                    nextMode01 = now + 0.06
                    if recheckAfterSpeed && hasFreshGear(at: now) { nextGear = now }
                    return Report(category: "M01", detail: "010C0D -> ECU \(frame.id) speed=\(value.speedKph) km/h rpm=\(value.rpm) frames=\(candidates.count)",
                                  status: "BLE 已连接 · 实车数据", readingsChanged: true)
                }
            }
            clearMode01Readings()
            mode01Misses = min(mode01Misses + 1, 4)
            let delay = [0.25, 0.5, 1.0, 2.0][mode01Misses - 1]
            nextMode01 = now + delay
            return Report(category: "M01", detail: "010C0D -> \(missing(payload, frames: candidates)); next mode01 in \(delay)s",
                          status: "BLE 已连接 · 暂无有效车速 / 转速", readingsChanged: true)

        case let .fuel(query, ecu):
            phase = .poll
            return replyToFuel(query, ecu: ecu, payload, at: now)

        case .gearFilterProbe:
            let command = Self.restoreReceiveFilter
            if isOK(payload) {
                needsGearFilterProbe = false
                phase = .gearSetup(0)
                return Report(category: "GEAR", detail: "\(command) -> OK; retrying gear")
            }
            // This probe runs in functional mode before applying the gear
            // filter. An explicit unknown-command reply leaves that context intact.
            guard isUnknownCommand(payload, command: command) else { return rejectedSetup(command, payload, at: now) }
            gearStartedAt = nil
            nextGear = now + Self.gearRetryDelay
            phase = .poll
            return Report(category: "GEAR", detail: "\(command) rejected: adapter ?; gear retry in \(Self.gearRetryDelay)s")

        case let .gearSetup(i):
            let command = Self.gearSetup[i]
            if isOK(payload) {
                phase = i + 1 == Self.gearSetup.count ? .gear : .gearSetup(i + 1)
                return Report(category: "GEAR", detail: "\(command) -> OK")
            }
            // Do not read the DID with a partially configured header/filter.
            gearRecheck = .unavailable
            telemetry.gear = nil
            nextGear = now + Self.gearRetryDelay
            phase = .gearRestore(0)
            return Report(category: "GEAR", detail: "\(command) rejected: \(missing(payload)); restoring Mode01, gear retry in \(Self.gearRetryDelay)s", readingsChanged: true)

        case .gear:
            phase = .gearRestore(0)
            let candidates = frames(payload)
            let gearFrames = candidates.filter { $0.id == Self.gearECU }
            for frame in gearFrames {
                if let gear = F56GearDecoder.decode(payload: frame.payload) {
                    telemetry.gear = Reading(gear, time: now, epoch: telemetry.epoch, origin: .live)
                    gearRecheck = .armed
                    return Report(category: "GEAR", detail: "22DA2E -> ECU \(frame.id) gear=\(gear.text) frames=\(candidates.count)", readingsChanged: true)
                }
            }
            nextGear = now + Self.gearRetryDelay
            if case let .text(text) = payload,
               text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "NO DATA",
               hasFreshGear(at: now) {
                // Silence is not a new measurement. Do not replace or re-date the last real sample.
                gearRecheck = gearRecheck == .armed ? .afterSpeed : .unavailable
                let retry = gearRecheck == .afterSpeed ? "recheck after fresh speed if timely" : "gear retry in \(Self.gearRetryDelay)s"
                return Report(category: "GEAR", detail: "22DA2E -> adapter NO DATA; keeping original gear timestamp; \(retry)")
            }
            gearRecheck = .unavailable
            telemetry.gear = nil
            let detail = gearFrames.isEmpty && !candidates.isEmpty ? "no ECU \(Self.gearECU) frame" : missing(payload, frames: gearFrames)
            return Report(category: "GEAR", detail: "22DA2E -> \(detail); gear retry in \(Self.gearRetryDelay)s", readingsChanged: true)

        case let .gearRestore(i):
            let command = Self.gearRestore[i]
            guard isOK(payload) else { return rejectedSetup(command, payload, at: now) }
            if i + 1 < Self.gearRestore.count {
                phase = .gearRestore(i + 1)
                return Report(category: "GEAR", detail: "\(command) -> OK")
            }
            // Measure through the final restore ACK. A round that used up the
            // current speed sample's lifetime should run less often.
            let speedAge = now - (telemetry.speed?.time ?? gearStartedAt ?? now)
            let slow = speedAge >= Telemetry.mode01TTL
            gearStartedAt = nil
            nextGear = max(nextGear, now + (slow ? Self.gearRetryDelay : 0.06))
            if slow && gearRecheck == .afterSpeed { gearRecheck = .unavailable }
            phase = gearRecheck == .afterSpeed || nextMode01 <= now ? .mode01 : .poll
            let detail = slow ? "\(command) -> OK; slow gear round, retry in \(Self.gearRetryDelay)s" : "\(command) -> OK"
            return Report(category: "GEAR", detail: detail, gearRestored: true)

        case .poll:
            return Report(category: "ELM", detail: "unexpected reply without scheduled query")
        }
    }

    private mutating func clearMode01Readings() {
        telemetry.speed = nil
        telemetry.rpm = nil
        telemetry.fuelRateLPerHour = nil
    }

    private func fuelQuery(at now: Double, before gearAt: Double) -> (query: FuelQuery, ecu: String)? {
        // Leave room for the optional exchange before a gear round or speed expiry.
        guard now >= nextFuel, now + Self.fuelTimeout <= gearAt, let speed = telemetry.speed,
              speed.isFresh(now: now, epoch: telemetry.epoch, origin: .live, ttl: Telemetry.mode01TTL - Self.fuelTimeout),
              let ecu = speed.ecu, let query = fuelQueries[ecu],
              query != .rate || FuelRate.allowsSpeed(speed.value) else { return nil }
        return (query, ecu)
    }

    private mutating func replyToFuel(_ query: FuelQuery, ecu: String, _ payload: ELMCommandChannel.Payload, at now: Double) -> Report {
        let candidates = frames(payload).filter { $0.id == ecu }
        let command = query.rawValue
        if let page = query.capability {
            let masks = candidates.compactMap { try? StandardSpeedDecoder.supportedPIDs(base: page.base, payload: $0.payload) }
            if !masks.isEmpty {
                let supported = masks.allSatisfy { $0.contains(page.requiredPID) }
                fuelQueries[ecu] = supported ? page.next : nil
                nextFuel = now + Self.fuelPollInterval
                let pid = String(format: "%02X", page.requiredPID)
                return Report(category: "FUEL", detail: "\(command) -> PID \(pid) \(supported ? "advertised" : "absent") on speed ECU")
            }
        } else if let rate = FuelRate.decode(from: candidates) {
            telemetry.fuelRateLPerHour = Reading(rate, time: now, epoch: telemetry.epoch, origin: .live, ecu: ecu)
            nextFuel = now + Self.fuelPollInterval
            return Report(category: "FUEL", detail: "\(command) -> fuel-rate reply on speed ECU", readingsChanged: true)
        }
        nextFuel = now + Self.fuelRetryDelay
        let hadFuel = telemetry.fuelRateLPerHour != nil
        telemetry.fuelRateLPerHour = nil
        return Report(category: "FUEL", detail: "\(command) -> \(missing(payload, frames: candidates)); fuel retry in \(Self.fuelRetryDelay)s",
                      readingsChanged: hadFuel)
    }

    private mutating func rejectedSetup(_ command: String, _ payload: ELMCommandChannel.Payload, at now: Double) -> Report {
        let delay = retryInitialization(at: now)
        return Report(category: "INIT", detail: "\(command) rejected: \(missing(payload)); ELM reinit in \(delay)s",
                      status: "BLE 已连接 · ELM 配置重试", readingsChanged: true)
    }

    private func isOK(_ payload: ELMCommandChannel.Payload) -> Bool {
        guard case let .text(text) = payload else { return false }
        return text.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces).uppercased() == "OK" }
    }

    private func isUnknownCommand(_ payload: ELMCommandChannel.Payload, command: String) -> Bool {
        guard case let .text(text) = payload else { return false }
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
            .filter { !$0.isEmpty }
        return lines == ["?"] || lines == [command, "?"]
    }

    private func frames(_ payload: ELMCommandChannel.Payload) -> [ELMFrameParser.Frame] {
        guard case let .text(text) = payload else { return [] }
        return ELMFrameParser.frames(in: text)
    }

    private func missing(_ payload: ELMCommandChannel.Payload, frames candidates: [ELMFrameParser.Frame] = []) -> String {
        if let nrc = candidates.first(where: { F56GearDecoder.isNegativeResponse(payload: $0.payload) }) {
            return "ECU \(nrc.id) negative response NRC=\(String(format: "%02X", nrc.payload[2]))"
        }
        switch payload {
        case let .malformed(problem): return "malformed: \(problem)"
        case let .text(text):
            let upper = text.uppercased()
            for reason in ["NO DATA", "UNABLE TO CONNECT", "STOPPED", "CAN ERROR", "BUS ERROR", "BUFFER FULL", "SEARCHING...", "?"] {
                if upper.contains(reason) { return "adapter \(reason)" }
            }
            return candidates.isEmpty ? "no parseable ECU frame" : "\(candidates.count) ECU frame(s), no matching payload"
        }
    }
}
