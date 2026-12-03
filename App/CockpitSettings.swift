import PhotosUI
import SwiftUI
import JakeCore

enum CockpitSettingsRoute: Hashable { case navigation, windshieldHUD }

@MainActor
struct CockpitSettingsView: View {
    @ObservedObject var model: LabModel
    @ObservedObject var media: CockpitMediaStore
    let display: CockpitDisplayController
    @Binding var glyphStyle: CockpitGlyphStyle
    @Binding var path: [CockpitSettingsRoute]
    let requestHUD: (WindshieldHUDSession.Request) -> Void
    let close: () -> Void

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("导航") {
                    NavigationLink(value: CockpitSettingsRoute.navigation) {
                        Label("输入目的地", systemImage: "location")
                    }
                }
                Section("数据来源") {
                    Picker("数据来源", selection: mode) {
                        Text("LIVE").accessibilityLabel("LIVE 实车").tag(CockpitDataMode.live)
                        Text("DEMO").accessibilityLabel("DEMO 模拟").tag(CockpitDataMode.demo)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                if model.liveEnabled {
                    Section("OBD 连接") {
                        Text(verbatim: model.connectionStatus)
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                        liveAdapterControls
                    }
                } else {
                    demoSection
                    demoNavigationSection
                }
                Section {
                    NavigationLink(value: CockpitSettingsRoute.windshieldHUD) {
                        Label("HUD 校准", systemImage: "rectangle.on.rectangle")
                    }
                }
                Section("字体") {
                    Picker("速度与挡位字形", selection: $glyphStyle) {
                        ForEach(CockpitGlyphStyle.allCases) { style in
                            let installed = CockpitGlyphRun.isInstalled(style)
                            Text(installed ? style.label : "\(style.label)（未安装）")
                                .tag(style)
                                .disabled(!installed)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section("自定义背景") {
                    ForEach(CockpitOrientation.allCases) { orientation in
                        CockpitMediaControls(media: media, orientation: orientation)
                    }
                }
                Section("日志") {
                    NavigationLink {
                        CockpitLogHistory(model: model)
                    } label: {
                        Label("管理与分享 OBD 日志", systemImage: "doc.text")
                    }
                }
            }
            .navigationTitle("驾驶舱控制台")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成", action: close) }
            }
            .navigationDestination(for: CockpitSettingsRoute.self) { route in
                switch route {
                case .navigation:
                    IntegratedNavigationSettings()
                case .windshieldHUD:
                    WindshieldHUDSettingsView(display: display, isLive: model.liveEnabled, request: requestHUD,
                                             returnToCockpit: close)
                }
            }
        }
        .tint(Color(red: 0.66, green: 0.79, blue: 0.72))
    }

    private var mode: Binding<CockpitDataMode> {
        Binding(get: { model.liveEnabled ? .live : .demo }, set: { model.setLive($0 == .live) })
    }

    @ViewBuilder
    private var liveAdapterControls: some View {
        let options = model.adapterOptions
        if let boundID = options.boundID {
            LabeledContent("已绑定设备", value: VgateOBDSource.Adapter.shortIdentifier(boundID))
            Text("仅自动连接已绑定的适配器。解除绑定后，须重新选择设备。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if options.choosing {
            if !options.candidates.isEmpty {
                Text("按编号和扫描时的信号区分设备；如果认不出自己的适配器，请只开启它再扫描。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ForEach(options.candidates) { device in
                    Button {
                        model.manageAdapters(.choose(device.id))
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: device.name)
                            let signal = device.rssi.map { "\($0) dBm" } ?? "信号未知"
                            Text("编号 \(VgateOBDSource.Adapter.shortIdentifier(device.id)) · \(signal)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Button("重新扫描附近设备") { model.manageAdapters(.search) }
                .disabled(options.scanning)
            if options.boundID != nil {
                Button("取消重新选择") { model.manageAdapters(.cancelReselection) }
            }
        } else {
            Button(options.boundID == nil ? "手动选择设备" : "重新选择设备") { model.manageAdapters(.search) }
        }
        if options.boundID != nil {
            Button("解除绑定", role: .destructive) { model.manageAdapters(.forget) }
        }
    }

    private var demoNavigationSection: some View {
        Section {
            Toggle("模拟导航", isOn: Binding(
                get: { @MainActor @Sendable [model] in model.demoNavigation },
                set: { @MainActor @Sendable [model] enabled in model.setDemoNavigation(enabled) }
            ))
            if model.demoNavigation {
                Button("从起点重播路线") { model.restartDemoRoute() }
            }
        } header: {
            Text("模拟导航")
        } footer: {
            Text("合成路线按模拟车速推进，依次演示右转、靠左、左转、掉头、环岛、直行和靠右，带车道、路段限速和测速点。模拟车速超过测速限值时，HUD 车速闪红。不调用高德，不使用定位。")
        }
    }

    private var demoSection: some View {
        Section("模拟输入") {
            Toggle("40 秒行驶序列", isOn: Binding(
                get: { @MainActor @Sendable [model] in model.autoCycle },
                set: { @MainActor @Sendable [model] enabled in model.setCycleEnabled(enabled) }
            ))
            if model.autoCycle {
                Button("从静止重播") { model.restartCycle() }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("车速 \(Int(model.speed)) 公里/小时").monospacedDigit()
                    Slider(value: Binding(
                        get: { @MainActor @Sendable [model] in model.speed },
                        set: { @MainActor @Sendable [model] value in model.selectSpeed(value) }
                    ), in: 0...255, step: 1)
                        .accessibilityLabel("模拟车速")
                        .accessibilityValue("\(Int(model.speed)) 公里每小时")
                }
                Menu("预设车速") {
                    ForEach([0, 20, 72, 88, 100, 128], id: \.self) { speed in
                        Button("\(speed) 公里/小时") { model.selectSpeed(Double(speed)) }
                    }
                }
                Picker("挡位", selection: Binding(
                    get: { @MainActor @Sendable [model] in model.gear },
                    set: { @MainActor @Sendable [model] value in model.selectGear(value) }
                )) {
                    ForEach(["-", "P", "R", "N", "D", "D1", "D2", "D3", "D4", "D5", "D6", "D7", "D8"], id: \.self) { gear in
                        Text(gear == "-" ? "未知" : gear).tag(gear)
                    }
                }
            }
            Toggle("模拟车速未知", isOn: Binding(
                get: { @MainActor @Sendable [model] in model.invalidSpeed },
                set: { @MainActor @Sendable [model] unknown in model.setDemoSpeedUnknown(unknown) }
            ))
        }
    }
}

@MainActor
private struct CockpitMediaControls: View {
    @ObservedObject var media: CockpitMediaStore
    let orientation: CockpitOrientation
    @State private var photo: PhotosPickerItem?
    @State private var video: PhotosPickerItem?

    var body: some View {
        let selection = media.selections[orientation]
        let displayed = media.displaySelection(for: orientation)
        let notice = media.notices[orientation]
        DisclosureGroup(orientation.label) {
            LabeledContent("当前背景", value: displayed?.kind.label ?? "欧洲默认")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if selection != nil && displayed == nil {
                Text("自选背景无法显示，暂用欧洲默认。原文件已保留。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .current) {
                Label("从相册选照片", systemImage: "photo")
            }
            .accessibilityLabel("选择\(orientation.label)背景照片")
            .onChange(of: photo) { _, item in
                guard let item else { return }
                media.importItem(item, kind: .photo, for: orientation)
                photo = nil
            }
            PhotosPicker(selection: $video, matching: .videos, preferredItemEncoding: .current) {
                Label("从相册选视频", systemImage: "film")
            }
            .accessibilityLabel("选择\(orientation.label)背景视频")
            .onChange(of: video) { _, item in
                guard let item else { return }
                media.importItem(item, kind: .video, for: orientation)
                video = nil
            }
            if notice == .importing {
                ProgressView("正在导入，暂用原背景")
                Button("取消导入") { media.cancelImport(for: orientation) }
                    .accessibilityLabel("取消导入\(orientation.label)背景")
            }
            if case .failed(let error) = notice {
                Text(error).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button { media.restoreDefault(for: orientation) } label: {
                Label("恢复欧洲默认", systemImage: "arrow.counterclockwise")
            }
            .accessibilityLabel("恢复\(orientation.label)默认背景")
            .disabled(selection == nil && notice != .importing)
        }
    }
}

@MainActor
private struct CockpitLogHistory: View {
    @ObservedObject var model: LabModel
    @State private var pendingDeletion: OBDLogStore.Entry?

    var body: some View {
        List {
            Section {
                if let history = model.logHistory {
                    LabeledContent("日志总占用", value: history.totalBytes.formatted(.byteCount(style: .file)))
                }
                Button { model.refreshLogs() } label: { Label("刷新记录", systemImage: "arrow.clockwise") }
                if let error = model.logError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let history = model.logHistory {
                Section {
                    if history.files.isEmpty {
                        Text("尚无 OBD 会话日志。使用 LIVE 后，记录会出现在这里。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(history.files) { entry in
                        NavigationLink {
                            CockpitLogDetail(url: entry.url)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: entry.url.lastPathComponent)
                                    .fixedSize(horizontal: false, vertical: true)
                                HStack {
                                    Text(entry.byteCount.formatted(.byteCount(style: .file)))
                                    if entry.isWriting { Text("正在写入") }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions(allowsFullSwipe: false) {
                            if !entry.isWriting {
                                Button { pendingDeletion = entry } label: {
                                    Label("删除…", systemImage: "trash")
                                }
                                .tint(.red)
                            }
                        }
                    }
                } footer: {
                    if history.files.contains(where: { !$0.isWriting }) {
                        Text("左滑旧分卷可选择删除。")
                    }
                }
            } else if model.logError == nil {
                ProgressView("正在读取日志")
            }
        }
        .navigationTitle("OBD 会话日志")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { model.refreshLogs() }
        .alert("永久删除这份 OBD 日志？", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { entry in
            Button("删除", role: .destructive) { model.deleteLog(entry) }
            Button("取消", role: .cancel) {}
        } message: { entry in
            Text(verbatim: entry.url.lastPathComponent)
        }
    }
}

private struct CockpitLogDetail: View {
    let url: URL
    @State private var sample: LogSample?
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(url.lastPathComponent).font(.footnote).foregroundStyle(.secondary)
                ShareLink("分享完整日志", item: url)
                if let sample {
                    if sample.isTail {
                        Text("日志已截取，最多显示末尾 64 KiB。分享时使用完整文件。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Text(verbatim: sample.text.isEmpty ? "日志还没有内容。" : sample.text)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                } else if failed {
                    Text("无法读取日志。请返回列表并刷新。").foregroundStyle(.secondary)
                } else {
                    ProgressView("正在读取日志")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("日志详情")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: url) {
            let file = url
            let result = await Task.detached(priority: .utility) { try? LogSample.read(file) }.value
            guard !Task.isCancelled else { return }
            sample = result
            failed = result == nil
        }
    }
}

private struct LogSample: Sendable {
    let text: String
    let isTail: Bool

    static func read(_ url: URL) throws -> Self {
        let limit = 64 * 1024
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        let isTail = size > UInt64(limit)
        var startsMidRecord = false
        if isTail {
            // Peek at the byte before the window so a complete first line is kept.
            try file.seek(toOffset: size - UInt64(limit) - 1)
            startsMidRecord = try file.read(upToCount: 1)?.first != 0x0A
        } else {
            try file.seek(toOffset: 0)
        }
        let data = try file.read(upToCount: limit) ?? Data()
        var start = data.startIndex
        if startsMidRecord {
            if let lastContent = data.lastIndex(where: { $0 != 0x0A && $0 != 0x0D }),
               let newline = data[..<lastContent].firstIndex(of: 0x0A) {
                start = data.index(after: newline)
            } else {
                // No later record: keep the readable suffix, skipping only any
                // leading UTF-8 continuation bytes cut away from their scalar.
                start = data.firstIndex(where: { ($0 & 0xC0) != 0x80 }) ?? data.endIndex
            }
        }
        return Self(text: String(decoding: data[start...], as: UTF8.self), isTail: isTail)
    }
}
