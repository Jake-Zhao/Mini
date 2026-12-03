import Foundation
import Combine
import Observation
import QuartzCore
import JakeCore

// Only the driving face reads this snapshot. Settings and log screens still
// observe their own Published fields, not every moving HUD value.
@MainActor
@Observable
private final class CockpitHUDDisplay {
    struct Readings: Equatable {
        var speedKph: Double?
        var gear: Gear = .unknown
        var rpm: Int?
    }

    var readings = Readings()
    var fuelLPer100Km: Double?
    var reflection = WindshieldHUDReadout.unknown
    /// DEMO's synthetic route only. Real guidance stays with the navigation controller.
    var demoGuidance = WhiteBladeGuidance.empty
}

@MainActor
final class LabModel: ObservableObject {
    private typealias Readings = CockpitHUDDisplay.Readings

    @Published private(set) var speed = 72.0
    @Published private(set) var gear = "D3"
    @Published private(set) var autoCycle = false
    @Published private(set) var invalidSpeed = false
    @Published private(set) var demoNavigation = true
    private let hud = CockpitHUDDisplay()

    var hudSpeedKph: Double? { hud.readings.speedKph }
    var hudGear: Gear { hud.readings.gear }
    var hudFuelLPer100Km: Double? { hud.fuelLPer100Km }
    var spokenRPM: String { hud.readings.rpm.map(String.init) ?? "-" }
    var reflectedReadout: WindshieldHUDReadout { hud.reflection }
    var demoGuidance: WhiteBladeGuidance { hud.demoGuidance }
    @Published private(set) var liveEnabled = true
    @Published private(set) var connectionStatus = "等待蓝牙就绪…"
    @Published private(set) var adapterOptions = VgateOBDSource.AdapterOptions()
    @Published private(set) var logHistory: OBDLogStore.Snapshot?
    @Published private(set) var logError: String?

    private var timer: Timer?
    private var active = false
    private var demoElapsed = 0.0
    private var lastTick: Double?
    private var demoRoute = WhiteBladeDemoRoute()
    private var routeTick: Double?
    private var controlsOpen = false
    private let liveSource = VgateOBDSource()
    private var liveEvents: Task<Void, Never>?
    private var latestLive: Telemetry?
    private var liveRevision: UInt64 = 0

    init() {
        let events = liveSource.events
        liveEvents = Task { [weak self] in
            for await event in events {
                guard let self else { break }
                receive(event)
            }
        }
    }

    deinit { liveEvents?.cancel() }

    func setLive(_ on: Bool) {
        guard on != liveEnabled else { return }
        liveEnabled = on
        lastTick = nil
        routeTick = nil
        setConnectionStatus(on ? "等待蓝牙就绪…" : "演示模式 · 不连接蓝牙")
        updateLiveDemand(reason: "manual mode change")
        updateTimer()
        refreshHUD()
    }

    func manageAdapters(_ action: VgateOBDSource.AdapterAction) {
        guard liveEnabled, active else { return }
        // Fence queued readings immediately rather than waiting for BLE cancellation.
        liveRevision &+= 1
        latestLive = nil
        refreshHUD()
        liveSource.manageAdapters(action, revision: liveRevision)
    }

    func refreshLogs() { liveSource.refreshLogs() }
    func deleteLog(_ entry: OBDLogStore.Entry) { liveSource.deleteLog(entry) }

    private func updateLiveDemand(reason: String) {
        liveRevision &+= 1
        latestLive = nil
        liveSource.setDemand(live: liveEnabled, foreground: active, revision: liveRevision, reason: reason)
    }

    private func setConnectionStatus(_ text: String) {
        if connectionStatus != text { connectionStatus = text }
    }

    private func receive(_ event: VgateOBDSource.Event) {
        switch event {
        case let .status(revision, text):
            if revision == liveRevision, liveEnabled, active { setConnectionStatus(text) }
        case let .telemetry(revision, telemetry):
            guard revision == liveRevision, liveEnabled, active else { return }
            if telemetry.speed == nil, telemetry.rpm == nil, telemetry.gear == nil {
                latestLive = nil
                refreshHUD()
            } else {
                latestLive = telemetry
            }
        case let .adapters(revision, options):
            if revision == liveRevision, options != adapterOptions { adapterOptions = options }
        case let .logs(history): logHistory = history
        case let .logError(error): logError = error
        }
    }

    private func updateTimer() {
        // Manual DEMO without a route is event-driven. LIVE still ticks without new
        // packets so each field can expire; the DEMO sequence and route share that timer.
        guard active, liveEnabled || autoCycle || demoNavigation else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.10, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated { self.refreshHUD() }
        }
        timer.tolerance = 0.01
        // scheduledTimer uses .default, which stops firing during UIKit tracking.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func setActive(_ value: Bool) {
        guard value != active else { return }
        active = value
        lastTick = nil
        routeTick = nil
        updateTimer()
        updateLiveDemand(reason: value ? "scene active" : "scene inactive/background")
        refreshHUD()
    }

    func setCycleEnabled(_ enabled: Bool) {
        guard autoCycle != enabled else { return }
        if enabled {
            restartCycle()
        } else {
            stopCycle()
            refreshHUD()
        }
    }

    func restartCycle() {
        demoElapsed = 0
        lastTick = nil
        if !autoCycle { autoCycle = true }
        updateTimer()
        refreshHUD()
    }

    private func stopCycle() {
        guard autoCycle else { return }
        autoCycle = false
        lastTick = nil
        updateTimer()
    }

    func selectSpeed(_ value: Double) {
        guard speed != value || autoCycle || invalidSpeed else { return }
        stopCycle()
        if invalidSpeed { invalidSpeed = false }
        if speed != value { speed = value }
        refreshHUD()
    }

    func selectGear(_ value: String) {
        guard gear != value else { return }
        gear = value
        refreshHUD()
    }

    func setDemoNavigation(_ enabled: Bool) {
        guard demoNavigation != enabled else { return }
        demoNavigation = enabled
        if enabled { demoRoute.reset() }
        routeTick = nil
        updateTimer()
        refreshHUD()
    }

    /// The simulated route holds still while the console covers the driving face.
    func setControlsOpen(_ open: Bool) {
        guard controlsOpen != open else { return }
        controlsOpen = open
        routeTick = nil
        refreshHUD()
    }

    func restartDemoRoute() {
        demoRoute.reset()
        routeTick = nil
        refreshHUD()
    }

    func setDemoSpeedUnknown(_ unknown: Bool) {
        guard invalidSpeed != unknown else { return }
        invalidSpeed = unknown
        refreshHUD()
    }

    private var manualGear: Gear {
        switch gear {
        case "P": return .park
        case "R": return .reverse
        case "N": return .neutral
        case "D": return .drive
        default:
            guard gear.hasPrefix("D"), let number = Int(gear.dropFirst()), (1...10).contains(number) else { return .unknown }
            return .forward(number)
        }
    }

    private func refreshHUD() {
        let now = CACurrentMediaTime()
        let resolved = active && liveEnabled ? latestLive?.resolve(at: now) : nil
        // The cockpit renders tenths. Repeated packets with the same display value stay quiet.
        let fuel = resolved?.fuelLPer100Km.map { ($0 * 10).rounded() / 10 }
        if fuel != hud.fuelLPer100Km { hud.fuelLPer100Km = fuel }
        guard active else {
            routeTick = nil
            publish(reflection: .unknown, demoGuidance: .empty)
            return
        }
        let next: Readings
        if liveEnabled {
            if let resolved {
                next = Readings(speedKph: resolved.speedKph, gear: resolved.gear,
                                rpm: resolved.rpm.map { Int($0.rounded()) })
            } else {
                next = Readings()
            }
        } else if autoCycle {
            if let previous = lastTick { demoElapsed += max(0, now - previous) }
            lastTick = now
            let sample = DemoCycle.sample(time: demoElapsed).resolve(at: demoElapsed)
            next = Readings(speedKph: invalidSpeed ? nil : sample.speedKph, gear: sample.gear)
        } else {
            let value = !invalidSpeed && (0...255).contains(speed) ? speed : nil
            next = Readings(speedKph: value, gear: manualGear)
        }
        if next != hud.readings { hud.readings = next }

        guard !liveEnabled else {
            // Reuse the same session and expiry check, and notify the reflected
            // readout only for visible speed/gear changes (not RPM updates).
            publish(reflection: WindshieldHUDReadout(live: resolved), demoGuidance: .empty)
            return
        }
        if demoNavigation && !controlsOpen {
            // The route moves at the displayed DEMO speed, in metres per second.
            if let previous = routeTick { demoRoute.advance(speedKph: next.speedKph, seconds: now - previous) }
            routeTick = now
        }
        publish(reflection: WindshieldHUDReadout(demo: next.speedKph, gear: next.gear),
                demoGuidance: demoNavigation ? demoRoute.guidance : .empty)
    }

    private func publish(reflection: WindshieldHUDReadout, demoGuidance: WhiteBladeGuidance) {
        if reflection != hud.reflection { hud.reflection = reflection }
        if demoGuidance != hud.demoGuidance { hud.demoGuidance = demoGuidance }
    }
}
