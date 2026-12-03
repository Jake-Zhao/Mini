import XCTest
@testable import JakeCore

final class WhiteBladeGuidanceTests: XCTestCase {
    func testTurnAndDistanceAreAPairIncludingZeroMeters() {
        XCTAssertEqual(WhiteBladeGuidance(maneuver: .right), .empty)
        XCTAssertEqual(WhiteBladeGuidance(distanceMeters: 240), .empty)
        XCTAssertEqual(WhiteBladeGuidance(maneuver: .straight, distanceMeters: -1), .empty)
        XCTAssertEqual(WhiteBladeGuidance(maneuver: .right, distanceMeters: 0).distanceMeters, 0)
    }
    func testLaneOrderAndUnselectedAlternativesArePreserved() {
        let lanes = [WhiteBladeLane(allowed: [.left], recommended: []),
                     WhiteBladeLane(allowed: [.straight, .right], recommended: [.right])]
        XCTAssertEqual(WhiteBladeGuidance(lanes: lanes).lanes, lanes)
        let invalid = WhiteBladeLane(allowed: [.left], recommended: [.right])
        XCTAssertTrue(WhiteBladeGuidance(lanes: lanes + [invalid]).lanes.isEmpty)
        XCTAssertTrue(WhiteBladeGuidance(lanes: [lanes[0]]).lanes.isEmpty)
        XCTAssertTrue(WhiteBladeGuidance(lanes: Array(repeating: lanes[1], count: 7)).lanes.isEmpty)
    }
    func testRoadSignAndCameraThresholdAreIndependent() {
        let sign = WhiteBladeGuidance(roadLimitKph: 60)
        XCTAssertNil(sign.cameraLimitKph)
        XCTAssertEqual(WhiteBladeGuidance(roadLimitKph: 0, cameraLimitKph: -2, cameraID: "1"), .empty)
        XCTAssertEqual(WhiteBladeGuidance(cameraLimitKph: 60, cameraID: ""), .empty)
        let camera = WhiteBladeGuidance(cameraLimitKph: 50, cameraID: "session-event-1")
        XCTAssertNil(camera.roadLimitKph)
        XCTAssertEqual(camera.cameraLimitKph, 50)
    }
}
