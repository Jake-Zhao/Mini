import XCTest
@testable import JakeCore

final class FuelTelemetryTests: XCTestCase {
    func testBothInputsMustBeFreshAndFromTheSameLiveECUAndEpoch() {
        var telemetry = sample()
        XCTAssertEqual(telemetry.resolve(at: 11.5).fuelLPer100Km, 24)
        XCTAssertNil(telemetry.resolve(at: 11.501).fuelLPer100Km)
        XCTAssertNil(telemetry.resolve(at: 9.99).fuelLPer100Km)

        telemetry.speed?.time = 10.5
        XCTAssertNil(telemetry.resolve(at: 11.6).fuelLPer100Km, "fresh speed cannot renew fuel")
        telemetry = sample()
        telemetry.fuelRateLPerHour?.time = 10.5
        XCTAssertNil(telemetry.resolve(at: 11.6).fuelLPer100Km, "fresh fuel cannot renew speed")
        telemetry = sample()
        telemetry.fuelRateLPerHour?.epoch = 1
        XCTAssertNil(telemetry.resolve(at: 10).fuelLPer100Km)
        telemetry = sample()
        telemetry.speed?.epoch = 1
        XCTAssertNil(telemetry.resolve(at: 10).fuelLPer100Km)

        for ecu in ["7E9", nil] {
            telemetry = sample(rateECU: ecu)
            XCTAssertNil(telemetry.resolve(at: 10).fuelLPer100Km)
        }
        telemetry = sample()
        telemetry.fuelRateLPerHour?.origin = .replay
        XCTAssertNil(telemetry.resolve(at: 10).fuelLPer100Km)
    }

    func testNoDemoEstimateOrMissingValueSentinel() {
        for origin in [Origin.demo, .replay] {
            XCTAssertNil(sample(origin: origin).resolve(at: 10).fuelLPer100Km)
        }
        var telemetry = sample()
        telemetry.fuelRateLPerHour = nil
        XCTAssertNil(telemetry.resolve(at: 10).fuelLPer100Km)
        telemetry = sample(rate: 0)
        XCTAssertEqual(telemetry.resolve(at: 10).fuelLPer100Km, 0, "a verified zero rate is a real measurement")
        telemetry.fuelRateLPerHour?.quality = .unavailable
        XCTAssertNil(telemetry.resolve(at: 10).fuelLPer100Km)
    }

    func testLowSpeedAndImplausibleOrNonFiniteValuesStayHidden() {
        for speed in [0, 9, -1, 256, Double.nan, Double.infinity] {
            XCTAssertNil(sample(speed: speed).resolve(at: 10).fuelLPer100Km)
        }
        for rate in [-1, 100.05, Double.nan, Double.infinity] {
            XCTAssertNil(sample(rate: rate).resolve(at: 10).fuelLPer100Km)
        }
        XCTAssertEqual(sample(speed: 10, rate: 20).resolve(at: 10).fuelLPer100Km, 200)
        XCTAssertNil(sample(speed: 10, rate: 20.05).resolve(at: 10).fuelLPer100Km)
    }

    private func sample(speed: Double = 50, rate: Double = 12, rateECU: String? = "7E8", origin: Origin = .live) -> Telemetry {
        var telemetry = Telemetry(epoch: 2, origin: origin,
                                  speed: Reading(speed, time: 10, epoch: 2, origin: origin, ecu: "7E8"))
        telemetry.fuelRateLPerHour = Reading(rate, time: 10, epoch: 2, origin: origin, ecu: rateECU)
        return telemetry
    }
}
