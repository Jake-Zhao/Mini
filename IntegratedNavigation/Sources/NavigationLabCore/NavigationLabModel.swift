import Foundation
import JakeCore
import Observation

@MainActor
public protocol NavigationLabProvider: DriveNavigationProvider {
    var access: NavigationAccess { get }
    var onAccessChanged: (() -> Void)? { get set }
    var onGPSStarted: ((RouteStamp) -> Void)? { get set }
    func requestLocation() throws
    func cancelSearch()
    func start(to place: DriveNavigationPlace, session: UUID, permitGPS: @escaping () -> Bool) throws
    func stopTrip() -> Bool
    func refreshGuidance(at uptime: TimeInterval)
}

@MainActor @Observable
public final class NavigationLabModel {
    public static let currentPrivacyVersion = 2

    private struct SearchContext {
        let query: String
        let slot: CommuteSlot?
    }

    private let provider: any NavigationLabProvider
    private let store: LocalCommuteStore
    private let now: () -> Date
    private var preferences = CommutePreferences()
    private var trigger = CommuteTrigger()
    private var providerAllowed = false
    private var controlsVisible = false
    private var searchContext: SearchContext?
    private var searchID: UUID?
    private var automaticOccurrence: CommuteOccurrence?
    private var restoredProfile = false
    private var storeReadable = true

    @ObservationIgnored public var onGuidanceChanged: ((WhiteBladeGuidance) -> Void)?
    public let presets: CommutePresets
    public let privacyVersion: Int
    public private(set) var isActive = false
    public private(set) var isLive = false
    public private(set) var privacyConsent: PrivacyConsent = .undecided
    public private(set) var access: NavigationAccess
    public private(set) var run = NavigationRunState() {
        didSet {
            if run.guidance != oldValue.guidance { onGuidanceChanged?(run.guidance) }
        }
    }
    public private(set) var results: [DriveNavigationPlace] = []
    public private(set) var selection: DriveNavigationPlace?
    public private(set) var message: String?
    public var query = ""

    public init(provider: any NavigationLabProvider, presets: CommutePresets, store: LocalCommuteStore = .init(),
                privacyVersion: Int = currentPrivacyVersion, now: @escaping () -> Date = { .now }) {
        self.provider = provider
        self.presets = presets
        self.store = store
        self.privacyVersion = privacyVersion
        self.now = now
        access = provider.access
        provider.onAccessChanged = { [weak self] in self?.refreshAccess() }
        provider.onGPSStarted = { [weak self] stamp in
            guard let self, self.isActive, self.isLive else { return }
            self.run.gpsStarted(session: stamp.session, revision: stamp.revision)
        }
        provider.onEvent = { [weak self] event in
            guard let self, self.isActive, self.isLive else { return }
            self.run.consume(event)
            if self.run.session == nil { self.automaticOccurrence = nil }
        }
    }

    public var isSearching: Bool { searchID != nil }
    public var hasSearch: Bool { searchContext != nil }
    public var selectionIsPreset: Bool { searchContext?.slot != nil }
    public var isNavigating: Bool { run.session != nil }
    public var smartEnabled: Bool { preferences.enabled }
    public var canSaveCommute: Bool { storeReadable }
    public var canEnableSmart: Bool {
        storeReadable && providerAllowed && access.navigationProblem == nil && allDestinationsConfirmed
    }
    public var canSearch: Bool { isActive && providerAllowed && access.searchProblem == nil && !isNavigating }
    public var canConfirm: Bool {
        guard canSearch, access.navigationProblem == nil, let selection, let searchContext,
              PlaceSelection.canSelect(selection, for: searchContext.query, from: results) else { return false }
        return searchContext.slot == nil || storeReadable
    }

    private var allDestinationsConfirmed: Bool { CommuteSlot.allCases.allSatisfy { isConfirmed($0) } }

    /// The root supplies scene activity and the cockpit's one LIVE switch. Display transitions do not change this context.
    public func update(active: Bool, live: Bool) {
        guard isActive != active || isLive != live else { return }
        isActive = active
        isLive = live
        if active { trigger.setActive(true) } else { trigger.enterBackground() }
        if !active || !live {
            endRun()
            clearSearch()
        }
        if active { restoreProfileIfNeeded() }
        applyProviderConsent()
        tick()
    }

    public func setControlsVisible(_ visible: Bool) {
        guard controlsVisible != visible else { return }
        controlsVisible = visible
        if !visible { clearSearch() }
    }

    public func setPrivacyConsent(_ granted: Bool) {
        if granted {
            guard isActive, isLive, access.configurationProblem == nil else { return }
            do { try store.recordConsent(for: privacyVersion) }
            catch { message = "无法保存隐私同意，尚未启用高德。"; return }
            privacyConsent = .granted
            message = nil
            applyProviderConsent()
        } else {
            privacyConsent = .declined
            endRun()
            clearSearch()
            applyProviderConsent()
            do { try store.revokeConsent() }
            catch { message = "无法删除同意记录。请在 iOS 设置中撤销定位，再重试撤回。" }
        }
    }

    public func requestLocation() {
        guard isActive, isLive, providerAllowed else { return }
        do { try provider.requestLocation() }
        catch { message = (error as? DriveNavigationProblem ?? .locationUnavailable).label }
    }

    // A prewarmed process must wait for foreground access to the protected app files.
    private func restoreProfileIfNeeded() {
        guard !restoredProfile else { return }
        restoredProfile = true
        do { preferences = try store.load() }
        catch { storeReadable = false; message = "通勤本地文件不可读。自动导航已禁用。" }
        do {
            if try store.hasConsent(for: privacyVersion) { privacyConsent = .granted }
        } catch {
            message = "无法读取上次的隐私同意。请重新查看说明并确认。"
        }
    }

    public func tick() {
        guard isActive else { return }
        refreshAccess()
        if isNavigating { provider.refreshGuidance(at: ProcessInfo.processInfo.systemUptime) }
        guard canEnableSmart else { return }
        var next = preferences
        guard let trip = trigger.claim(at: now(), presets: presets, isDemo: !isLive, access: access,
                                       idle: !isNavigating && !controlsVisible && !hasSearch && query.isEmpty,
                                       preferences: &next), save(next) else { return }
        start(trip.destination, occurrence: trip.occurrence)
    }

    public func setSmartEnabled(_ enabled: Bool) {
        guard preferences.enabled != enabled else { return }
        if enabled {
            refreshAccess()
            guard isActive, canEnableSmart else {
                message = "请同意隐私说明、授予精确定位并分别确认两处地点。"
                return
            }
        } else if automaticOccurrence != nil {
            endRun()
        }
        var next = preferences
        next.enabled = enabled
        if save(next) { message = nil }
    }

    public func override(on date: Date) -> CommuteDay? { preferences.overrides[CommuteSchedule.dayKey(date)] }

    public func setOverride(on date: Date, to day: CommuteDay?) {
        var next = preferences
        next.overrides[CommuteSchedule.dayKey(date)] = day
        _ = save(next)
    }

    public func isConfirmed(_ slot: CommuteSlot) -> Bool { preferences.confirmed(slot, presets: presets) != nil }

    public func forgetDestinations() {
        if automaticOccurrence != nil { endRun() }
        var next = preferences
        next.forgetDestinations()
        _ = save(next)
    }

    public func search(slot: CommuteSlot? = nil) async {
        guard canSearch else { return }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { message = "请输入地点名称。"; return }
        clearSearch(clearQuery: false)
        let id = UUID()
        searchID = id
        searchContext = SearchContext(query: query, slot: slot)
        do {
            let found = try await provider.search(query: query, city: "上海")
            guard searchID == id else { return }
            searchID = nil
            results = found
            if found.isEmpty { message = "未找到地点。请核对名称或楼号。" }
        } catch {
            guard searchID == id else { return }
            searchID = nil
            message = (error as? DriveNavigationProblem ?? .searchFailed).label
        }
    }

    public func select(_ place: DriveNavigationPlace) {
        guard let searchContext else { return }
        guard PlaceSelection.canSelect(place, for: searchContext.query, from: results) else {
            selection = nil
            message = "无法确认：楼号不符，或有无法区分的同名地点。"
            return
        }
        selection = place
        message = nil
    }

    public func confirmSelection() {
        refreshAccess()
        guard canConfirm, let place = selection, let searchContext else { return }
        if let slot = searchContext.slot {
            var next = preferences
            guard next.confirm(place, for: slot, query: searchContext.query, presets: presets), save(next) else { return }
            clearSearch()
            message = "已确认\(slot.label)通勤地点。"
        } else {
            clearSearch()
            suppressCurrentWindow()
            start(place, occurrence: nil)
        }
    }

    public func clearSearch(clearQuery: Bool = true) {
        let searching = searchID != nil
        searchID = nil
        searchContext = nil
        results = []
        selection = nil
        if clearQuery { query = "" }
        message = nil
        if searching { provider.cancelSearch() }
    }

    public func cancelNavigation() {
        guard isNavigating else { return }
        suppressCurrentWindow()
        endRun()
    }

    private func suppressCurrentWindow() {
        var next = preferences
        next.suppressWindow(at: now())
        _ = save(next)
    }

    private func applyProviderConsent() {
        let allowed = isLive && privacyConsent == .granted && provider.configurationProblem == nil
        if providerAllowed != allowed && (!allowed || isActive) {
            providerAllowed = allowed
            provider.setPrivacyConsent(allowed)
        }
        refreshAccess()
    }

    private func refreshAccess() {
        var latest = provider.access
        latest.consent = privacyConsent
        if !providerAllowed { latest.location = .undetermined }
        if latest != access { access = latest }
        if isNavigating && (!providerAllowed || latest.navigationProblem != nil) { endRun() }
    }

    private func start(_ place: DriveNavigationPlace, occurrence: CommuteOccurrence?) {
        let id = UUID()
        automaticOccurrence = occurrence
        run.begin(id)
        do {
            try provider.start(to: place, session: id) { [weak self] in
                guard let self, self.isActive, self.isLive, self.providerAllowed,
                      self.provider.access.navigationProblem == nil, self.run.session == id else { return false }
                guard let occurrence else { return true }
                return self.canEnableSmart && (!self.controlsVisible || self.run.hasStartedGPS)
                    && CommuteSchedule.occurrence(at: self.now(), overrides: self.preferences.overrides) == occurrence
                    && self.preferences.confirmed(occurrence.slot, presets: self.presets)?.id == place.id
            }
        } catch {
            automaticOccurrence = nil
            run.consume(.failed(session: id, reason: error as? DriveNavigationProblem ?? .navigationUnavailable))
        }
    }

    private func endRun() {
        guard isNavigating else { return }
        run.stopped(confirmed: provider.stopTrip())
        automaticOccurrence = nil
    }

    private func save(_ next: CommutePreferences) -> Bool {
        guard storeReadable else { return false }
        do { try store.save(next); preferences = next; return true }
        catch {
            storeReadable = false
            preferences.enabled = false
            message = "无法写入本地通勤设置。自动导航已禁用。"
            return false
        }
    }
}

public extension CommuteSlot {
    var label: String { self == .morning ? "上午" : "晚上" }
}

public extension DriveNavigationProblem {
    var label: String {
        switch self {
        case .sdkUnavailable: "高德 SDK 或导航资源不可用。"
        case .missingKey: "本机未配置此应用身份的高德 iOS Key。"
        case .consentRequired: "请先阅读并同意高德 SDK 隐私说明。"
        case .locationUnavailable: "启动导航需要 iOS 使用期间的精确定位。"
        case .searchFailed: "高德地点搜索失败。请核对网络与 iOS Key 的鉴权。"
        case .routeFailed: "高德未完成算路或未确认 GPS 启动。请核对定位、网络和鉴权。"
        case .navigationUnavailable: "高德导航暂不可用。请核对定位与鉴权后重试。"
        }
    }
}
