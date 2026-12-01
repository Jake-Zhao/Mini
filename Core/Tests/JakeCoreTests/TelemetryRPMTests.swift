import XCTest
@testable import JakeCore

final class TelemetryRPMTests: XCTestCase {
    func make(rpm: Double?, at time: Double = 10) -> Telemetry {
        Telemetry(epoch: 2, origin: .live,
                  speed: Reading(56, time: time, epoch: 2, origin: .live),
                  gear: Reading(.forward(6), time: time, epoch: 2, origin: .live),
                  rpm: rpm.map { Reading($0, time: time, epoch: 2, origin: .live) })
    }
    func testFreshRPM() {
        XCTAssertEqual(make(rpm: 1296.5).resolve(at: 10.2).rpmText, "1297")
        XCTAssertEqual(make(rpm: 1296.5).resolve(at: 10.2).rpm, 1296.5)
    }
    func testStaleRPMHidden() { XCTAssertNil(make(rpm: 1296.5).resolve(at: 11.51).rpm) }
    func testMissingRPMIsDash() { XCTAssertEqual(make(rpm: nil).resolve(at: 10).rpmText, "-") }
    func testImplausibleRPMRejected() {
        for v in [Double.nan, -1.0, 10001.0] { XCTAssertNil(make(rpm: v).resolve(at: 10).rpm, "\(v)") }
    }
}
