import Foundation
import JakeCore
import XCTest
@testable import NavigationLabCore

final class CockpitNavigationTests: XCTestCase {
    @MainActor
    func testManualSelectionAndGPSGatingFollowCockpitContextWithoutRestartOnDisplaySwitch() async throws {
        let store = try testStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let provider = HostProvider()
        let model = NavigationLabModel(provider: provider, presets: .init([:]), store: store.value)
        var updates: [WhiteBladeGuidance] = []
        model.onGuidanceChanged = { updates.append($0) }

        model.update(active: true, live: false)
        model.setPrivacyConsent(true)
        await model.search()
        XCTAssertEqual(provider.consentCalls, [])
        XCTAssertEqual(provider.searches, 0)
        model.update(active: true, live: true)
        model.setPrivacyConsent(true)
        XCTAssertEqual(provider.consentCalls, [true])
        model.query = "合成测试站"
        await model.search()
        let place = try XCTUnwrap(model.results.first)
        model.select(place)
        model.confirmSelection()
        XCTAssertEqual(provider.starts, 0)
        provider.setLocation(.approximate)
        XCTAssertFalse(model.canConfirm)
        provider.setLocation(.precise)
        model.confirmSelection()
        XCTAssertEqual(provider.starts, 1)
        XCTAssertEqual(model.run.phase, .calculating)
        let stamp = try XCTUnwrap(provider.stamp)
        let frame = WhiteBladeGuidance(maneuver: .right, distanceMeters: 140, roadLimitKph: 80)
        provider.progress(stamp: stamp, guidance: frame)
        XCTAssertTrue(updates.isEmpty)
        provider.confirmGPS()
        provider.progress(stamp: stamp, guidance: frame)
        XCTAssertEqual(updates, [frame])

        // Display changes leave scene activity and LIVE unchanged, even when opening the control sheet.
        model.update(active: true, live: true)
        model.setControlsVisible(true)
        model.setControlsVisible(false)
        XCTAssertEqual(model.run.guidance, frame)
        XCTAssertEqual(provider.starts, 1)
        XCTAssertEqual(provider.stops, 0)
        model.update(active: true, live: false)
        XCTAssertEqual(updates, [frame, .empty])
        XCTAssertEqual(provider.stops, 1)
        XCTAssertEqual(provider.consentCalls, [true, false])
        provider.progress(stamp: stamp, guidance: frame)
        model.update(active: true, live: true)
        XCTAssertEqual(provider.starts, 1)
        XCTAssertEqual(model.run.guidance, .empty)
    }

    @MainActor
    func testColdLaunchCommuteBlocksDuringControlsAndOnlyAttemptsOnceAcrossModelLifetimes() async throws {
        let store = try testStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-07T00:40:00Z"))
        let first = HostProvider(location: .precise)
        let setup = NavigationLabModel(provider: first, presets: .init([:]), store: store.value, now: { date })
        setup.setControlsVisible(true)
        setup.update(active: true, live: true)
        setup.setPrivacyConsent(true)
        for slot in CommuteSlot.allCases {
            setup.query = "合成测试站"
            await setup.search(slot: slot)
            setup.select(try XCTUnwrap(setup.results.first))
            setup.confirmSelection()
            XCTAssertTrue(setup.isConfirmed(slot))
        }
        setup.setSmartEnabled(true)
        setup.tick()
        XCTAssertEqual(first.starts, 0)
        setup.update(active: false, live: true)

        let next = HostProvider(location: .precise)
        let opened = NavigationLabModel(provider: next, presets: .init([:]), store: store.value, now: { date })
        opened.update(active: true, live: false)
        XCTAssertEqual(next.starts, 0)
        opened.setControlsVisible(true)
        opened.update(active: true, live: true)
        opened.tick()
        XCTAssertEqual(next.starts, 0)
        opened.setControlsVisible(false)
        opened.tick()
        XCTAssertEqual(next.starts, 1)
        XCTAssertTrue(next.permitGPS?() == true)
        opened.setControlsVisible(true)
        XCTAssertFalse(next.permitGPS?() ?? true)
        opened.setControlsVisible(false)
        next.confirmGPS()
        opened.setControlsVisible(true)
        XCTAssertTrue(next.permitGPS?() == true)
        XCTAssertEqual(next.stops, 0)
        opened.setControlsVisible(false)
        let queuedPermission = next.permitGPS
        opened.cancelNavigation()
        XCTAssertFalse(queuedPermission?() ?? true)
        XCTAssertEqual(next.stops, 1)
        opened.update(active: false, live: true)
        opened.update(active: true, live: true)
        XCTAssertEqual(next.starts, 1)

        let third = HostProvider(location: .precise)
        let newProcess = NavigationLabModel(provider: third, presets: .init([:]), store: store.value, now: { date })
        newProcess.update(active: true, live: true)
        XCTAssertEqual(third.starts, 0)
        XCTAssertTrue(newProcess.smartEnabled)
    }

    @MainActor
    func testNoKeyOrRevokedPreciseLocationCannotActivateProvider() async throws {
        let store = try testStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let noKey = HostProvider(key: false, location: .precise)
        let unconfigured = NavigationLabModel(provider: noKey, presets: .init([:]), store: store.value)
        unconfigured.update(active: true, live: true)
        unconfigured.setPrivacyConsent(true)
        unconfigured.requestLocation()
        unconfigured.query = "合成测试站"
        await unconfigured.search()
        XCTAssertEqual(noKey.consentCalls, [])
        XCTAssertEqual(noKey.locationRequests, 0)
        XCTAssertEqual(noKey.searches, 0)
        XCTAssertEqual(unconfigured.run.guidance, .empty)

        let provider = HostProvider(location: .precise)
        let model = NavigationLabModel(provider: provider, presets: .init([:]), store: store.value)
        model.update(active: true, live: true)
        model.setPrivacyConsent(true)
        model.query = "合成测试站"
        await model.search()
        model.select(try XCTUnwrap(model.results.first))
        model.confirmSelection()
        let stamp = try XCTUnwrap(provider.stamp)
        provider.confirmGPS()
        provider.progress(stamp: stamp, guidance: .init(maneuver: .right, distanceMeters: 140))
        XCTAssertEqual(model.run.guidance.maneuver, .right)
        provider.setLocation(.denied)
        XCTAssertEqual(provider.stops, 1)
        XCTAssertEqual(model.run.guidance, .empty)
        provider.progress(stamp: stamp, guidance: .init(maneuver: .right, distanceMeters: 90))
        XCTAssertEqual(model.run.guidance, .empty)
    }

    private func testStore() throws -> (directory: URL, value: LocalCommuteStore) {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return (directory, LocalCommuteStore(directory: directory))
    }
}

@MainActor
private final class HostProvider: NavigationLabProvider {
    var access: NavigationAccess
    var configurationProblem: DriveNavigationProblem? { access.configurationProblem }
    var onEvent: ((DriveNavigationEvent) -> Void)?
    var onGPSStarted: ((RouteStamp) -> Void)?
    var onAccessChanged: (() -> Void)?
    private(set) var searches = 0
    private(set) var locationRequests = 0
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var consentCalls: [Bool] = []
    private(set) var stamp: RouteStamp?
    private(set) var permitGPS: (() -> Bool)?

    init(key: Bool = true, location: LocationAccess = .undetermined) {
        access = .init(sdkAvailable: true, keyConfigured: key, consent: .undecided, location: location)
    }

    func setPrivacyConsent(_ granted: Bool) { consentCalls.append(granted); access.consent = granted ? .granted : .declined }
    func requestLocation() throws { locationRequests += 1 }
    func setLocation(_ value: LocationAccess) { access.location = value; onAccessChanged?() }
    func search(query: String, city: String) async throws -> [DriveNavigationPlace] {
        searches += 1
        return [.init(id: "host-fixture", name: "合成测试站", address: "合成地点", latitude: 0, longitude: 1)]
    }
    func cancelSearch() {}
    func start(to place: DriveNavigationPlace, session: UUID) throws { try start(to: place, session: session, permitGPS: { true }) }
    func start(to place: DriveNavigationPlace, session: UUID, permitGPS: @escaping () -> Bool) throws {
        starts += 1
        self.permitGPS = permitGPS
        let stamp = RouteStamp(session: session, revision: 1)
        self.stamp = stamp
        onEvent?(.calculating(session: stamp.session, revision: stamp.revision))
    }
    func confirmGPS() { if let stamp, permitGPS?() == true { onGPSStarted?(stamp) } }
    func progress(stamp: RouteStamp, guidance: WhiteBladeGuidance) {
        onEvent?(.progress(session: stamp.session, revision: stamp.revision, guidance: guidance))
    }
    func refreshGuidance(at uptime: TimeInterval) {}
    func stop() { _ = stopTrip() }
    func stopTrip() -> Bool { stops += 1; return true }
}
