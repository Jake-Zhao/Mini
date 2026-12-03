#if NAVIGATION_QA_FIXTURE
#if !DEBUG || !targetEnvironment(simulator)
#error("The navigation fixture requires its isolated Debug simulator target.")
#endif

import Foundation
import NavigationLabCore

@MainActor
final class NavigationFixture: NavigationLabProvider {
    var access = NavigationAccess(sdkAvailable: true, keyConfigured: true, consent: .undecided, location: .undetermined)
    var configurationProblem: DriveNavigationProblem? { access.configurationProblem }
    var onEvent: ((DriveNavigationEvent) -> Void)?
    var onGPSStarted: ((RouteStamp) -> Void)?
    var onAccessChanged: (() -> Void)?

    private struct Trip {
        let stamp: RouteStamp
        let startedAt: TimeInterval
        let permitGPS: () -> Bool
        var confirmed = false
    }

    private var trip: Trip?
    private var gate = RouteGuidanceGate()
    private let camera = NavigationCamera(type: 0, limitKph: 60, remainingMeters: 140, latitude: 0, longitude: 2)

    func setPrivacyConsent(_ granted: Bool) {
        access.consent = granted ? .granted : .declined
        if !granted { stop() }
        onAccessChanged?()
    }

    func requestLocation() throws {
        guard access.canRequestLocation else { throw DriveNavigationProblem.locationUnavailable }
        access.location = .precise
        onAccessChanged?()
    }

    func search(query: String, city: String) async throws -> [DriveNavigationPlace] {
        if let reason = access.searchProblem { throw reason }
        let names = ["合成上午站", "合成晚上站", "合成转向站"]
        return names.enumerated().compactMap { index, name in
            guard name.contains(query) else { return nil }
            return DriveNavigationPlace(id: "fixture-\(index)", name: name, address: "模拟器测试地点",
                                        latitude: 0, longitude: Double(index + 1))
        }
    }

    func cancelSearch() {}

    func start(to place: DriveNavigationPlace, session: UUID) throws {
        try start(to: place, session: session, permitGPS: { true })
    }

    func start(to place: DriveNavigationPlace, session: UUID, permitGPS: @escaping () -> Bool) throws {
        if let reason = access.navigationProblem { throw reason }
        guard trip == nil, place.id.hasPrefix("fixture-"), permitGPS() else {
            throw DriveNavigationProblem.navigationUnavailable
        }
        let stamp = RouteStamp(session: session, revision: 1)
        trip = Trip(stamp: stamp, startedAt: ProcessInfo.processInfo.systemUptime, permitGPS: permitGPS)
        gate.begin(stamp)
        _ = gate.install(stamp: stamp, routeUID: 1, segmentLengths: [600], linkCounts: [1], cameras: [camera])
        onEvent?(.calculating(session: session, revision: stamp.revision))
    }

    func refreshGuidance(at uptime: TimeInterval) {
        guard var trip, uptime - trip.startedAt >= 1 else { return }
        if !trip.confirmed {
            guard trip.permitGPS(), gate.confirmGPS(trip.stamp) else {
                stop()
                onEvent?(.failed(session: trip.stamp.session, reason: .navigationUnavailable))
                return
            }
            trip.confirmed = true
            self.trip = trip
            onGPSStarted?(trip.stamp)
        }
        let position = NavigationPosition(segment: 0, link: 0)
        let meters = 240 - Int((uptime - trip.startedAt).rounded(.down))
        guard meters > 0 else {
            stop()
            onEvent?(.arrived(session: trip.stamp.session))
            return
        }
        receive(.matchedFix(position, fixUptime: uptime), trip: trip, uptime: uptime)
        receive(.frame(position, icon: 3, segmentMeters: meters, routeMeters: meters + 300), trip: trip, uptime: uptime)
        receive(.lanes(background: "1|0|0|4", selected: "255|255|255|3"), trip: trip, uptime: uptime)
        receive(.roadLimit(80), trip: trip, uptime: uptime)
        receive(.cameras([camera]), trip: trip, uptime: uptime)
    }

    private func receive(_ packet: NavigationPacket, trip: Trip, uptime: TimeInterval) {
        if let event = gate.receive(stamp: trip.stamp, routeUID: 1, packet: packet, uptime: uptime) { onEvent?(event) }
    }

    func stop() { _ = stopTrip() }

    func stopTrip() -> Bool {
        trip = nil
        gate = RouteGuidanceGate()
        return true
    }
}
#endif
