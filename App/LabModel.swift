import Foundation
import Combine
import QuartzCore
import UIKit
import JakeCore

@MainActor
final class LabModel: ObservableObject {
    let mailbox = TelemetryMailbox()
    @Published var speed = 72.0
    @Published var gear = "D3"
    @Published var brake = false
    @Published var autoCycle = false
    @Published var invalidSpeed = false
    @Published var spokenSpeed = "72"
    @Published var spokenGear = "D3"
    @Published var spokenRPM = "-"
    @Published var hudSpeedKph: Double?
    @Published var hudGear: Gear = .unknown
    @Published var hudBrake = false
    @Published var videoScene = "默认"
    private var timer: Timer?
    private var active = true
    private var demoElapsed = 0.0
    private var lastTick: Double?
    private var epoch: UInt64 = 1
    @Published var liveEnabled = false
    @Published var connectionStatus = "未连接"
    @Published var logFile: URL?
    private var liveSource: VgateOBDSource?
    private var liveTask: Task<Void, Never>?
    private var latestLive: Telemetry?
    private var liveEpoch: UInt64 = 1
    init() { publish(); startTimer() }
    func setLive(_ on: Bool) {
        liveEnabled = on
        if on {
            let source = VgateOBDSource()
            source.onStatus = { [weak self] status in self?.connectionStatus = status }
            liveSource = source
            latestLive = nil
            liveTask = Task { [weak self, source] in
                try? await source.start()
                for await t in source.snapshots() { self?.latestLive = t }
            }
        } else {
            liveTask?.cancel(); liveTask = nil
            let source = liveSource; liveSource = nil
            Task { await source?.stop() }
            connectionStatus = "未连接"
            latestLive = nil
        }
        publish()
    }
    func exportLog() { logFile = liveSource?.exportLog() }
    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.publish() }
        }
    }
    func setActive(_ value: Bool) {
        active = value; lastTick = nil
        UIApplication.shared.isIdleTimerDisabled = value
        if value { startTimer(); publish() } else { timer?.invalidate(); timer = nil }
    }
    func restartCycle() { demoElapsed = 0; lastTick = nil; epoch &+= 1; autoCycle = true; publish() }
    func selectSpeed(_ value: Double) { autoCycle = false; invalidSpeed = false; speed = value; publish() }
    func publish() {
        guard active else { return }
        let now = CACurrentMediaTime()
        if liveEnabled {
            let t = latestLive ?? Telemetry(epoch: liveEpoch, origin: .live)
            mailbox.publish(t)
            let resolved = t.resolve(at: now); spokenSpeed = resolved.speedText; spokenGear = resolved.gearText; spokenRPM = resolved.rpmText
            hudSpeedKph = resolved.speedKph; hudGear = resolved.gear; hudBrake = resolved.brakeOn
            return
        }
        if autoCycle, let previous = lastTick { demoElapsed += min(0.25,max(0,now-previous)) }
        lastTick = now
        var t: Telemetry
        if autoCycle {
            t = DemoCycle.sample(time:demoElapsed,epoch:epoch)
            t.speed?.time = now; t.gear?.time = now; t.brake?.time = now
        } else {
            let g: Gear
            switch gear {
            case "P": g = .park
            case "R": g = .reverse
            case "N": g = .neutral
            case "D": g = .drive
            case "-": g = .unknown
            default: g = .forward(Int(gear.dropFirst()) ?? 0)
            }
            t = Telemetry(epoch:epoch,origin:.demo,
                speed: Reading(speed,time:now,epoch:epoch,origin:.demo),
                gear: Reading(g,time:now,epoch:epoch,origin:.demo),
                brake: Reading(brake ? .pressed:.released,time:now,epoch:epoch,origin:.demo))
        }
        if invalidSpeed { t.speed = nil }
        mailbox.publish(t)
        let resolved = t.resolve(at:now);spokenSpeed = resolved.speedText;spokenGear = resolved.gearText;spokenRPM = resolved.rpmText
        hudSpeedKph = resolved.speedKph; hudGear = resolved.gear; hudBrake = resolved.brakeOn
    }
}
