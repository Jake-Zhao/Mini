import Combine
import JakeCore
import SwiftUI

#if AMAP_INTEGRATED || NAVIGATION_QA_FIXTURE
import NavigationLabCore
import UIKit
#endif

@MainActor
public final class IntegratedNavigationController: ObservableObject {
    @Published public private(set) var guidance: WhiteBladeGuidance = .empty

    #if AMAP_INTEGRATED || NAVIGATION_QA_FIXTURE
    fileprivate let model: NavigationLabModel
    private var timer: AnyCancellable?
    #endif

    public init() {
        #if AMAP_INTEGRATED
        #if DEBUG
        let key = Bundle.main.object(forInfoDictionaryKey: "MINI_AMAP_IOS_KEY") as? String ?? ""
        let keys = ["MINI_COMMUTE_MORNING_QUERY", "MINI_COMMUTE_EVENING_QUERY"]
        let values = keys.compactMap { name in
            (Bundle.main.object(forInfoDictionaryKey: name) as? String).map { (name, $0) }
        }
        #else
        let key = ""
        let values: [(String, String)] = []
        #endif
        model = NavigationLabModel(provider: AMapProvider(key: key),
                                   presets: CommutePresets(Dictionary(uniqueKeysWithValues: values)))
        #elseif NAVIGATION_QA_FIXTURE
        model = NavigationLabModel(provider: NavigationFixture(), presets: CommutePresets([:]))
        #endif
        #if AMAP_INTEGRATED || NAVIGATION_QA_FIXTURE
        model.onGuidanceChanged = { [weak self] in self?.guidance = $0 }
        #endif
    }

    /// Called by the cockpit root with scene activity and the shared telemetry mode.
    public func update(active: Bool, live: Bool) {
        #if AMAP_INTEGRATED || NAVIGATION_QA_FIXTURE
        model.update(active: active, live: live)
        if active && live {
            if timer == nil {
                timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect().sink { [weak model] _ in
                    model?.tick()
                }
            }
        } else {
            timer = nil
        }
        #endif
    }

    public func setControlsVisible(_ visible: Bool) {
        #if AMAP_INTEGRATED || NAVIGATION_QA_FIXTURE
        model.setControlsVisible(visible)
        #endif
    }
}

@MainActor
public struct IntegratedNavigationSettings: View {
    @EnvironmentObject private var navigation: IntegratedNavigationController

    public init() {}

    public var body: some View {
        #if AMAP_INTEGRATED || NAVIGATION_QA_FIXTURE
        NavigationConsole(model: navigation.model)
        #else
        Form {
            Section("导航") {
                Label("此构建未链接高德导航 SDK", systemImage: "location.slash")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("导航")
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

#if AMAP_INTEGRATED || NAVIGATION_QA_FIXTURE
@MainActor
private struct NavigationConsole: View {
    private enum SearchPurpose: String, CaseIterable {
        case destination, morning, evening

        var slot: CommuteSlot? {
            switch self {
            case .destination: nil
            case .morning: .morning
            case .evening: .evening
            }
        }

        var label: String { slot.map { "\($0.label)通勤" } ?? "本次导航" }
    }

    @Environment(\.openURL) private var openURL
    @Bindable var model: NavigationLabModel
    @State private var purpose: SearchPurpose = .destination
    @State private var showPrivacy = false
    @State private var overrideDate = Date()
    @FocusState private var queryFocused: Bool

    var body: some View {
        Form {
            status
            if model.isActive && model.isLive && model.access.configurationProblem == nil {
                permissions
                if !model.isNavigating && model.access.searchProblem == nil {
                    search
                    if model.hasSearch { results }
                    commute
                }
            }
        }
        .navigationTitle("导航")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showPrivacy) { privacy }
    }

    private var status: some View {
        Section("驾车导航") {
            #if NAVIGATION_QA_FIXTURE
            Text("合成导航测试 · 仅模拟器").foregroundStyle(.secondary)
            #endif
            if let problem = model.access.configurationProblem {
                Text(problem.label).foregroundStyle(.secondary)
            } else if !model.isLive {
                Text("真实导航在驾驶舱 LIVE 模式下可用。DEMO 可在控制台开启「模拟导航」。").foregroundStyle(.secondary)
            } else {
                Text(model.run.phase.label)
            }
            if model.isNavigating {
                Button("取消导航", role: .destructive) { model.cancelNavigation() }
            }
            if let message = model.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private var permissions: some View {
        Section("隐私与定位") {
            Button("高德 SDK 隐私说明") { showPrivacy = true }
            LabeledContent("隐私同意", value: model.privacyConsent.label)
            if model.access.searchProblem == nil {
                LabeledContent("iOS 定位", value: model.access.location.label)
                if model.access.canRequestLocation {
                    Button("请求使用期间定位") { model.requestLocation() }
                } else if model.access.location != .precise {
                    Button("前往 iOS 设置检查精确位置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }
        }
    }

    private var search: some View {
        Section {
            Picker("搜索用途", selection: $purpose) {
                ForEach(SearchPurpose.allCases, id: \.self) { purpose in
                    Text(purpose.label).tag(purpose)
                }
            }
            .onChange(of: purpose) { _, _ in model.clearSearch() }
            TextField("输入地点、建筑名或楼号", text: $model.query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .privacySensitive()
                .focused($queryFocused)
                .submitLabel(.search)
                .onSubmit(runSearch)
                .disabled(!model.canSearch || model.hasSearch)
            if let slot = purpose.slot, let preset = model.presets[slot], !model.hasSearch {
                Button("填入本机\(slot.label)预设") { model.query = preset }
            }
            Button("搜索", systemImage: "magnifyingglass", action: runSearch)
                .disabled(!model.canSearch || model.hasSearch || model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } header: {
            Text("搜索地点 · 上海")
        } footer: {
            Text("请停车后输入地点并核对搜索结果。")
        }
    }

    private func runSearch() {
        guard !model.hasSearch else { return }
        queryFocused = false
        let slot = purpose.slot
        Task { await model.search(slot: slot) }
    }

    private var results: some View {
        Section("搜索结果") {
            if model.isSearching { ProgressView("正在搜索") }
            ForEach(model.results) { place in
                Button { model.select(place) } label: {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: place.name)
                            if !place.address.isEmpty {
                                Text(verbatim: place.address).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if place == model.selection {
                            Image(systemName: "checkmark.circle.fill").accessibilityLabel("已选择")
                        }
                    }
                }
                .privacySensitive()
            }
            if model.selection != nil {
                Button(model.selectionIsPreset ? "确认通勤地点" : "开始 GPS 导航") { model.confirmSelection() }
                    .disabled(!model.canConfirm)
            }
            Button("清除搜索") { model.clearSearch() }
        }
    }

    private var commute: some View {
        Section {
            ForEach(CommuteSlot.allCases, id: \.self) { slot in
                LabeledContent("\(slot.label)地点", value: model.isConfirmed(slot) ? "已确认" : "待确认")
            }
            Toggle("智能通勤", isOn: Binding(get: { model.smartEnabled }, set: { model.setSmartEnabled($0) }))
                .disabled(!model.smartEnabled && !model.canEnableSmart)
            DatePicker("日期例外（上海）", selection: $overrideDate, displayedComponents: .date)
                .environment(\.timeZone, CommuteSchedule.timeZone)
                .environment(\.calendar, Calendar(identifier: .gregorian))
            Picker("所选日期", selection: Binding(get: { model.override(on: overrideDate) },
                                                set: { model.setOverride(on: overrideDate, to: $0) })) {
                Text("按周一至周五").tag(nil as CommuteDay?)
                Text("工作日／调休上班").tag(CommuteDay.work as CommuteDay?)
                Text("休息日／节假日").tag(CommuteDay.rest as CommuteDay?)
            }.disabled(!model.canSaveCommute)
            if CommuteSlot.allCases.contains(where: model.isConfirmed) {
                Button("忘记通勤地点", role: .destructive) { model.forgetDestinations() }
                    .disabled(!model.canSaveCommute)
            }
        } header: {
            Text("通勤设置")
        } footer: {
            Text("在搜索用途里分别选择上午和晚上通勤，确认两个地点后再开启。上海时间工作日 08:30–09:30、17:30–20:30 内会自动开始导航。结束时刻不含，节假日和调休可手动指定。")
        }
    }

    private var privacy: some View {
        Form {
            Section("导航隐私 · 版本 \(model.privacyVersion)") {
                #if NAVIGATION_QA_FIXTURE
                Text("此模拟器配置仅使用固定的合成数据。")
                #else
                Text("同意后，高德导航、地图和搜索 SDK 会处理搜索词、所选地点及导航所需的精确位置。基础 SDK 可能处理设备和应用交互信息。")
                Link("高德开放平台 SDK 隐私政策", destination: URL(string: "https://lbs.amap.com/pages/privacy/")!)
                #endif
                Text("已确认的通勤地点、通勤设置和同意记录仅存于本机受保护的应用目录。搜索词、定位和路线不会写入 OBD 日志。开启智能通勤后，在对应时段进入驾驶舱即可发起导航。")
            }
            Section {
                Button("同意并返回") { model.setPrivacyConsent(true); showPrivacy = false }
                Button("拒绝或撤回同意", role: .destructive) { model.setPrivacyConsent(false); showPrivacy = false }
                Button("关闭") { showPrivacy = false }
            }
        }
    }
}

private extension PrivacyConsent {
    var label: String {
        switch self {
        case .undecided: "未选择"
        case .declined: "已拒绝"
        case .granted: "已同意"
        }
    }
}

private extension LocationAccess {
    var label: String {
        switch self {
        case .undetermined: "尚未请求"
        case .denied: "已拒绝"
        case .restricted: "系统限制"
        case .approximate: "仅大概位置"
        case .precise: "精确位置可用"
        }
    }
}

private extension NavigationRunState.Phase {
    var label: String {
        switch self {
        case .idle: "尚未开始导航"
        case .calculating: "正在算路，等待 GPS 启动"
        case .awaitingGPSData: "GPS 已启动，正在等待路口指引"
        case .guiding: "导航中"
        case .unavailable: "暂时没有可用的路口指引"
        case .arrived: "已到达目的地"
        case .stopped: "已停止导航"
        case .stopNotConfirmed: "指引已清除，SDK 未确认停止"
        case .failed(let problem): problem.label
        }
    }
}
#endif
