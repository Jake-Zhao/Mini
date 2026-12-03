import XCTest
@testable import JakeCore

final class WhiteBladeDemoRouteTests: XCTestCase {
    func testStartsSimulatedWithTurnDistanceLimitAndCameraAhead() {
        let guidance = WhiteBladeDemoRoute().guidance
        XCTAssertTrue(guidance.isSimulated)
        XCTAssertEqual(guidance.maneuver, .right)
        XCTAssertEqual(guidance.distanceMeters, 620)
        XCTAssertEqual(guidance.roadLimitKph, 60)
        XCTAssertEqual(guidance.cameraLimitKph, 60)
        XCTAssertEqual(guidance.cameraID, "demo-0-0")
        XCTAssertTrue(guidance.lanes.isEmpty, "Lanes appear only near the junction")
    }

    func testStoppedOrUnknownSpeedHoldsThePosition() {
        var route = WhiteBladeDemoRoute()
        for speed in [nil, 0, -10, 256, .nan, .infinity] as [Double?] {
            route.advance(speedKph: speed, seconds: 0.5)
        }
        for seconds in [0, -1, .nan, .infinity] as [Double] {
            route.advance(speedKph: 72, seconds: seconds)
        }
        XCTAssertEqual(route, WhiteBladeDemoRoute())
    }

    func testIntegratesMetresPerSecondAndCapsLongFrameGaps() {
        var route = WhiteBladeDemoRoute()
        route.advance(speedKph: 72, seconds: 0.5) // 20 m/s
        XCTAssertEqual(route.guidance.distanceMeters, 610)
        route.advance(speedKph: 72, seconds: 30)
        XCTAssertEqual(route.guidance.distanceMeters, 600, "A paused frame advances at most one capped step")
        route.advance(speedKph: 36, seconds: 0.1) // 1 m
        XCTAssertEqual(route.guidance.distanceMeters, 600, "The readout moves in 10 m steps")
        drive(&route, meters: 9)
        XCTAssertEqual(route.guidance.distanceMeters, 590)
    }

    func testLanesAndCameraFollowTheirWindows() {
        var route = WhiteBladeDemoRoute()
        drive(&route, meters: 319) // 301 m remaining
        XCTAssertTrue(route.guidance.lanes.isEmpty)
        XCTAssertEqual(route.guidance.distanceMeters, 310)
        drive(&route, meters: 1)
        let near = route.guidance
        XCTAssertEqual(near.distanceMeters, 300)
        XCTAssertEqual(near.lanes.count, 4)
        XCTAssertEqual(near.lanes.last?.recommended, [.right])
        XCTAssertEqual(near.cameraLimitKph, 60)
        drive(&route, meters: 120) // camera point at 180 m remaining
        XCTAssertNil(route.guidance.cameraLimitKph, "A passed camera is withdrawn")
        XCTAssertEqual(route.guidance.roadLimitKph, 60, "The road limit stays independent")
    }

    func testRolloverCarriesDistanceAndEachLapIsANewCameraEvent() {
        var route = WhiteBladeDemoRoute()
        drive(&route, meters: 625)
        XCTAssertEqual(route.leg, 1)
        XCTAssertEqual(route.guidance.maneuver, .keepLeft)
        XCTAssertEqual(route.guidance.distanceMeters, 900)

        var lap = WhiteBladeDemoRoute()
        drive(&lap, meters: WhiteBladeDemoRoute.lapMeters)
        XCTAssertEqual(lap.lap, 1)
        XCTAssertEqual(lap.leg, 0)
        XCTAssertEqual(lap.guidance.distanceMeters, 620)
        XCTAssertEqual(lap.guidance.cameraID, "demo-1-0")
        lap.reset()
        XCTAssertEqual(lap, WhiteBladeDemoRoute())
    }

    func testEveryLegProducesValidGuidanceAndCoversEveryManeuver() {
        var seen = Set<WhiteBladeManeuver>()
        var lanesSeen = false
        var route = WhiteBladeDemoRoute()
        while route.lap == 0 {
            let guidance = route.guidance
            XCTAssertTrue(guidance.isSimulated)
            XCTAssertNotNil(guidance.maneuver)
            XCTAssertNotNil(guidance.distanceMeters)
            XCTAssertNotNil(guidance.roadLimitKph)
            if let maneuver = guidance.maneuver { seen.insert(maneuver) }
            lanesSeen = lanesSeen || !guidance.lanes.isEmpty
            route.advance(speedKph: 180, seconds: 0.5) // 25 m
        }
        XCTAssertEqual(seen, Set(WhiteBladeManeuver.allCases))
        XCTAssertTrue(lanesSeen)
        for leg in WhiteBladeDemoRoute.legs where !leg.lanes.isEmpty {
            XCTAssertEqual(WhiteBladeGuidance(lanes: leg.lanes).lanes, leg.lanes, "Sanitizing must keep every scripted lane set")
        }
    }

    func testDemoSpeedOverASimulatedCameraArmsTheWarning() {
        let guidance = WhiteBladeDemoRoute().guidance
        XCTAssertNotNil(WhiteBladeCameraWarning.Event(readout: .init(demo: 72, gear: .forward(4)), guidance: guidance))
        XCTAssertNil(WhiteBladeCameraWarning.Event(readout: .init(demo: 55, gear: .forward(4)), guidance: guidance))
        let live = WindshieldHUDReadout(live: .init(speedKph: 72, gear: .drive, brake: .unknown, origin: .live))
        XCTAssertNil(WhiteBladeCameraWarning.Event(readout: live, guidance: guidance))
    }

    private func drive(_ route: inout WhiteBladeDemoRoute, meters: Double) {
        // 36 km/h for 0.1 s is exactly 1 m per step.
        for _ in 0..<Int(meters.rounded()) { route.advance(speedKph: 36, seconds: 0.1) }
    }
}
