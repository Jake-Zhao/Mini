import Foundation
import CoreBluetooth
import QuartzCore
import JakeCore

/// Vgate / iOS-Vlink transport. All BLE, ELM, timer and journal state lives
/// on the central's serial queue. Core supplies the read-only ELM sequence.
final class VgateOBDSource: NSObject, @unchecked Sendable {
    static let serviceUUID = CBUUID(string: "E7810A71-73AE-499D-8C15-FAA9AEF0C3F2")
    static let channelUUID = CBUUID(string: "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F")
    private static let adapterBindingKey = "obd.adapterBinding"
    private static let discoveryWindow = 4.0 // from the first eligible advertisement

    struct Adapter: Identifiable, Equatable, Sendable {
        let id: UUID
        let name: String
        let rssi: Int?

        static func shortIdentifier(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }
    }

    struct AdapterOptions: Equatable, Sendable {
        var boundID: UUID? = nil
        var choosing = false
        var scanning = false
        var candidates: [Adapter] = []
    }

    enum AdapterAction: Sendable {
        case search, choose(UUID), cancelReselection, forget
    }

    enum Event: Sendable {
        case status(UInt64, String)
        case telemetry(UInt64, Telemetry)
        case adapters(UInt64, AdapterOptions)
        case logs(OBDLogStore.Snapshot?)
        case logError(String?)
    }

    private enum Phase: String { case connecting, services, characteristics, subscribing, ready, retiring }

    private struct Exchange {
        let ticket: ELMCommandChannel.Ticket
        var acknowledged: Bool
        var payload: ELMCommandChannel.Payload?
    }

    private final class Link {
        let id: UInt64
        let peripheral: CBPeripheral
        var phase: Phase = .connecting
        var service: CBService?
        var channel: CBCharacteristic?
        var writeType: CBCharacteristicWriteType = .withoutResponse
        var exchange: Exchange?
        var waitingForWrite = false
        var readyAt = 0.0
        var poll: OBDPollState

        init(id: UInt64, peripheral: CBPeripheral) {
            self.id = id
            self.peripheral = peripheral
            self.poll = OBDPollState(epoch: id)
        }
    }

    let events: AsyncStream<Event>
    private let output: AsyncStream<Event>.Continuation
    private let queue = DispatchQueue(label: "jake.obd.ble")
    private var manager: CBCentralManager?
    private var replaceManagerOnPowerOn = false
    private var scanning = false
    private var selection: OBDAdapterSelection
    private var nearby: [UUID: (adapter: Adapter, peripheral: CBPeripheral)] = [:]
    private var lastAdapterOptions: AdapterOptions?
    private var link: Link?
    private var linkID: UInt64 = 0
    private var commands = ELMCommandChannel()
    private var gearRecoveryByAdapter: [UUID: OBDPollState.GearRecovery] = [:]
    private var retryCount = 0
    private var alarm: DispatchWorkItem?
    private var alarmID: UInt64 = 0

    private var live = true
    private var foreground = false
    private var revision: UInt64 = 0
    private var lastStatus: String?
    private var journal: OBDLogStore?
    private var logRetryAt = 0.0
    private var writeError: String?
    private var listError: String?
    private var deleteError: String?

    override init() {
        let pipe = AsyncStream<Event>.makeStream()
        events = pipe.stream
        output = pipe.continuation
        selection = OBDAdapterSelection(savedValue: UserDefaults.standard.string(forKey: Self.adapterBindingKey))
        super.init()
        queue.async { [weak self] in
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            self?.log("LIFE", "cold launch mode=LIVE version=\(version) build=\(build)")
        }
    }

    deinit { output.finish() }

    /// Both user intent and lifecycle come from the same main-actor owner.
    func setDemand(live: Bool, foreground: Bool, revision: UInt64, reason: String) {
        queue.async { [weak self] in
            self?.applyDemand(live: live, foreground: foreground, revision: revision, reason: reason)
        }
    }

    func manageAdapters(_ action: AdapterAction, revision: UInt64) {
        queue.async { [weak self] in
            self?.applyAdapterAction(action, revision: revision)
        }
    }

    func refreshLogs() {
        queue.async { [weak self] in
            guard let self else { return }
            deleteError = nil
            syncJournal()
            publishLogSnapshot()
        }
    }

    func deleteLog(_ entry: OBDLogStore.Entry) {
        queue.async { [weak self] in
            guard let self else { return }
            do {
                try logStore().delete(entry)
                deleteError = nil
            } catch {
                deleteError = "无法删除 OBD 日志：\(describe(error))"
            }
            publishLogSnapshot()
        }
    }

    private func applyDemand(live: Bool, foreground: Bool, revision: UInt64, reason: String) {
        if live != self.live {
            retryCount = 0
            gearRecoveryByAdapter.removeAll()
        }
        self.live = live
        self.foreground = foreground
        self.revision = revision
        lastStatus = nil
        lastAdapterOptions = nil
        defer { publishAdapterOptions() }
        log("LIFE", "\(reason) mode=\(live ? "LIVE" : "DEMO") foreground=\(foreground) revision=\(revision)")

        if !live {
            discardDiscovery(reason: "DEMO")
            if let link { retire(link, reason: "用户选择 DEMO") } else { cancelAlarm() }
            syncJournal()
            return
        }
        if !foreground {
            discardDiscovery(reason: "not foreground")
            if let link {
                switch link.phase {
                case .ready:
                    // Keep a verified link but pause polling; let an in-flight exchange drain.
                    if link.exchange == nil, commands.draining == nil {
                        link.waitingForWrite = false
                        cancelAlarm()
                    }
                    link.poll.clearReadings()
                case .retiring: break
                default: retire(link, reason: "离开前台，停止设置 BLE")
                }
            } else {
                cancelAlarm()
            }
            syncJournal()
            return
        }

        if let link {
            clearReadings(link)
            switch link.phase {
            case .ready:
                if link.peripheral.state != .connected {
                    retire(link, reason: "前台恢复时 BLE 已断开")
                } else {
                    status(commands.draining == nil ? "BLE 已连接 · 恢复读取" : "BLE 已连接 · 等待 ELM 提示符", link: link)
                    pump(link)
                }
            case .retiring: status("等待上一次 BLE 连接结束", link: link)
            default: status("正在连接 / 配置 Vgate", link: link)
            }
        } else {
            startSearchIfNeeded()
        }
    }

    private func applyAdapterAction(_ action: AdapterAction, revision: UInt64) {
        self.revision = revision
        lastAdapterOptions = nil
        defer { publishAdapterOptions() }
        guard live, foreground else { return }

        let saved = selection.savedValue
        switch action {
        case .search: selection.beginChoice()
        case .forget: selection.forget()
        case .cancelReselection:
            guard selection.isReselecting else { return }
            selection.cancelReselection()
        case let .choose(id):
            // Ignore a row from a scan invalidated by lifecycle or radio changes.
            guard !scanning, link == nil, let device = nearby[id], let manager, manager.state == .poweredOn,
                  selection.choose(id) else {
                if let lastStatus { output.yield(.status(revision, lastStatus)) }
                return
            }
            saveSelection(ifChangedFrom: saved)
            nearby.removeAll()
            retryCount = 0
            lastStatus = nil
            connect(device.peripheral, on: manager)
            return
        }

        saveSelection(ifChangedFrom: saved)
        discardDiscovery(reason: "adapter selection changed")
        retryCount = 0
        lastStatus = nil
        if let link {
            if link.phase == .retiring { status("等待上一次 BLE 连接结束", link: link) }
            else { retire(link, reason: "正在更新 Vgate 选择…") }
        } else {
            cancelAlarm()
            startSearchIfNeeded()
        }
    }

    private func saveSelection(ifChangedFrom previous: String?) {
        let saved = selection.savedValue
        guard saved != previous else { return }
        UserDefaults.standard.set(saved, forKey: Self.adapterBindingKey)
    }

    private func publishAdapterOptions() {
        let choosing = selection.requiresChoice
        let candidates = live && foreground && choosing && !scanning
            ? nearby.values.map { $0.adapter }.sorted { $0.id.uuidString < $1.id.uuidString } : []
        let options = AdapterOptions(boundID: selection.boundID, choosing: choosing,
                                     scanning: choosing && scanning, candidates: candidates)
        guard options != lastAdapterOptions else { return }
        lastAdapterOptions = options
        output.yield(.adapters(revision, options))
    }

    // MARK: BLE lifecycle

    private func startSearchIfNeeded() {
        guard foreground, live, !scanning, link == nil, alarm == nil else { return }
        guard let manager else { createManager(); return }
        guard manager.state == .poweredOn else { status(bluetoothStatus(manager.state)); return }
        if replaceManagerOnPowerOn { createManager(); return }
        if let id = selection.reconnectID,
           let peripheral = manager.retrievePeripherals(withIdentifiers: [id]).first(where: { $0.identifier == id }) {
            connect(peripheral, on: manager)
            return
        }

        selection.resetDiscovery()
        nearby.removeAll()
        scanning = true
        if selection.reconnectID != nil { status("扫描已绑定的 Vgate…") }
        else if selection.requiresChoice { status("扫描可选的 Vgate 设备…") }
        else { status("扫描 Vgate / iOS-Vlink…") }
        log("BLE", "scan for adapter; service=\(Self.serviceUUID) channel=\(Self.channelUUID)")
        manager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        publishAdapterOptions()
        arm(after: 12) { $0.finishDiscovery() } // no eligible advertisements yet
    }

    private func finishDiscovery() {
        guard live, foreground, scanning, let manager, manager.state == .poweredOn else { return }
        stopScan(reason: "discovery window ended (\(nearby.count) candidates)")
        switch selection.finishDiscovery() {
        case let .connect(id):
            let device = nearby.removeValue(forKey: id)
            nearby.removeAll()
            if let device { connect(device.peripheral, on: manager) }
        case .choose:
            status(nearby.isEmpty ? "未发现可选的 Vgate · 可在设置重新扫描" : "请在设置选择 Vgate 适配器")
        case .retry:
            reconnect(reason: selection.reconnectID == nil ? "未发现 Vgate / iOS-Vlink" : "未发现已绑定的 Vgate")
        }
        publishAdapterOptions()
    }

    private func connect(_ peripheral: CBPeripheral, on central: CBCentralManager) {
        linkID &+= 1
        let target = Link(id: linkID, peripheral: peripheral)
        link = target
        let bound = selection.reconnectID == peripheral.identifier
        log("BLE", "link=\(target.id) connecting via \(bound ? "binding" : "single candidate probe")")
        status(bound ? "正在连接已绑定的 Vgate…" : "发现 Vgate 候选 · 正在验证通道…", link: target)
        central.connect(peripheral, options: nil)
        stageDeadline(target, after: 10)
    }

    private func createManager() {
        // A manager generation also fences callbacks if CoreBluetooth resets
        // or fails to acknowledge cancellation of a previous connection.
        manager?.delegate = nil
        replaceManagerOnPowerOn = false
        status("等待蓝牙就绪…")
        manager = CBCentralManager(delegate: self, queue: queue)
    }

    private func stopScan(reason: String) {
        guard scanning else { return }
        scanning = false
        cancelAlarm()
        if manager?.state == .poweredOn { manager?.stopScan() }
        log("BLE", "scan stopped: \(reason)")
    }

    private func discardDiscovery(reason: String) {
        // Discovery callbacks have no scan token. Fence an interrupted scan
        // before foreground or an explicit rescan starts a fresh window.
        if scanning || !nearby.isEmpty { replaceManagerOnPowerOn = true }
        stopScan(reason: reason)
        nearby.removeAll()
        selection.resetDiscovery()
    }

    private func reconnect(reason: String) {
        guard live, foreground, link == nil, !scanning, alarm == nil else { return }
        // Without a manager this schedules creating a new generation. If
        // power/authorization is unavailable, wait for its state callback.
        if let manager, manager.state != .poweredOn { return }
        let delay = [1.0, 2.0, 4.0, 8.0, 15.0][retryCount]
        retryCount = min(retryCount + 1, 4)
        status("\(reason) · \(Int(delay)) 秒后重试")
        log("BLE", "retry in \(delay)s: \(reason)")
        arm(after: delay) { $0.startSearchIfNeeded() }
    }

    private func continueAfterLink(reason: String) {
        if selection.requiresChoice { startSearchIfNeeded() }
        else { reconnect(reason: reason) }
    }

    private func stageDeadline(_ target: Link, after seconds: Double) {
        let phase = target.phase
        arm(after: seconds) { source in
            guard source.link === target, target.phase == phase else { return }
            source.retire(target, reason: "BLE \(phase.rawValue) 超时（\(Int(seconds)) 秒）")
        }
    }

    private func retire(_ target: Link, reason: String) {
        guard link === target, target.phase != .retiring else { return }
        log("BLE", "link=\(target.id) cancel phase=\(target.phase.rawValue): \(reason)")
        invalidateWork(target)
        target.phase = .retiring
        status(reason, link: target)
        guard let manager, manager.state == .poweredOn else {
            replaceManagerOnPowerOn = true
            link = nil
            return
        }
        manager.cancelPeripheralConnection(target.peripheral)
        // Don't reuse the peripheral until the terminal delegate callback. A
        // missing acknowledgement cannot leave the adapter stuck forever.
        arm(after: 3) { source in
            guard source.link === target, target.phase == .retiring else { return }
            source.log("BLE", "link=\(target.id) cancel acknowledgement timed out; fence old central")
            source.manager?.delegate = nil
            source.manager = nil
            source.link = nil
            source.continueAfterLink(reason: reason)
        }
    }

    private func endLink(_ target: Link, reason: String) {
        guard link === target else { return }
        if target.phase == .retiring { cancelAlarm() } else { invalidateWork(target) }
        link = nil
        continueAfterLink(reason: reason)
    }

    private func invalidateWork(_ target: Link) {
        cancelAlarm()
        selection.resetDiscovery()
        if let ticket = commands.pending ?? commands.draining {
            log("ELM", "\(label(ticket)) invalidated with link")
            if live, ticket.session == target.id {
                let id = target.peripheral.identifier
                let previous = gearRecoveryByAdapter[id] ?? .available
                let recovery = target.poll.gearRecoveryAfterLostPrompt(previous)
                if recovery != previous {
                    gearRecoveryByAdapter[id] = recovery
                    log("GEAR", "\(label(ticket)) \(ticket.command) link closed without a reply prompt; gear recovery \(recovery)")
                }
            }
        }
        commands.close(target.id)
        target.exchange = nil
        target.waitingForWrite = false
        target.peripheral.delegate = nil
        clearReadings(target)
    }

    // MARK: ELM, one exchange at a time

    private func pump(_ target: Link) {
        guard live, foreground, manager?.state == .poweredOn, link === target, target.phase == .ready,
              target.exchange == nil, commands.draining == nil, let channel = target.channel else { return }
        let now = CACurrentMediaTime()
        let gearRecovery = gearRecoveryByAdapter[target.peripheral.identifier] ?? .available
        switch target.poll.next(at: now, gearRecovery: gearRecovery) {
        case let .wait(until):
            arm(after: until - now) { $0.pump(target) }
        case let .write(query):
            if target.writeType == .withoutResponse, !target.peripheral.canSendWriteWithoutResponse {
                if !target.waitingForWrite {
                    target.waitingForWrite = true
                    log("BLE", "link=\(target.id) write busy; waiting to send \(query.command)")
                    arm(after: 2) { source in
                        guard source.link === target, target.waitingForWrite else { return }
                        if target.peripheral.canSendWriteWithoutResponse { source.pump(target) }
                        else { source.retire(target, reason: "BLE 写通道等待超时") }
                    }
                }
                return
            }
            guard let ticket = commands.begin(query.command, session: target.id) else { return }
            target.waitingForWrite = false
            target.exchange = Exchange(ticket: ticket, acknowledged: target.writeType == .withoutResponse)
            let writeMode = target.writeType == .withoutResponse ? "without-response" : "with-response"
            log("ELM", "\(label(ticket)) TX \(query.command) write=\(writeMode) timeout=\(query.timeout)s")
            target.peripheral.writeValue(Data((query.command + "\r").utf8), for: channel, type: target.writeType)
            arm(after: query.timeout) { $0.expire(target, ticket: ticket) }
        }
    }

    private func expire(_ target: Link, ticket: ELMCommandChannel.Ticket) {
        guard link === target, target.phase == .ready, let exchange = target.exchange, exchange.ticket == ticket else { return }
        if !exchange.acknowledged {
            log("BLE", "\(label(ticket)) GATT write ACK timeout")
            retire(target, reason: "BLE 写入确认超时")
            return
        }
        guard commands.timeout(ticket) else { return }
        target.exchange = nil
        target.poll.promptTimedOut()
        publish(target.poll.telemetry)
        log("ELM", "\(label(ticket)) \(ticket.command) prompt timeout; no writes until prompt drains (3s maximum)")
        status("BLE 已连接 · 等待 ELM 提示符", link: target)
        arm(after: 3) { source in
            guard source.link === target, source.commands.draining == ticket else { return }
            source.retire(target, reason: "ELM 提示符未恢复，重新同步链路")
        }
    }

    private func feed(_ data: Data, from target: Link) {
        let ticket = commands.pending ?? commands.draining
        let context = ticket.map { "\(label($0)) \($0.command)" } ?? "link=\(target.id) idle"
        let raw = String(data: data, encoding: .ascii).map { "ascii=\($0)" }
            ?? "hex=\(data.map { String(format: "%02X", $0) }.joined())"
        log("ELM", "\(context) RX bytes=\(data.count) \(raw)")
        var drained = false
        for event in commands.receive(Array(data), session: target.id) {
            switch event {
            case let .reply(ticket, payload):
                guard target.exchange?.ticket == ticket else { continue }
                target.exchange?.payload = payload
            case let .drained(ticket):
                cancelAlarm()
                log("ELM", "\(label(ticket)) discarded late prompt; synchronized on same BLE link")
                let report = target.poll.resumeAfterDrain(at: CACurrentMediaTime())
                status("BLE 已连接 · 提示符已恢复", link: target)
                publish(report, for: ticket, on: target)
                drained = true
            case .ignoredPrompt:
                log("ELM", "\(context) discarded unsolicited or non-matching reset prompt")
            }
        }
        // Do not send a new command until ALL the bytes in this BLE callback
        // have been consumed. The old batch may contain more than one prompt.
        if drained { pump(target) } else { completeIfReady(target) }
    }

    private func completeIfReady(_ target: Link) {
        guard let exchange = target.exchange, exchange.acknowledged, let payload = exchange.payload else { return }
        cancelAlarm()
        target.exchange = nil
        let now = CACurrentMediaTime()
        let report = target.poll.reply(payload, at: now)
        if report.gearRestored { gearRecoveryByAdapter.removeValue(forKey: target.peripheral.identifier) }
        publish(report, for: exchange.ticket, on: target)
        if now - target.readyAt >= 10 { retryCount = 0 } // stable transport, not a decoded reading
        pump(target)
    }

    private func publish(_ report: OBDPollState.Report, for ticket: ELMCommandChannel.Ticket, on target: Link) {
        log(report.category, "\(label(ticket)) \(report.detail)")
        if let message = report.status { status(message, link: target) }
        if report.readingsChanged { publish(target.poll.telemetry) }
    }

    // MARK: Queue-owned timer and event/journal output

    private func arm(after delay: Double, _ action: @escaping (VgateOBDSource) -> Void) {
        cancelAlarm()
        let id = alarmID
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.alarmID == id else { return }
            self.alarm = nil
            action(self)
        }
        alarm = work
        queue.asyncAfter(deadline: .now() + max(0, delay), execute: work)
    }

    private func cancelAlarm() {
        alarmID &+= 1
        alarm?.cancel()
        alarm = nil
    }

    private func clearReadings(_ target: Link) {
        target.poll.clearReadings()
        publish(target.poll.telemetry)
    }

    private func publish(_ telemetry: Telemetry) {
        if live, foreground { output.yield(.telemetry(revision, telemetry)) }
    }

    private func status(_ text: String, link: Link? = nil) {
        guard text != lastStatus else { return }
        lastStatus = text
        log("STATE", link.map { "link=\($0.id) \(text)" } ?? text)
        if live, foreground { output.yield(.status(revision, text)) }
    }

    private func label(_ ticket: ELMCommandChannel.Ticket) -> String {
        "link=\(ticket.session) cmd=\(ticket.number)"
    }

    private func logStore() throws -> OBDLogStore {
        if let journal { return journal }
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let store = OBDLogStore(directory: support.appendingPathComponent("OBDLogs", isDirectory: true))
        journal = store
        return store
    }

    private func log(_ category: String, _ message: String) {
        let now = CACurrentMediaTime()
        guard now >= logRetryAt else { return }
        do {
            let store = try logStore()
            if writeError != nil { try store.append("SYS", "journal write recovered; entries during the error may be missing") }
            try store.append(category, message)
            if writeError != nil { writeError = nil; publishLogError() }
        } catch { logFailed(error, at: now) }
    }

    private func publishLogSnapshot() {
        do {
            output.yield(.logs(try logStore().snapshot()))
            listError = nil
        } catch {
            listError = "无法读取 OBD 日志：\(describe(error))"
            output.yield(.logs(nil))
        }
        publishLogError()
    }

    private func syncJournal() {
        do { try journal?.synchronize() }
        catch { logFailed(error, at: CACurrentMediaTime()) }
    }

    private func logFailed(_ error: Error, at now: Double) {
        logRetryAt = now + 10.0
        let text = "无法保存 OBD 日志：\(describe(error))"
        if writeError != text { writeError = text; publishLogError() }
    }

    private func publishLogError() {
        let errors = [deleteError, writeError, listError].compactMap { $0 }
        output.yield(.logError(errors.isEmpty ? nil : errors.joined(separator: "；")))
    }

    private func describe(_ error: Error?) -> String {
        guard let error else { return "无系统错误" }
        let nsError = error as NSError
        return "\(nsError.domain)(\(nsError.code)): \(nsError.localizedDescription)"
    }

    private func bluetoothStatus(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "蓝牙就绪"
        case .poweredOff: return "蓝牙已关闭"
        case .unauthorized: return "App 未获蓝牙权限"
        case .unsupported: return "本设备不支持所需蓝牙功能"
        case .resetting: return "蓝牙正在重置"
        case .unknown: return "等待蓝牙就绪…"
        @unknown default: return "蓝牙不可用（\(state.rawValue)）"
        }
    }

    private func currentLink(_ peripheral: CBPeripheral, callback: String) -> Link? {
        guard live, let link, link.peripheral === peripheral, link.phase != .retiring, manager?.state == .poweredOn else {
            log("BLE", "ignored stale \(callback) callback")
            return nil
        }
        return link
    }
}

extension VgateOBDSource: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === manager else { return }
        log("BLE", "central state=\(central.state.rawValue) \(bluetoothStatus(central.state))")
        if central.state == .poweredOn {
            startSearchIfNeeded()
            return
        }
        // The OS stops the scan and invalidates the link below poweredOn.
        if link != nil { replaceManagerOnPowerOn = true }
        discardDiscovery(reason: "Bluetooth unavailable")
        cancelAlarm()
        if let link { invalidateWork(link); self.link = nil }
        status(bluetoothStatus(central.state))
        publishAdapterOptions()
        syncJournal()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === manager, central.state == .poweredOn, foreground, live, scanning, link == nil else { return }
        let id = peripheral.identifier
        if selection.reconnectID != nil {
            guard selection.observe(id, hasAdapterHint: false) else { return }
            stopScan(reason: "found bound adapter")
            connect(peripheral, on: central)
            return
        }

        guard nearby[id] == nil else { return }
        let names = [advertisementData[CBAdvertisementDataLocalNameKey] as? String, peripheral.name].compactMap { $0 }
        let matchingName = names.first { $0.localizedCaseInsensitiveContains("vlink") || $0.localizedCaseInsensitiveContains("vgate") }
        let advertisedServices = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let wasChoosing = selection.requiresChoice
        guard selection.observe(id, hasAdapterHint: matchingName != nil || advertisedServices.contains(Self.serviceUUID)) else { return }
        let first = nearby.isEmpty
        let name = matchingName ?? names.first ?? "Vgate / iOS-Vlink"
        let rssi = RSSI.intValue
        nearby[id] = (Adapter(id: id, name: name, rssi: rssi == 127 ? nil : rssi), peripheral)
        if first { arm(after: Self.discoveryWindow) { $0.finishDiscovery() } }
        if !wasChoosing, selection.requiresChoice {
            saveSelection(ifChangedFrom: nil)
            status("发现多个 Vgate 候选 · 正在完成扫描…")
            publishAdapterOptions()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === manager, let target = currentLink(peripheral, callback: "connect"), target.phase == .connecting else { return }
        target.phase = .services
        peripheral.delegate = self
        status("BLE 已连接 · 发现 Vgate 服务…", link: target)
        peripheral.discoverServices([Self.serviceUUID])
        stageDeadline(target, after: 5)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard central === manager, let target = link, target.peripheral === peripheral else { return }
        log("BLE", "link=\(target.id) disconnected phase=\(target.phase.rawValue): \(describe(error))")
        endLink(target, reason: target.phase == .retiring ? "BLE 已关闭" : "BLE 链路已断开")
        syncJournal()
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard central === manager, let target = link, target.peripheral === peripheral,
              target.phase == .connecting || target.phase == .retiring else { return }
        log("BLE", "link=\(target.id) connection failed: \(describe(error))")
        endLink(target, reason: "连接 Vgate 失败")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let target = currentLink(peripheral, callback: "services"), target.phase == .services else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            retire(target, reason: "未找到 Vgate 服务：\(describe(error))")
            return
        }
        target.service = service
        target.phase = .characteristics
        log("BLE", "link=\(target.id) discovered service \(service.uuid)")
        peripheral.discoverCharacteristics([Self.channelUUID], for: service)
        stageDeadline(target, after: 5)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let target = currentLink(peripheral, callback: "characteristics"), target.phase == .characteristics,
              service === target.service else { return }
        guard error == nil, let channel = service.characteristics?.first(where: { $0.uuid == Self.channelUUID }) else {
            retire(target, reason: "未找到 Vgate 数据通道：\(describe(error))")
            return
        }
        let props = channel.properties
        guard (props.contains(.notify) || props.contains(.indicate)),
              (props.contains(.writeWithoutResponse) || props.contains(.write)) else {
            retire(target, reason: "Vgate 通道不支持所需写入 / 通知（properties=\(props.rawValue)）")
            return
        }
        target.writeType = props.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        target.channel = channel
        target.phase = .subscribing
        log("BLE", "link=\(target.id) channel=\(channel.uuid) properties=\(props.rawValue) subscribe")
        peripheral.setNotifyValue(true, for: channel)
        stageDeadline(target, after: 5)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard let target = currentLink(peripheral, callback: "notification state"), characteristic === target.channel,
              target.phase == .subscribing || target.phase == .ready else { return }
        guard error == nil, characteristic.isNotifying else {
            retire(target, reason: "Vgate 通知不可用：\(describe(error))")
            return
        }
        guard target.phase == .subscribing else { return }
        cancelAlarm()
        target.phase = .ready
        target.readyAt = CACurrentMediaTime()
        // Only now are the Vgate service, write channel and subscription verified.
        if foreground, selection.confirmChannel(for: peripheral.identifier) {
            saveSelection(ifChangedFrom: nil)
            publishAdapterOptions()
        }
        commands.open(target.id)
        status("BLE 已连接 · 初始化 ELM…", link: target)
        pump(target)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let target = currentLink(peripheral, callback: "value"), target.phase == .ready,
              characteristic === target.channel else { return }
        if let error { log("BLE", "link=\(target.id) receive error: \(describe(error))"); return }
        guard let data = characteristic.value else { log("BLE", "link=\(target.id) notification without value"); return }
        feed(data, from: target)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let target = currentLink(peripheral, callback: "write ACK"), target.phase == .ready,
              characteristic === target.channel, target.writeType == .withResponse,
              let exchange = target.exchange, !exchange.acknowledged else { return }
        if let error {
            retire(target, reason: "BLE 写入失败 \(label(exchange.ticket))：\(describe(error))")
            return
        }
        log("BLE", "\(label(exchange.ticket)) write ACK")
        target.exchange?.acknowledged = true
        completeIfReady(target)
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard let target = currentLink(peripheral, callback: "write readiness"), target.waitingForWrite else { return }
        log("BLE", "link=\(target.id) write channel ready again")
        pump(target)
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard let target = currentLink(peripheral, callback: "invalidated services"),
              invalidatedServices.contains(where: { $0 === target.service }) else { return }
        retire(target, reason: "Vgate 服务已失效")
    }
}
