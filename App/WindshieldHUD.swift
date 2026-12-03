import Foundation
import JakeCore
import SwiftUI

@MainActor
struct WindshieldHUDView: View {
    let readout: WindshieldHUDReadout
    let style: CockpitGlyphStyle
    let mirror: WindshieldHUDMirror
    let guidance: WhiteBladeGuidance
    let openControls: () -> Void
    let exit: () -> Void
    @EnvironmentObject private var display: CockpitDisplayController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let event = WhiteBladeCameraWarning.Event(readout: readout, guidance: guidance)
        ZStack {
            Color.black.ignoresSafeArea()
            if case let .projection(calibration) = display.session.stage,
               let orientation = display.session.context.orientation {
                let transform = WindshieldHUDTransform(mount: calibration.mount, mirror: mirror, orientation: orientation)
                WhiteBladeCanvas(speed: readout.speedText, gear: readout.gearText, guidance: guidance,
                                 warning: reduceMotion && event != nil ? .steady : display.cameraWarning.phase(for: event),
                                 transform: transform, simulated: simulated)
            }
            // Touch coordinates and accessibility stay in normally readable interface space.
            Color.clear.ignoresSafeArea()
                .contentShape(Rectangle())
                .gesture(cockpitFaceTaps(onSingleTap: exit, onDoubleTap: openControls))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("前挡反射 HUD")
                .accessibilityValue(spokenReadout(event: event))
                .accessibilityHint("双击打开驾驶舱设置。可在操作中选择退出 HUD，返回驾驶舱。")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { openControls() }
                .accessibilityAction(named: Text("退出 HUD，返回驾驶舱")) { exit() }
                .accessibilityAction(.escape) { exit() }
                .accessibilityIdentifier("windshieldHUD.readout")
        }
        .persistentSystemOverlays(.hidden)
    }

    /// DEMO speed and the synthetic route are labelled on the glass, never passed off as LIVE.
    private var simulated: Bool { readout.isDemo || guidance.isSimulated }

    private func spokenReadout(event: WhiteBladeCameraWarning.Event?) -> Text {
        let speed = readout.speedKph.map { "车速 \($0) 公里每小时" } ?? "车速未知"
        let gear = readout.gearText == "-" ? "挡位未知" : "挡位 \(readout.gearText)"
        var fields = simulated ? ["DEMO 模拟", speed, gear] : [speed, gear]
        if let maneuver = guidance.maneuver, let meters = guidance.distanceMeters {
            fields.append("\(meters) 米后\(maneuver.spokenDescription)")
        }
        if !guidance.lanes.isEmpty {
            let recommended = guidance.lanes.enumerated().compactMap { index, lane in
                lane.recommended.isEmpty ? nil : String(index + 1)
            }
            fields.append("从左数推荐车道 \(recommended.joined(separator: "、"))")
        }
        if let limit = guidance.roadLimitKph { fields.append("路段限速 \(limit)") }
        if let event { fields.append("前方测速点限速 \(event.limitKph)，请减速") }
        return Text(verbatim: fields.joined(separator: "，"))
    }
}

/// Fit the fixed vehicle-coordinate design after accounting for its rotation.
/// Speed, gear, navigation and calibration marks share the same transform.
@MainActor
private struct WhiteBladeCanvas: View {
    let speed: String
    let gear: String
    let guidance: WhiteBladeGuidance
    var warning: WhiteBladeCameraWarning.Phase = .normal
    let transform: WindshieldHUDTransform
    var referenceMarks = false
    var simulated = false

    var body: some View {
        GeometryReader { viewport in
            let scale = transform.scale(toFit: viewport.size)
            if scale > 0 {
                let size = WindshieldHUDTransform.canvasSize
                WhiteBladeArtwork(speed: speed, gear: gear, guidance: guidance, warning: warning,
                                  referenceMarks: referenceMarks, simulated: simulated, scale: scale)
                    .frame(width: size.width * scale, height: size.height * scale)
                    .scaleEffect(x: CGFloat(transform.mirror.scaleX), y: CGFloat(transform.mirror.scaleY))
                    .rotationEffect(.degrees(transform.clockwiseDegrees))
                    .position(x: viewport.size.width / 2, y: viewport.size.height / 2)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor
private struct WhiteBladeArtwork: View {
    let speed: String
    let gear: String
    let guidance: WhiteBladeGuidance
    let warning: WhiteBladeCameraWarning.Phase
    let referenceMarks: Bool
    let simulated: Bool
    let scale: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            artwork
            WhiteBladeSpeedInk(speed: speed, warning: warning, scale: scale)
            if simulated {
                // Below the speed, clear of the chassis rails, lanes and gear.
                Text(verbatim: "DEMO")
                    .font(.custom(CockpitGlyphStyle.barlowCondensed.postScriptName, fixedSize: 30 * scale))
                    .tracking(6 * scale)
                    .foregroundStyle(WhiteBladeInk.amber)
                    .fixedSize()
                    .position(x: 480 * scale, y: 340 * scale)
            }
            glyphs(gear, width: 81, height: 46)
                .position(x: 821 * scale, y: 302 * scale)
            if let limit = guidance.roadLimitKph {
                Text("限")
                    .font(.system(size: 27 * scale, weight: .heavy))
                    .foregroundStyle(WhiteBladeInk.ivory)
                    .position(x: 778 * scale, y: 77 * scale)
                glyphs(String(limit), width: 79, height: 47)
                    .position(x: 837 * scale, y: 79 * scale)
            }
            if let meters = guidance.distanceMeters {
                distanceLabel(meters).position(x: 137 * scale, y: 245 * scale)
            }
        }
    }

    private var artwork: some View {
        Canvas(colorMode: .linear) { context, _ in
            var art = context
            art.scaleBy(x: scale, y: scale)
            art.fill(WhiteBladeInk.chassis, with: .color(WhiteBladeInk.ivory))
            if guidance.roadLimitKph != nil {
                var plate = art
                plate.translateBy(x: 826, y: 77)
                plate.scaleBy(x: 1.22, y: 1.22)
                plate.stroke(WhiteBladeInk.limitRail, with: .color(WhiteBladeInk.amber),
                             style: StrokeStyle(lineWidth: 6.6, lineCap: .square, lineJoin: .miter))
            }
            if let maneuver = guidance.maneuver { drawTurn(maneuver, in: art) }
            drawLanes(guidance.lanes, in: art)
            if referenceMarks {
                art.fill(WhiteBladeInk.triangle, with: .color(WhiteBladeInk.ivory))
                art.stroke(WhiteBladeInk.circle, with: .color(WhiteBladeInk.ivory), lineWidth: 3)
            }
        }
    }

    private func glyphs(_ text: String, width: CGFloat, height: CGFloat) -> some View {
        WhiteBladeGlyphs(text: text, color: WhiteBladeInk.ivory).frame(width: width * scale, height: height * scale)
    }

    private func distanceLabel(_ meters: Int) -> some View {
        let value = String(meters)
        return HStack(alignment: .bottom, spacing: 5 * scale) {
            glyphs(value, width: min(156, 28 * CGFloat(value.count)), height: 44)
            Text(verbatim: "m")
                .font(.custom(CockpitGlyphStyle.barlowCondensed.postScriptName, fixedSize: 33 * scale))
                .foregroundStyle(WhiteBladeInk.ivory)
                .fixedSize()
                .offset(y: 4 * scale)
        }
        .fixedSize()
    }

    private func drawTurn(_ maneuver: WhiteBladeManeuver, in context: GraphicsContext) {
        var icon = context
        let path = WhiteBladeInk.arrow(maneuver)
        // A curved arrow extends sideways from its stem. Center the silhouette.
        icon.translateBy(x: 137 - path.boundingRect.midX * 1.18, y: 141)
        icon.scaleBy(x: 1.18, y: 1.18)
        icon.fill(path, with: .color(WhiteBladeInk.ivory), style: FillStyle(eoFill: true))
        icon.fill(WhiteBladeInk.turnLug, with: .color(WhiteBladeInk.amber))
    }

    private func drawLanes(_ lanes: [WhiteBladeLane], in context: GraphicsContext) {
        guard !lanes.isEmpty else { return }
        let span = CGFloat(lanes.count - 1)
        let step = min(53, 204 / max(1, span))
        let branchScale = min(0.48, step / 133)
        let directions = WhiteBladeManeuver.allCases
        for (index, lane) in lanes.enumerated() {
            var cell = context
            cell.translateBy(x: 137 + (CGFloat(index) - span / 2) * step, y: 310)
            var branch = cell
            branch.scaleBy(x: branchScale, y: branchScale)
            for maneuver in directions where lane.allowed.contains(maneuver) {
                branch.fill(WhiteBladeInk.arrow(maneuver), with: .color(WhiteBladeInk.lane), style: FillStyle(eoFill: true))
            }
            for maneuver in directions where lane.recommended.contains(maneuver) {
                branch.fill(WhiteBladeInk.arrow(maneuver), with: .color(WhiteBladeInk.amber), style: FillStyle(eoFill: true))
            }
            if !lane.recommended.isEmpty { cell.fill(WhiteBladeInk.laneLug, with: .color(WhiteBladeInk.amber)) }
        }
    }
}

@MainActor
private struct WhiteBladeGlyphs: View {
    let text: String
    let color: Color
    var isSpeed = false

    var body: some View {
        // Use the atlas coverage once to tint the same Barlow tiles for speed and gear.
        color.mask { CockpitGlyphRun(text: text, style: .barlowCondensed, isSpeed: isSpeed) }
    }
}

@MainActor
private struct WhiteBladeSpeedInk: View {
    let speed: String
    let warning: WhiteBladeCameraWarning.Phase
    let scale: CGFloat
    @State private var finishedPulse: TimeInterval?

    private var pulseStart: TimeInterval? {
        if case let .pulsing(startedAt) = warning { return startedAt }
        return nil
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: pulseStart == nil || pulseStart == finishedPulse)) { _ in
            let ink = warning.ink(at: ProcessInfo.processInfo.systemUptime).map {
                Color(red: $0.red, green: $0.green, blue: $0.blue)
            }
            ZStack(alignment: .topLeading) {
                Canvas(colorMode: .linear) { context, _ in
                    var art = context
                    art.scaleBy(x: scale, y: scale)
                    art.fill(WhiteBladeInk.speedLugs, with: .color(ink ?? WhiteBladeInk.amber))
                }
                WhiteBladeGlyphs(text: speed, color: ink ?? WhiteBladeInk.ivory, isSpeed: true)
                    .frame(width: 365 * scale, height: 184 * scale)
                    .position(x: 480 * scale, y: 186 * scale)
            }
        }
        .task(id: pulseStart) {
            guard let started = pulseStart else { return }
            let remaining = started + WhiteBladeCameraWarning.pulseDuration - ProcessInfo.processInfo.systemUptime
            if remaining > 0 {
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            }
            if !Task.isCancelled { finishedPulse = started }
        }
    }
}

private enum WhiteBladeInk {
    static let ivory = Color(red: 245.0 / 255, green: 1, blue: 248.0 / 255)
    static let amber = Color(red: 1, green: 220.0 / 255, blue: 120.0 / 255)
    static let lane = Color(red: 155.0 / 255, green: 173.0 / 255, blue: 159.0 / 255)

    static let chassis = Path { path in
        path.addPath(polygon([(272, 146), (272, 108), (301, 79), (371, 79), (358, 91), (309, 91), (284, 116), (284, 136)]))
        path.addPath(polygon([(589, 305), (604, 292), (649, 292), (675, 266), (675, 246), (687, 235), (687, 274), (656, 305)]))
        path.addPath(polygon([(273, 189), (295, 189), (303, 181), (280, 181)]))
        path.addPath(polygon([(655, 194), (678, 194), (686, 186), (663, 186)]))
        path.addPath(polygon([(757, 327), (757, 284), (774, 267), (802, 267), (793, 276), (778, 276), (767, 288), (767, 317)]))
        path.addPath(polygon([(839, 336), (848, 327), (864, 327), (876, 314), (876, 290), (885, 281), (885, 318), (868, 336)]))
    }

    static let speedLugs = Path { path in
        path.addPath(polygon([(294, 79), (281, 92), (270, 92), (283, 79)]))
        path.addPath(polygon([(668, 305), (681, 292), (693, 292), (680, 305)]))
    }

    static let limitRail = Path { path in
        path.addLines([CGPoint(x: -59, y: -18), CGPoint(x: -46, y: -31), CGPoint(x: 35, y: -31), CGPoint(x: 51, y: -15)])
        path.addLines([CGPoint(x: 51, y: -13), CGPoint(x: 51, y: 18), CGPoint(x: 39, y: 31), CGPoint(x: -45, y: 31)])
        path.addLines([CGPoint(x: -59, y: 9), CGPoint(x: -59, y: 21)])
    }

    static let triangle = polygon([(28, 12), (42, 36), (14, 36)])
    static let circle = Path(ellipseIn: CGRect(x: 922, y: 354, width: 24, height: 24))
    static let turnLug = polygon([(-10, 50), (10, 50), (10, 56), (3, 63), (-10, 63)])
    static let laneLug = polygon([(-13, 27), (16, 27), (11, 32), (-13, 32)])

    private static let straight = polygon([(-10, 43), (-10, -18), (-28, -18), (0, -49), (28, -18), (10, -18), (10, 43)])
    private static let right = polygon([(-10, 43), (-10, 5), (17, -22), (34, -22), (34, -39), (62, -11),
                                        (34, 16), (34, 0), (25, 0), (10, 15), (10, 43)])
    private static let keepRight = polygon([(-10, 43), (-10, 6), (20, -24), (9, -35), (50, -40),
                                            (49, 2), (34, -9), (10, 15), (10, 43)])
    private static let uTurn = polygon([(-10, 43), (-10, -9), (-23, -22), (-31, -22), (-39, -14), (-39, 2),
                                        (-26, 2), (-48, 29), (-70, 2), (-59, 2), (-59, -22), (-39, -42),
                                        (-15, -42), (10, -17), (10, 43)])
    private static let roundabout = Path { path in
        path.move(to: CGPoint(x: -10, y: 43))
        path.addLine(to: CGPoint(x: -10, y: 15))
        path.addQuadCurve(to: CGPoint(x: -34, y: -14), control: CGPoint(x: -34, y: 6))
        path.addQuadCurve(to: CGPoint(x: 0, y: -47), control: CGPoint(x: -34, y: -47))
        path.addQuadCurve(to: CGPoint(x: 34, y: -14), control: CGPoint(x: 34, y: -47))
        path.addQuadCurve(to: CGPoint(x: 10, y: 15), control: CGPoint(x: 34, y: 6))
        path.addLine(to: CGPoint(x: 10, y: 43))
        path.closeSubpath()
        path.addEllipse(in: CGRect(x: -15, y: -29, width: 30, height: 30))
    }

    static func arrow(_ maneuver: WhiteBladeManeuver) -> Path {
        switch maneuver {
        case .straight: return straight
        case .left: return right.applying(CGAffineTransform(scaleX: -1, y: 1))
        case .right: return right
        case .keepLeft: return keepRight.applying(CGAffineTransform(scaleX: -1, y: 1))
        case .keepRight: return keepRight
        case .uTurn: return uTurn
        case .roundabout: return roundabout
        }
    }

    private static func polygon(_ points: [(CGFloat, CGFloat)]) -> Path {
        Path { path in
            path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
            path.closeSubpath()
        }
    }
}

@MainActor
struct WindshieldHUDCalibrationView: View {
    let mount: WindshieldHUDMount
    let initialMirror: WindshieldHUDMirror
    let save: (WindshieldHUDMirror) -> Void
    let cancel: () -> Void
    @EnvironmentObject private var display: CockpitDisplayController
    @State private var mirror: WindshieldHUDMirror

    init(mount: WindshieldHUDMount, style _: CockpitGlyphStyle, initialMirror: WindshieldHUDMirror,
         save: @escaping (WindshieldHUDMirror) -> Void, cancel: @escaping () -> Void) {
        self.mount = mount
        self.initialMirror = initialMirror
        self.save = save
        self.cancel = cancel
        _mirror = State(initialValue: initialMirror)
    }

    var body: some View {
        GeometryReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("停车校准 · 示例（非实车）").font(.headline).accessibilityAddTraits(.isHeader)
                    Text("停车后横放并固定手机，选择听筒所在短边朝向。调整镜像，直到玻璃上正读 27 和 D3，▲ 在左上，○ 在右下。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let orientation = display.session.context.orientation {
                        WhiteBladeCanvas(speed: "27", gear: "D3", guidance: .empty,
                                         transform: .init(mount: mount, mirror: mirror, orientation: orientation),
                                         referenceMarks: true)
                            .frame(height: page.size.height * 0.49)
                    }
                    Picker("手机顶边朝向", selection: Binding(get: { mount.top }, set: { @MainActor @Sendable [display] in
                        display.chooseCalibrationTop($0)
                    })) {
                        ForEach(WindshieldHUDTop.allCases, id: \.self) { side in Text(side.label).tag(side) }
                    }
                    .pickerStyle(.segmented)
                    Picker("镜像补偿", selection: $mirror) {
                        ForEach(WindshieldHUDMirror.allCases, id: \.self) { candidate in
                            Text(candidate.label).tag(candidate)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("windshieldHUD.mirror")
                    HStack {
                        Button("取消校准", action: cancel).frame(minHeight: 44)
                        Spacer()
                        Button("确认正读，保存校准") { save(mirror) }
                            .buttonStyle(.borderedProminent)
                            .frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onChange(of: mount) { _, _ in mirror = initialMirror }
        .background(Color.black.ignoresSafeArea())
        .accessibilityAction(.escape) { cancel() }
    }
}

struct WindshieldHUDPausedView: View {
    let reason: WindshieldHUDSession.Pause
    let openControls: () -> Void
    let exit: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("前挡 HUD 已暂停").font(.title2).accessibilityAddTraits(.isHeader)
                Text(reason.message).foregroundStyle(.secondary)
                Button("打开 HUD 设置", action: openControls).buttonStyle(.borderedProminent)
                Button("返回驾驶舱", action: exit).frame(minHeight: 44)
            }
            .frame(maxWidth: 500, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityAction(.escape) { exit() }
    }
}

@MainActor
struct WindshieldHUDSettingsView: View {
    @ObservedObject var display: CockpitDisplayController
    let isLive: Bool
    let request: (WindshieldHUDSession.Request) -> Void
    let returnToCockpit: () -> Void
    @AppStorage(WindshieldHUDTop.preferenceKey) private var top: WindshieldHUDTop = .vehicleLeft

    var body: some View {
        let state = display.session
        let mount = WindshieldHUDMount(top: top)
        let calibration = display.calibration(for: mount)
        Form {
            Section("摆向") {
                Picker("手机顶边朝向", selection: $top) {
                    ForEach(WindshieldHUDTop.allCases, id: \.self) { side in Text(side.label).tag(side) }
                }
                Text("有听筒或灵动岛的短边是手机顶边。以车辆朝前的左右为准，横放并固定手机。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("当前摆向", value: calibration?.mirror.label ?? "未校准")
                Button("在前挡玻璃上校准") { request(.calibrate(mount)) }
                    .disabled(state.blocker(for: .calibrate(mount)) != nil)
                Text("仅停车时校准。手机须固定稳妥，避开驾驶视线和气囊。换车、摆向或位置时重新确认校准。校准使用当前系统亮度。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if !isLive {
                    Text("DEMO 投射显示模拟车速、挡位和模拟导航，画面下方标注 DEMO。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if !state.context.highBrightnessAllowed {
                    Text(WindshieldHUDSession.Pause.power.message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("停车校准")
            } footer: {
                Text("保存后，在驾驶舱单击画面进入前挡 HUD。投射中单击返回，双击任一画面打开驾驶舱设置首页。")
            }
        }
        .navigationTitle("前挡反射 HUD")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("返回驾驶舱", action: returnToCockpit) }
        }
    }
}

extension WindshieldHUDTop {
    static let preferenceKey = "cockpit.windshieldHUD.hardwareTop"
    fileprivate var label: String { self == .vehicleLeft ? "车左" : "车右" }
}

private extension WindshieldHUDMirror {
    var label: String {
        switch self {
        case .identity: return "不翻转"
        case .horizontal: return "左右翻"
        case .vertical: return "上下翻"
        case .halfTurn: return "转 180°"
        }
    }
}

private extension WindshieldHUDSession.Pause {
    var message: String {
        switch self {
        case .focus: return "画面失去焦点，高亮已退出。请在停车时重新确认摆向。"
        case .controls: return "高亮已退出。请在停车时重新确认摆向。"
        case .display: return "前挡 HUD 只支持 iPhone 内建主屏。"
        case .orientation: return "暂时无法确定系统界面方向。请在停车时重试。"
        case .power: return "设备处于低电量模式或受到温控限制。请使用直读驾驶舱。"
        }
    }
}

private extension WhiteBladeManeuver {
    var spokenDescription: String {
        switch self {
        case .straight: return "直行"
        case .left: return "左转"
        case .right: return "右转"
        case .keepLeft: return "靠左"
        case .keepRight: return "靠右"
        case .uTurn: return "掉头"
        case .roundabout: return "进入环岛"
        }
    }
}
