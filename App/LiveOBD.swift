import Foundation
import CoreBluetooth
import QuartzCore
import JakeCore

/// Live F56 telemetry from a Vgate / iOS-Vlink BLE ELM327 adapter.
///
/// The wire protocol is reconstructed from the 2026-12-01 drive log of the
/// previous build and re-validated frame by frame in JakeCore tests:
/// - BLE channel: service E7810A71-73AE-499D-8C15-FAA9AEF0C3F2,
///   characteristic BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F (write + notify).
/// - ELM init (Car Scanner sequence): ATZ, ATE0, ATL0, ATH1, ATSP0, ATM0,
///   ATS0, ATAT1, ATAL, ATST64, then a 0100 capability probe.
/// - Speed/RPM: functional header ATSH 7DF, combined request 010C0D at
///   ~100 ms; multiple ECUs answer, the first valid frame wins.
/// - Gear: every ~2.5 s a DID 0xDA2E read under ATSH 6F1 with flow control
///   (ATFCSH 6F1, ATFCSD 300000, ATFCSM1, ATCRA 618). DID 0xD031 is rejected
///   by this ECU and is never queried.
/// - Four consecutive unanswered rounds drop the connection and rescan.
///
/// Read-only by design: no DTC clear, no actuator control, no coding.
final class VgateOBDSource: NSObject, LiveTelemetrySource, @unchecked Sendable {
    static let serviceUUID = CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2")
    static let channelUUID = CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F")

    var onStatus: ((String) -> Void)?
    var onLogFile: ((URL) -> Void)?

    private let queue = DispatchQueue(label: "jake.obd.ble")
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var channel: CBCharacteristic?
    private var writeType: CBCharacteristicWriteType = .withoutResponse

    private var framer = ELMPromptFramer()
    private var pending: CheckedContinuation<String?, Never>?
    private var pendingDone = false
    private let pendingLock = NSLock()

    private var stream: AsyncStream<Telemetry>.Continuation?
    private var runTask: Task<Void, Never>?
    private var epoch: UInt64 = 1
    private var latestSpeed: Reading<Double>?
    private var latestGear: Reading<Gear>?
    private var latestRPM: Reading<Double>?

    private var logLines: [String] = []
    private let logLock = NSLock()
    private let timeFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f
    }()

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: queue)
    }

    // MARK: LiveTelemetrySource

    func start() async throws {
        // BLE state changes drive the session from the delegate callbacks.
    }

    func snapshots() -> AsyncStream<Telemetry> {
        AsyncStream { continuation in
            self.stream = continuation
            self.beginSession()
        }
    }

    func stop() async {
        runTask?.cancel(); runTask = nil
        queue.async { [self] in
            if let peripheral { central.cancelPeripheralConnection(peripheral) }
            central.stopScan()
        }
        stream?.finish(); stream = nil
        log("SYS", "已停止")
    }

    // MARK: Session log (same shape as the previous build's export)

    private func log(_ cat: String, _ message: String) {
        let line = "[\(timeFmt.string(from: Date()))] [\(cat)] \(message)"
        logLock.lock()
        logLines.append(line)
        if logLines.count > 8000 { logLines.removeFirst(logLines.count - 8000) }
        logLock.unlock()
    }

    func exportLog() -> URL? {
        logLock.lock(); let lines = logLines; logLock.unlock()
        let df = DateFormatter(); df.dateFormat = "yyyyMMdd-HHmmss"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("obd-log-\(df.string(from: Date())).log")
        var head = "JakeDriveMetal OBD session log\n"
        head += "exported: \(Date())\n"
        head += "build: repo rebuild (DA2E gear decode, no D031)\n"
        head += "format: [time] [CAT] message   CAT: BLE / ELM(raw frames) / M01(decoded) / GEAR(DA2E) / SYS\n---\n"
        do { try (head + lines.joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8); return url }
        catch { return nil }
    }

    // MARK: Session driver

    private func status(_ s: String) {
        log("SYS", s)
        DispatchQueue.main.async { [weak self] in self?.onStatus?(s) }
    }

    private func beginSession() {
        queue.async { [self] in
            guard central.state == .poweredOn else { status("蓝牙未就绪（状态 \(central.state.rawValue)）"); return }
            startScan()
        }
    }

    private func startScan() {
        status("开始扫描 Vgate / IOS-Vlink")
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    private func runSession() {
        runTask?.cancel()
        runTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await elmInit()
                await pollLoop()
            } catch {
                // Cancellation or transport failure: delegate callbacks rescan.
            }
        }
    }

    private func elmInit() async throws {
        let banner = await command("ATZ", timeout: 2.5) ?? ""
        let version = banner.components(separatedBy: CharacterSet(charactersIn: "\r\n")).first { $0.contains("ELM") } ?? "ELM327"
        status("ATZ -> \(version)")
        for cmd in ["ATE0", "ATL0", "ATH1", "ATSP0", "ATM0", "ATS0", "ATAT1", "ATAL", "ATST64"] {
            _ = await command(cmd, timeout: 1.0)
        }
        _ = await command("0100", timeout: 2.0)
        _ = await command("ATSH 7DF", timeout: 1.0)
        status("ELM 初始化完成，开始轮询")
    }

    private func pollLoop() async {
        var missed = 0
        var lastGearPoll = 0.0
        while !Task.isCancelled {
            let now = CACurrentMediaTime()
            if now - lastGearPoll >= 2.5 {
                lastGearPoll = now
                if await gearPoll() { missed = 0 }
            }
            if await mode01Poll() {
                missed = 0
            } else {
                missed += 1
                if missed >= 4 {
                    status("连续 4 轮无有效应答，断开重连")
                    epoch &+= 1
                    latestSpeed = nil; latestGear = nil; latestRPM = nil
                    if let peripheral { central.cancelPeripheralConnection(peripheral) }
                    return
                }
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
    }

    private func mode01Poll() async -> Bool {
        guard let raw = await command("010C0D", timeout: 1.5) else { return false }
        for frame in ELMFrameParser.frames(in: raw) {
            if let v = Mode01Decoder.decodeCombined(payload: frame.payload) {
                let now = CACurrentMediaTime()
                latestSpeed = Reading(v.speedKph, time: now, epoch: epoch, origin: .live)
                latestRPM = Reading(v.rpm, time: now, epoch: epoch, origin: .live)
                log("M01", "010C0D -> speed=\(v.speedKph) rpm=\(v.rpm)")
                emit()
                return true
            }
        }
        return false
    }

    private func gearPoll() async -> Bool {
        for cmd in ["ATSH 6F1", "ATFCSH 6F1", "ATFCSD 300000", "ATFCSM1", "ATCRA 618"] {
            _ = await command(cmd, timeout: 1.0)
        }
        let raw = await command("22DA2E", timeout: 1.5)
        var ok = false
        if let raw {
            for frame in ELMFrameParser.frames(in: raw) {
                if F56GearDecoder.isNegativeResponse(payload: frame.payload) { continue }
                if let gear = F56GearDecoder.decode(payload: frame.payload) {
                    let now = CACurrentMediaTime()
                    latestGear = Reading(gear, time: now, epoch: epoch, origin: .live)
                    log("GEAR", "22DA2E -> gear=\(gear.text)")
                    emit()
                    ok = true
                    break
                }
            }
        }
        for cmd in ["ATFCSM0", "ATCRA", "ATSH 7DF"] {
            _ = await command(cmd, timeout: 1.0)
        }
        return ok
    }

    private func emit() {
        let t = Telemetry(epoch: epoch, origin: .live, speed: latestSpeed, gear: latestGear, brake: nil, rpm: latestRPM)
        stream?.yield(t)
    }

    // MARK: ELM single-flight command channel

    private func command(_ cmd: String, timeout: Double) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            queue.async { [self] in
                pendingLock.lock()
                if pending != nil { // previous command still in flight: fail fast
                    pendingLock.unlock()
                    cont.resume(returning: nil)
                    return
                }
                pending = cont; pendingDone = false
                pendingLock.unlock()
                framer.reset()
                log("ELM", "TX \(cmd)")
                guard let channel, let peripheral else { finishPending(nil); return }
                peripheral.writeValue(Data((cmd + "\r").utf8), for: channel, type: writeType)
                queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finishPending(nil) }
            }
        }
    }

    private func finishPending(_ value: String?) {
        pendingLock.lock()
        guard let cont = pending, !pendingDone else { pendingLock.unlock(); return }
        pendingDone = true; pending = nil
        pendingLock.unlock()
        cont.resume(returning: value)
    }

    private func feedBytes(_ data: Data) {
        let bytes = [UInt8](data)
        do {
            for frame in try framer.append(bytes) {
                let text = String(bytes: frame, encoding: .ascii) ?? ""
                log("ELM", "RX \(text)")
                finishPending(text)
            }
        } catch {
            framer.reset()
            finishPending(nil)
        }
    }
}

// MARK: CoreBluetooth delegates

extension VgateOBDSource: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn, stream != nil { startScan() }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? ""
        log("BLE", "seen '\(name)' rssi=\(RSSI)")
        guard name.localizedCaseInsensitiveContains("vlink") || name.localizedCaseInsensitiveContains("vgate") else { return }
        status("发现 \(name) (RSSI \(RSSI))，连接中")
        self.peripheral = peripheral
        peripheral.delegate = self
        central.stopScan()
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        log("BLE", "connected id=\(peripheral.identifier)")
        status("已连接，发现服务…")
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        log("BLE", "disconnected")
        self.peripheral = nil; channel = nil
        finishPending(nil)
        runTask?.cancel(); runTask = nil
        if stream != nil {
            status("已断开，重新扫描")
            queue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self, stream != nil else { return }
                startScan()
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        self.peripheral = nil
        if stream != nil { startScan() }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            status("未找到 Vlink 数据服务"); return
        }
        peripheral.discoverCharacteristics([Self.channelUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let ch = service.characteristics?.first(where: { $0.uuid == Self.channelUUID }) else {
            status("未找到 Vlink 数据通道"); return
        }
        channel = ch
        writeType = ch.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        status("通道锁定 e7810a71 / bef8d6c9")
        peripheral.setNotifyValue(true, for: ch)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.isNotifying {
            status("订阅成功，开始 ELM 会话")
            runSession()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.channelUUID, let data = characteristic.value else { return }
        feedBytes(data)
    }
}
