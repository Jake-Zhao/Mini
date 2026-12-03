#if AMAP_INTEGRATED
import CoreLocation
import Foundation
import NavigationLabCore
import UIKit

@MainActor
final class AMapProvider: NSObject, NavigationLabProvider, CLLocationManagerDelegate {
    private let key: String
    private let resourcesPresent: Bool
    private var consent: PrivacyConsent = .undecided
    private var location: CLLocationManager?
    private var sdkInitialized = false
    private var searchTask: MiniAMapSearchTask?
    private var run: MiniAMapRouteRun?
    private var timeout: Task<Void, Never>?
    private var stamp: RouteStamp?
    private var gate = RouteGuidanceGate()

    private struct Trip {
        let id: UUID
        let poiID: String
        let permitGPS: () -> Bool
        var generation: UInt64 = 0
    }
    private var trip: Trip?

    var onEvent: ((DriveNavigationEvent) -> Void)?
    var onGPSStarted: ((RouteStamp) -> Void)?
    var onAccessChanged: (() -> Void)?

    init(key: String, bundle: Bundle = .main) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.key = trimmed.contains("$(") || trimmed.contains("${") ? "" : trimmed
        resourcesPresent = bundle.bundleIdentifier == "local.mini.navigationlab"
            && ["AMap", "AMapNavi", "AMapSearch"].allSatisfy {
                bundle.url(forResource: $0, withExtension: "bundle") != nil
            }
        super.init()
    }

    var access: NavigationAccess {
        NavigationAccess(sdkAvailable: resourcesPresent, keyConfigured: !key.isEmpty,
                         consent: consent, location: currentLocationAccess)
    }

    var configurationProblem: DriveNavigationProblem? { access.configurationProblem }

    func setPrivacyConsent(_ granted: Bool) {
        consent = granted ? .granted : .declined
        if granted && configurationProblem == nil {
            // Reading OS authorization does not ask for permission or start location updates.
            if location == nil {
                let manager = CLLocationManager()
                location = manager
                manager.delegate = self
            }
        } else {
            cancelSearch()
            stop()
            location?.delegate = nil
            location = nil
            if sdkInitialized { MiniAMapRevoke(); sdkInitialized = false }
        }
        onAccessChanged?()
    }

    func requestLocation() throws {
        if let problem = access.searchProblem { throw problem }
        guard access.canRequestLocation, let location else { throw DriveNavigationProblem.locationUnavailable }
        location.requestWhenInUseAuthorization()
    }

    private var currentLocationAccess: LocationAccess {
        guard let location else { return .undetermined }
        switch location.authorizationStatus {
        case .notDetermined: return .undetermined
        case .denied: return .denied
        case .restricted: return .restricted
        case .authorizedAlways, .authorizedWhenInUse:
            return location.accuracyAuthorization == .fullAccuracy ? .precise : .approximate
        @unknown default: return .restricted
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let stamp = self.stamp, self.access.navigationProblem != nil {
                self.fail(stamp, reason: .locationUnavailable)
            }
            self.onAccessChanged?()
        }
    }

    private func initializeSDKIfNeeded() throws {
        if let problem = access.searchProblem { throw problem }
        guard !sdkInitialized else { return }
        guard MiniAMapEnable(key) else { throw DriveNavigationProblem.sdkUnavailable }
        sdkInitialized = true
    }

    func search(query: String, city: String) async throws -> [DriveNavigationPlace] {
        if let problem = access.searchProblem { throw problem }
        guard !query.isEmpty, !city.isEmpty, !query.contains("|") else { throw DriveNavigationProblem.searchFailed }
        try initializeSDKIfNeeded()
        cancelSearch()
        let operation = MiniAMapSearchTask()
        searchTask = operation
        return try await withCheckedThrowingContinuation { continuation in
            operation.run(query: query, city: city) { [weak self, weak operation] results in
                guard let self, let operation, self.searchTask === operation else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.searchTask = nil
                guard let results else { continuation.resume(throwing: DriveNavigationProblem.searchFailed); return }
                let places = results.map {
                    DriveNavigationPlace(id: $0.poiID, name: $0.name, address: $0.address,
                                         latitude: $0.latitude, longitude: $0.longitude)
                }.filter(\.isUsable)
                let grouped = Dictionary(grouping: places, by: \.id)
                var seen: Set<String> = []
                continuation.resume(returning: places.filter { place in
                    seen.insert(place.id).inserted && grouped[place.id]?.allSatisfy { $0 == place } == true
                })
            }
        }
    }

    func cancelSearch() {
        let cancelled = searchTask
        searchTask = nil
        cancelled?.cancel()
    }

    func start(to place: DriveNavigationPlace, session: UUID) throws {
        try start(to: place, session: session, permitGPS: { true })
    }

    func start(to place: DriveNavigationPlace, session: UUID, permitGPS: @escaping () -> Bool) throws {
        if let problem = access.navigationProblem { throw problem }
        guard place.isUsable, trip == nil, permitGPS() else { throw DriveNavigationProblem.navigationUnavailable }
        try initializeSDKIfNeeded()
        trip = Trip(id: session, poiID: place.id, permitGPS: permitGPS)
        do { try openGeneration() } catch { stop(); throw error }
    }

    func stop() { _ = stopTrip() }

    @discardableResult
    func stopTrip() -> Bool {
        trip = nil
        gate = RouteGuidanceGate()
        return retireGeneration()
    }

    func refreshGuidance(at uptime: TimeInterval) {
        if let event = gate.refresh(at: uptime) { onEvent?(event) }
    }

    private func retireGeneration() -> Bool {
        stamp = nil
        timeout?.cancel()
        timeout = nil
        gate.retireGeneration()
        let old = run
        run = nil
        return old?.retire() ?? true
    }

    private func mayStartGPS(_ stamp: RouteStamp) -> Bool {
        self.stamp == stamp && access.navigationProblem == nil && UIApplication.shared.applicationState == .active
            && trip?.permitGPS() == true
    }

    private func openGeneration() throws {
        guard var trip, trip.permitGPS() else { throw DriveNavigationProblem.navigationUnavailable }
        if let problem = access.navigationProblem { throw problem }
        trip.generation += 1
        self.trip = trip
        let stamp = RouteStamp(session: trip.id, revision: trip.generation)
        self.stamp = stamp
        gate.begin(stamp)
        let receiver = MiniAMapRouteRun(canStart: { [weak self] in
            self?.mayStartGPS(stamp) == true
        }, prepared: { [weak self] uid, lengths, links, cameras in
            guard let self, self.stamp == stamp else { return false }
            return self.gate.install(stamp: stamp, routeUID: uid, segmentLengths: lengths.map(\.intValue),
                                     linkCounts: links.map(\.intValue), cameras: cameras.map(\.navigationCamera))
        }, notice: { [weak self] signal in
            self?.receive(signal, from: stamp)
        }, data: { [weak self] uid, packet, uptime in
            guard let self, self.stamp == stamp, self.access.navigationProblem == nil,
                  UIApplication.shared.applicationState == .active,
                  let event = self.gate.receive(stamp: stamp, routeUID: uid, packet: packet.navigationPacket,
                                                uptime: uptime, deliveredAt: ProcessInfo.processInfo.systemUptime)
            else { return }
            self.onEvent?(event)
        })
        run = receiver
        onEvent?(.calculating(session: stamp.session, revision: stamp.revision))
        guard self.stamp == stamp, receiver.calculate(toPOIID: trip.poiID) else { throw DriveNavigationProblem.routeFailed }
        timeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(40)) } catch { return }
            self?.fail(stamp, reason: .routeFailed)
        }
    }

    private func receive(_ signal: MiniAMapSignal, from source: RouteStamp) {
        guard stamp == source else { return }
        switch signal {
        case .started:
            guard mayStartGPS(source), gate.confirmGPS(source) else {
                fail(source, reason: .navigationUnavailable)
                return
            }
            timeout?.cancel()
            timeout = nil
            onGPSStarted?(source)
        case .guidanceUnavailable:
            if let event = gate.invalidate(stamp: source) { onEvent?(event) }
        case .routeChanged:
            onEvent?(.guidanceUnavailable(session: source.session, revision: source.revision))
            guard stamp == source else { return }
            let stopped = retireGeneration()
            // At most one fresh replan per active trip, not a second commute trigger. The
            // previous manager is destroyed before reopening; untagged data is never reused.
            DispatchQueue.main.async { [weak self] in
                guard let self, let trip = self.trip, trip.id == source.session, self.stamp == nil else { return }
                guard stopped, trip.generation == 1 else {
                    self.endFailed(session: source.session, reason: .navigationUnavailable)
                    return
                }
                do { try self.openGeneration() } catch {
                    self.endFailed(session: source.session, reason: error as? DriveNavigationProblem ?? .routeFailed)
                }
            }
        case .arrived:
            stop()
            onEvent?(.arrived(session: source.session))
        case .routeFailed: fail(source, reason: .routeFailed)
        case .locationDenied: fail(source, reason: .locationUnavailable)
        case .navigationFailed: fail(source, reason: access.navigationProblem ?? .navigationUnavailable)
        @unknown default: fail(source, reason: .navigationUnavailable)
        }
    }

    private func fail(_ source: RouteStamp, reason: DriveNavigationProblem) {
        guard stamp == source else { return }
        endFailed(session: source.session, reason: reason)
    }

    private func endFailed(session: UUID, reason: DriveNavigationProblem) {
        stop()
        onEvent?(.failed(session: session, reason: reason))
    }
}

private extension MiniAMapCamera {
    var navigationCamera: NavigationCamera {
        NavigationCamera(type: kind, limitKph: limitKph, remainingMeters: remainingMeters,
                         latitude: latitude, longitude: longitude)
    }
}

private extension MiniAMapPacket {
    var navigationPacket: NavigationPacket {
        let position = NavigationPosition(segment: segment, link: link)
        switch kind {
        case .frame: return .frame(position, icon: icon, segmentMeters: segmentMeters, routeMeters: routeMeters)
        case .matchedFix: return .matchedFix(position, fixUptime: fixUptime)
        case .locationUnavailable: return .locationUnavailable
        case .lanes: return .lanes(background: laneBackground ?? "", selected: laneSelection ?? "")
        case .hideLanes: return .hideLanes
        case .roadLimit: return .roadLimit(roadLimitKph)
        case .cameras: return .cameras((cameras ?? []).map(\.navigationCamera))
        @unknown default: return .locationUnavailable
        }
    }
}
#endif
