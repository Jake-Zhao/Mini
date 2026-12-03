import XCTest
@testable import JakeCore

final class FuelPollTests: XCTestCase {
    // Synthetic CAN frames, with 0x20, 0x40 and 0x5E advertised in turn.
    private let page00 = "7E806410000000001\r"
    private let page20 = "7E806412000000001\r"
    private let page40 = "7E806414000000004\r"
    private let speed = "7E806410C0FA00D32\r"
    private let rate = "7E804415E012C\r" // 15 L/h at 50 km/h gives 30 L/100 km.

    func testFuelRateRequiresAllThreePagesAndMatchesTheSpeedECU() throws {
        var replay = try configuredForFuel()
        XCTAssertNil(replay.poll.telemetry.resolve(at: replay.now).fuelLPer100Km)
        let pending = try nextFuel("015E", in: &replay)
        let report = try replay.deliver("7E904415E00C8\r" + rate, to: pending, after: 0.10)
        XCTAssertTrue(report.readingsChanged)
        XCTAssertEqual(replay.poll.telemetry.fuelRateLPerHour?.value, 15)
        XCTAssertEqual(replay.poll.telemetry.resolve(at: replay.now).fuelLPer100Km, 30)
    }

    func testMissingOrDeniedCapabilityDoesNotAdvanceTheRequestedPage() throws {
        for baseReply in ["NO DATA\r", "7E806410000000000\r", "7E906410000000001\r",
                          page00 + "7E806410000000000\r"] {
            var replay = PollReplay(gearRecovery: .suspended)
            try replay.initialize(supportPage0Reply: baseReply)
            try sustainSpeed(&replay, until: replay.now + 2)
            XCTAssertNil(replay.poll.telemetry.fuelRateLPerHour)
        }

        var replay = PollReplay(gearRecovery: .suspended)
        try replay.initialize(supportPage0Reply: page00)
        let first = try nextFuel("0120", in: &replay)
        _ = try replay.deliver("7E906412000000001\r", to: first, after: 0.10)
        let retryAt = replay.now + 10
        try sustainSpeed(&replay, until: retryAt - 0.20)
        let retry = try nextFuel("0120", in: &replay)
        XCTAssertGreaterThanOrEqual(replay.now, retryAt)
        let denied = try replay.deliver("7E806412000000000\r", to: retry, after: 0.10)
        XCTAssertTrue(denied.detail.contains("PID 40 absent"))
        try sustainSpeed(&replay, until: replay.now + 11)
        XCTAssertNil(replay.poll.telemetry.resolve(at: replay.now).fuelLPer100Km)
    }

    func testDeniedFuelBitStaysDisabledEvenIfAnotherECUAdvertisesIt() throws {
        var replay = PollReplay(gearRecovery: .suspended)
        try replay.initialize(supportPage0Reply: page00 + "7E906410000000001\r")
        let page20Ticket = try nextFuel("0120", in: &replay)
        _ = try replay.deliver(page20, to: page20Ticket, after: 0.10)
        let page40Ticket = try nextFuel("0140", in: &replay)
        let response = "7E906414000000004\r7E806414000000008\r"
        let denied = try replay.deliver(response, to: page40Ticket, after: 0.10)
        XCTAssertTrue(denied.detail.contains("PID 5E absent"))
        try sustainSpeed(&replay, until: replay.now + 11)
        XCTAssertNil(replay.poll.telemetry.resolve(at: replay.now).fuelLPer100Km)
    }

    func testFuelFailureClearsOnlyTheRateAndBacksOff() throws {
        for rejected in ["NO DATA\r", "?\r", "7E8037F0112\r", "7E904415E012C\r", "7E804415EFFFF\r",
                         "7E803415E01\r", rate + "7E804415E00C8\r"] {
            var replay = try configuredForFuel()
            let first = try nextFuel("015E", in: &replay)
            _ = try replay.deliver(rate, to: first, after: 0.10)
            let pending = try nextFuel("015E", in: &replay)
            let before = replay.poll.telemetry
            let report = try replay.deliver(rejected, to: pending, after: 0.10)
            XCTAssertTrue(report.readingsChanged)
            XCTAssertNil(replay.poll.telemetry.fuelRateLPerHour)
            XCTAssertEqual(replay.poll.telemetry.speed, before.speed)
            XCTAssertEqual(replay.poll.telemetry.rpm, before.rpm)
            let retryAt = replay.now + 10
            try sustainSpeed(&replay, until: retryAt - 0.20)
            let retry = try nextFuel("015E", in: &replay)
            XCTAssertGreaterThanOrEqual(replay.now, retryAt)
            _ = try replay.deliver(rate, to: retry, after: 0.10)
            XCTAssertEqual(replay.poll.telemetry.resolve(at: replay.now).fuelLPer100Km, 30)
        }
    }

    func testFuelTimeoutDiscardsTheLateReplyAndResumesOnSameLink() throws {
        var replay = try configuredForFuel()
        let first = try nextFuel("015E", in: &replay)
        _ = try replay.deliver(rate, to: first, after: 0.10)
        let late = try nextFuel("015E", in: &replay)
        let speedBefore = replay.poll.telemetry.speed
        replay.now += 0.60
        XCTAssertTrue(replay.channel.timeout(late))
        replay.poll.promptTimedOut()
        XCTAssertNil(replay.poll.telemetry.fuelRateLPerHour)
        XCTAssertEqual(replay.poll.telemetry.speed, speedBefore)
        XCTAssertNil(replay.channel.begin("010C0D", session: replay.session))
        XCTAssertEqual(replay.channel.receive(Array((rate + ">").utf8), session: replay.session), [.drained(late)])
        let report = replay.poll.resumeAfterDrain(at: replay.now)
        XCTAssertTrue(report.detail.contains("reply after deadline, discarded"))
        XCTAssertNil(replay.poll.telemetry.fuelRateLPerHour)
        _ = try replay.exchange("010C0D", speed)
        XCTAssertEqual(replay.poll.telemetry.resolve(at: replay.now).speedKph, 50)
        XCTAssertEqual(replay.poll.telemetry.epoch, replay.session)
    }

    func testFuelYieldsToScheduledGearAndTheSingleRecheckAfterSpeed() throws {
        var replay = PollReplay()
        try replay.initialize(supportPage0Reply: page00)
        _ = try replay.exchange("010C0D", speed)
        let startedGear = replay.now
        try replay.gearRound("618F10562DA2E0503\r")
        let gearTime = try XCTUnwrap(replay.poll.telemetry.gear?.time)

        let nextGear = startedGear + OBDPollState.gearPollInterval
        replay.now = nextGear - 0.35
        _ = try replay.exchange("010C0D", speed)
        guard case .wait = replay.poll.next(at: replay.now) else {
            return XCTFail("a fuel probe must leave room for the imminent gear read")
        }
        replay.now = nextGear
        try replay.gearRound("NO DATA\r")
        XCTAssertEqual(replay.poll.telemetry.gear?.time, gearTime)

        _ = try replay.exchange("010C0D", speed)
        try replay.gearRound("618F10562DA2E0603\r")
        XCTAssertEqual(replay.poll.telemetry.resolve(at: replay.now).gear, .forward(4))
    }

    func testDeferredFuelWriteYieldsWhenSpeedBecomesDue() throws {
        var replay = PollReplay(gearRecovery: .suspended)
        try replay.initialize(supportPage0Reply: page00)
        _ = try replay.exchange("010C0D", speed)
        guard case let .write(optional) = replay.poll.next(at: replay.now, gearRecovery: replay.gearRecovery) else {
            return XCTFail("expected a fuel capability probe in the gap after speed")
        }
        XCTAssertEqual(optional.command, "0120")
        replay.now += 0.10 // The BLE write was unavailable and the probe never went out.
        _ = try replay.exchange("010C0D", speed)
        XCTAssertEqual(replay.poll.telemetry.resolve(at: replay.now).speedKph, 50)
    }

    func testSpeedSourceChangeAndLowSpeedBothDiscardThePreviousRate() throws {
        for alternateSpeed in ["7E906410C0FA00D32\r", "7E806410C0FA00D00\r", "7E806410C0FA00D09\r"] {
            var replay = try configuredForFuel()
            let ticket = try nextFuel("015E", in: &replay)
            _ = try replay.deliver(rate, to: ticket, after: 0.10)
            _ = try replay.exchange("010C0D", alternateSpeed)
            XCTAssertNil(replay.poll.telemetry.fuelRateLPerHour)
            _ = try replay.exchange("010C0D", speed)
            XCTAssertNil(replay.poll.telemetry.resolve(at: replay.now).fuelLPer100Km)
        }
    }

    private func configuredForFuel() throws -> PollReplay {
        var replay = PollReplay(gearRecovery: .suspended)
        try replay.initialize(supportPage0Reply: page00)
        let first = try nextFuel("0120", in: &replay)
        _ = try replay.deliver(page20, to: first, after: 0.10)
        let second = try nextFuel("0140", in: &replay)
        _ = try replay.deliver(page40, to: second, after: 0.10)
        return replay
    }

    private func nextFuel(_ command: String, in replay: inout PollReplay,
                          file: StaticString = #filePath, line: UInt = #line) throws -> ELMCommandChannel.Ticket {
        let deadline = replay.now + 12
        while replay.now < deadline {
            let ticket = try replay.writeNext(file: file, line: line)
            if ticket.command == command { return ticket }
            try deliverSpeed(to: ticket, in: &replay, file: file, line: line)
        }
        XCTFail("\(command) was never scheduled", file: file, line: line)
        throw PollReplay.ReplayError.noQuery
    }

    private func sustainSpeed(_ replay: inout PollReplay, until deadline: Double,
                              file: StaticString = #filePath, line: UInt = #line) throws {
        while replay.now < deadline {
            let ticket = try replay.writeNext(file: file, line: line)
            try deliverSpeed(to: ticket, in: &replay, file: file, line: line)
        }
        XCTAssertEqual(replay.poll.telemetry.resolve(at: replay.now).speedKph, 50, file: file, line: line)
    }

    private func deliverSpeed(to ticket: ELMCommandChannel.Ticket, in replay: inout PollReplay,
                              file: StaticString, line: UInt) throws {
        guard ticket.command == "010C0D" else {
            XCTFail("unexpected \(ticket.command) while servicing Mode 01", file: file, line: line)
            throw PollReplay.ReplayError.noQuery
        }
        _ = try replay.deliver(speed, to: ticket, after: 0.10, file: file, line: line)
    }
}
