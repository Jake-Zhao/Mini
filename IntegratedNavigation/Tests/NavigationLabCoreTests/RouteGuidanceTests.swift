import Foundation
import JakeCore
import XCTest
@testable import NavigationLabCore

final class RouteGuidanceTests: XCTestCase {
    func testGPSRouteReceiverAndMatchedLinkMustAgreeBeforeTurnCanPublish() {
        var route = Route()
        route.install()
        route.pair(at: 10)
        XCTAssertEqual(route.guidance, .empty)
        route.confirmGPS()
        route.send(.frame(firstLink, icon: 3, segmentMeters: 126, routeMeters: 500), at: 11)
        route.send(.matchedFix(nextLink, fixUptime: 11.1), at: 11.1)
        XCTAssertEqual(route.guidance, .empty)

        let foreign = RouteStamp(session: route.stamp.session, revision: route.stamp.revision)
        let packet = NavigationPacket.matchedFix(firstLink, fixUptime: 11.2)
        XCTAssertNil(route.gate.receive(stamp: foreign, routeUID: 1, packet: packet, uptime: 11.2))
        XCTAssertNil(route.gate.receive(stamp: route.stamp, routeUID: 2, packet: packet, uptime: 11.2))
        XCTAssertEqual(route.guidance, .empty)
        route.send(packet, at: 11.2)
        XCTAssertEqual(route.guidance, .init(maneuver: .right, distanceMeters: 126))
        route.send(.frame(firstLink, icon: 2, segmentMeters: 110, routeMeters: 484), at: 11.3)
        XCTAssertEqual(route.guidance, .init(maneuver: .left, distanceMeters: 110))
        route.send(.frame(firstLink, icon: 3, segmentMeters: 251, routeMeters: 500), at: 11.4)
        XCTAssertEqual(route.guidance, .empty)
    }

    func testHintsRequireFreshMatchingSamplesAndDoNotCrossALinkTransition() {
        var route = Route()
        route.installAndConfirm()
        route.pair(at: 10)
        route.send(.roadLimit(80), at: 10.2)
        route.send(.lanes(background: "1|0|0|4", selected: "255|255|255|3"), at: 10.3)
        XCTAssertEqual(route.guidance, .init(maneuver: .right, distanceMeters: 180))
        route.send(.frame(firstLink, icon: 3, segmentMeters: 170, routeMeters: 490), at: 10.9)
        route.send(.matchedFix(firstLink, fixUptime: 10.1), at: 11)
        XCTAssertNil(route.guidance.roadLimitKph) // Received late, but measured before the limit callback.
        route.send(.matchedFix(firstLink, fixUptime: 11.1), at: 11.1)
        XCTAssertEqual(route.guidance.roadLimitKph, 80)
        XCTAssertEqual(route.guidance.lanes.map(\.recommended), [[], [], [], [.right]])
        XCTAssertEqual(route.guidance.lanes.last?.allowed, [.straight, .right])
        route.send(.roadLimit(60), at: 11.2)
        XCTAssertNil(route.guidance.roadLimitKph)
        route.send(.frame(nextLink, icon: 3, segmentMeters: 150, routeMeters: 470), at: 11.3)
        XCTAssertEqual(route.guidance, .empty)
        route.send(.matchedFix(nextLink, fixUptime: 11.4), at: 11.4)
        XCTAssertEqual(route.guidance, .init(maneuver: .right, distanceMeters: 150))
        route.send(.roadLimit(60), at: 11.5)
        route.pair(nextLink, at: 12)
        XCTAssertEqual(route.guidance.roadLimitKph, 60)
        route.send(.roadLimit(0), at: 12.2)
        XCTAssertNil(route.guidance.roadLimitKph)
        route.send(.locationUnavailable, at: 12.3)
        XCTAssertEqual(route.guidance, .empty)
    }

    func testLaneHideAndAmbiguousUnsupportedMalformedOrConflictingLanesClearEntireStrip() {
        let rejected = [
            ("1|0|4", "255|3"), ("1|21|4", "255|255|3"), ("1|0|4", "255|3|3"),
            ("1|0|4", "255|255|4"), ("1|0|4", "255|255|255"), ("1|0|4|", "255|255|3|"),
            ("1|0|4|4|4|4|4", "255|255|3|255|255|255|255"), ("1|0|4", "1|255|255")
        ]
        for (background, selected) in rejected {
            var route = Route()
            route.installAndConfirm()
            route.pair(at: 10)
            route.send(.lanes(background: "1|0|4", selected: "255|255|3"), at: 10.2)
            route.pair(at: 11)
            XCTAssertEqual(route.guidance.lanes.count, 3)
            route.send(.lanes(background: background, selected: selected), at: 11.2)
            route.pair(at: 12)
            XCTAssertEqual(route.guidance, .init(maneuver: .right, distanceMeters: 180))
        }
        var route = Route()
        route.installAndConfirm()
        route.pair(at: 10)
        route.send(.lanes(background: "4", selected: "3"), at: 10.2)
        route.pair(at: 11)
        XCTAssertEqual(route.guidance.lanes.count, 1)
        route.send(.hideLanes, at: 11.2)
        XCTAssertTrue(route.guidance.lanes.isEmpty)
    }

    func testCameraUsesSeparateSpeedLimitAndOnlyAcceptsUniqueFixedForwardRouteEntries() throws {
        let target = camera(distance: 100)
        let next = camera(longitude: 2, speed: 70, distance: 120)
        var route = Route()
        route.installAndConfirm(cameras: [target, next, camera(longitude: 3, type: 8)])
        route.pair(at: 10)
        route.send(.roadLimit(90), at: 10.2)
        route.send(.cameras([camera(longitude: 4, distance: 30), camera(longitude: 3, type: 8), next, target]), at: 10.3)
        route.pair(at: 11, routeMeters: 485)
        XCTAssertEqual(route.guidance.roadLimitKph, 90)
        XCTAssertEqual(route.guidance.cameraLimitKph, 60)
        let id = try XCTUnwrap(route.guidance.cameraID)
        XCTAssertNotNil(UUID(uuidString: id))

        route.send(.cameras([camera(distance: 70)]), at: 11.5)
        route.pair(at: 12, routeMeters: 460)
        XCTAssertEqual(route.guidance.cameraID, id)
        route.send(.roadLimit(0), at: 12.2)
        XCTAssertNil(route.guidance.roadLimitKph)
        XCTAssertEqual(route.guidance.cameraLimitKph, 60)

        route.pair(at: 12.5, routeMeters: 399)
        XCTAssertNil(route.guidance.cameraID)
        route.send(.cameras([camera(distance: 30)]), at: 12.7)
        route.pair(at: 13, routeMeters: 390)
        XCTAssertNil(route.guidance.cameraID) // The route has already reached the previous pass point.
    }

    func testCameraRejectsNoPositiveRemainingDistanceOffRouteUnsupportedAndAmbiguousCandidates() {
        let original = camera()
        let other = camera(longitude: 2)
        var route = Route()
        route.installAndConfirm(cameras: [original, other, camera(longitude: 3), camera(longitude: 3)])
        route.pair(at: 10)
        route.send(.cameras([original, other]), at: 10.2) // Equal distances are ambiguous.
        route.pair(at: 11)
        XCTAssertNil(route.guidance.cameraID)
        route.send(.cameras([
            camera(distance: -1), camera(distance: 0), camera(distance: 501), camera(type: 10), camera(speed: 0),
            camera(longitude: 3), camera(longitude: 4)
        ]), at: 11.2)
        route.pair(at: 12)
        XCTAssertNil(route.guidance.cameraID)
    }

    func testCameraIdentitySurvivesRevisionButNotSessionAndStalePacketsCannotRestoreGuidance() throws {
        var route = Route()
        let target = camera()
        route.installAndConfirm(cameras: [target])
        route.pair(at: 10)
        route.send(.cameras([target]), at: 10.2)
        route.pair(at: 11)
        let firstID = try XCTUnwrap(route.guidance.cameraID)
        let previous = route.stamp
        route.start(RouteStamp(session: previous.session, revision: 2), cameras: [target])
        let late = NavigationPacket.matchedFix(firstLink, fixUptime: 12)
        XCTAssertNil(route.gate.receive(stamp: previous, routeUID: 1, packet: late, uptime: 12))
        route.pair(at: 12)
        route.send(.cameras([target]), at: 12.2)
        route.pair(at: 13)
        XCTAssertEqual(route.guidance.cameraID, firstID)
        route.start(RouteStamp(session: UUID(), revision: 1), cameras: [target])
        route.pair(at: 14)
        route.send(.cameras([target]), at: 14.2)
        route.pair(at: 15)
        XCTAssertNotNil(route.guidance.cameraID)
        XCTAssertNotEqual(route.guidance.cameraID, firstID)
        route.refresh(at: 18.2)
        XCTAssertEqual(route.guidance, .empty)
        route.send(.matchedFix(firstLink, fixUptime: 15.2), at: 15.2, deliveredAt: 18.4)
        route.send(.frame(firstLink, icon: 3, segmentMeters: 100, routeMeters: 430), at: 15.3, deliveredAt: 18.5)
        XCTAssertEqual(route.guidance, .empty)
        route.gate.retireGeneration()
        route.pair(at: 19)
        XCTAssertEqual(route.guidance, .empty)
    }
}

private let firstLink = NavigationPosition(segment: 0, link: 0)
private let nextLink = NavigationPosition(segment: 0, link: 1)

private func camera(longitude: Double = 1, type: Int = 0, speed: Int = 60, distance: Int = 100) -> NavigationCamera {
    .init(type: type, limitKph: speed, remainingMeters: distance, latitude: 0, longitude: longitude)
}

private struct Route {
    var stamp = RouteStamp(session: UUID(), revision: 1)
    var gate = RouteGuidanceGate()
    var guidance = WhiteBladeGuidance.empty

    mutating func install(cameras: [NavigationCamera] = []) {
        gate.begin(stamp)
        XCTAssertTrue(gate.install(stamp: stamp, routeUID: 1, segmentLengths: [250], linkCounts: [2], cameras: cameras))
    }

    mutating func confirmGPS() { XCTAssertTrue(gate.confirmGPS(stamp)) }

    mutating func installAndConfirm(cameras: [NavigationCamera] = []) {
        install(cameras: cameras)
        confirmGPS()
    }

    mutating func start(_ stamp: RouteStamp, cameras: [NavigationCamera]) {
        self.stamp = stamp
        guidance = .empty
        installAndConfirm(cameras: cameras)
    }

    mutating func pair(_ position: NavigationPosition = firstLink, at time: TimeInterval, routeMeters: Int = 500) {
        send(.matchedFix(position, fixUptime: time), at: time)
        send(.frame(position, icon: 3, segmentMeters: 180, routeMeters: routeMeters), at: time + 0.01)
    }

    mutating func send(_ packet: NavigationPacket, at time: TimeInterval, deliveredAt: TimeInterval? = nil) {
        let event = gate.receive(stamp: stamp, routeUID: 1, packet: packet, uptime: time, deliveredAt: deliveredAt)
        consume(event)
    }

    mutating func refresh(at time: TimeInterval) {
        let event = gate.refresh(at: time)
        consume(event)
    }

    private mutating func consume(_ event: DriveNavigationEvent?) {
        switch event {
        case let .progress(_, _, snapshot): guidance = snapshot
        case .guidanceUnavailable: guidance = .empty
        default: break
        }
    }
}
