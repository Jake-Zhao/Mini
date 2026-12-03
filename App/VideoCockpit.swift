import Foundation
import JakeCore
import SwiftUI

@MainActor
func cockpitFaceTaps(onSingleTap: @escaping () -> Void, onDoubleTap: @escaping () -> Void) -> some Gesture {
    // Let the system rule out a double tap before running the single-tap action.
    TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { result in
        switch result {
        case .first: onDoubleTap()
        case .second: onSingleTap()
        }
    }
}

struct CockpitReadout {
    let isLive: Bool
    let speedKph: Double?
    let gear: Gear
    let rpm: String
    let hasLiveData: Bool
    let fuelLPer100Km: Double?

    init(isLive: Bool, connectionStatus _: String, speedKph: Double?, gear: Gear, rpm: String,
         hasLiveData: Bool = false, fuelLPer100Km: Double? = nil) {
        self.isLive = isLive
        self.speedKph = speedKph
        self.gear = gear
        self.rpm = rpm
        self.hasLiveData = hasLiveData
        self.fuelLPer100Km = fuelLPer100Km
    }

    var speed: String {
        guard let speedKph, (0...255).contains(speedKph) else { return "-" }
        return String(Int(speedKph.rounded()))
    }

    var modeNotice: String? {
        if !isLive { return "DEMO" }
        return hasLiveData ? nil : "LIVE · 暂无读数"
    }

    var liveRPM: String? {
        guard isLive, hasLiveData, let value = Int(rpm), (0...10_000).contains(value) else { return nil }
        return String(value)
    }

    var liveFuel: String? {
        // Match the OBD fuel cutoff while the speed and fuel readouts update.
        guard isLive, hasLiveData, let speedKph, (10...255).contains(speedKph),
              let fuelLPer100Km, fuelLPer100Km.isFinite, fuelLPer100Km >= 0 else { return nil }
        return fuelLPer100Km.formatted(.number.grouping(.never).precision(.fractionLength(1)))
    }
}

@MainActor
struct VideoCockpitView: View {
    let readout: CockpitReadout
    let style: CockpitGlyphStyle
    @ObservedObject var media: CockpitMediaStore
    let playsBackground: Bool
    let enterHUD: (@MainActor @Sendable () -> Void)?
    let openSettings: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { safeArea in
            let orientation = CockpitOrientation(size: safeArea.size)
            let selection = media.displaySelection(for: orientation)
            let rush = playsBackground && !reduceMotion && orientation == .landscape && selection == nil &&
                (readout.speedKph.map { $0 >= 30 } ?? false)
            let request = CockpitBackgroundView.Request(
                orientation: orientation, selection: selection, rush: rush,
                plays: playsBackground, reduceMotion: reduceMotion
            )
            CockpitForeground(readout: readout, style: style, orientation: orientation,
                              safeSize: safeArea.size, enterHUD: enterHUD, openSettings: openSettings)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    CockpitBackgroundView(request: request, media: media)
                        .equatable()
                        .ignoresSafeArea()
                }
        }
    }
}

@MainActor
private struct CockpitForeground: View {
    let readout: CockpitReadout
    let style: CockpitGlyphStyle
    let orientation: CockpitOrientation
    let safeSize: CGSize
    let enterHUD: (@MainActor @Sendable () -> Void)?
    let openSettings: () -> Void
    @ScaledMetric(relativeTo: .title3) private var gearHeight: CGFloat = 38

    var body: some View {
        let landscape = orientation == .landscape
        let horizontal: CGFloat = landscape ? 18 : 16
        let vertical: CGFloat = landscape ? 12 : 14
        let viewport = CGSize(width: max(0, safeSize.width - 2 * horizontal), height: max(0, safeSize.height - 2 * vertical))

        CockpitInstrumentContent(speed: readout.speed, gear: readout.gear.text, modeNotice: readout.modeNotice,
                                 rpm: readout.liveRPM, fuel: readout.liveFuel,
                                 style: style, landscape: landscape, viewport: viewport, gearHeight: gearHeight,
                                 enterHUD: enterHUD, openSettings: openSettings)
            .equatable()
            .frame(width: viewport.width, height: viewport.height)
            .padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .contentShape(Rectangle())
            .simultaneousGesture(cockpitFaceTaps(onSingleTap: { enterHUD?() }, onDoubleTap: openSettings))
    }
}

@MainActor
private struct CockpitInstrumentContent: View, Equatable {
    let speed: String
    let gear: String
    let modeNotice: String?
    let rpm: String?
    let fuel: String?
    let style: CockpitGlyphStyle
    let landscape: Bool
    let viewport: CGSize
    let gearHeight: CGFloat
    let enterHUD: (@MainActor @Sendable () -> Void)?
    let openSettings: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        // The actions read the current selection and context from the root owner.
        lhs.speed == rhs.speed && lhs.gear == rhs.gear && lhs.modeNotice == rhs.modeNotice &&
            lhs.rpm == rhs.rpm && lhs.fuel == rhs.fuel && lhs.style == rhs.style && lhs.landscape == rhs.landscape &&
            lhs.viewport == rhs.viewport && lhs.gearHeight == rhs.gearHeight &&
            (lhs.enterHUD == nil) == (rhs.enterHUD == nil)
    }

    var body: some View {
        let speedHeight = min(viewport.height * (landscape ? 0.42 : 0.26), viewport.width * 0.42)
        // Reserve width for the widest three-digit run in either installed font.
        let speedWidth = min(viewport.width * (landscape ? 0.76 : 0.92), speedHeight * 2.8)
        let badgeHeight = min(gearHeight, viewport.height * 0.19)
        let badgeWidth = min(badgeHeight * 2.2, speedWidth)

        ScrollView {
            CockpitInstrumentLayout(viewport: viewport, speedHeight: speedHeight, speedCenter: landscape ? 0.50 : 0.31) {
                topReadouts
                VStack(alignment: .trailing, spacing: 4) {
                    CockpitGlyphRun(text: speed, style: style, isSpeed: true)
                        .frame(width: speedWidth, height: speedHeight)
                        .shadow(color: .black.opacity(0.55), radius: 4, y: 2)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(speed == "-" ? Text("车速未知") : Text("车速 \(speed) 公里每小时"))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityHint("打开驾驶舱控制台")
                        .accessibilityAction { openSettings() }
                        .accessibilityActions {
                            if let enterHUD {
                                Button("打开前挡 HUD") { enterHUD() }
                            }
                        }
                    CockpitGlyphRun(text: gear, style: style)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .frame(width: badgeWidth, height: badgeHeight)
                        .modifier(CockpitInstrumentBadge())
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(gear == "-" ? Text("挡位未知") : Text("挡位 \(gear)"))
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .environment(\.layoutDirection, .leftToRight)
    }

    private var topReadouts: some View {
        let width = min(max(112, gearHeight * 2.9), max(0, (viewport.width - 12) / 2))
        return HStack(alignment: .top, spacing: 0) {
            if let modeNotice {
                topBadge(Text(verbatim: modeNotice), width: width, notice: true)
            } else if let rpm {
                topBadge(Text("\(rpm) RPM"), width: width)
                    .accessibilityLabel("发动机转速")
                    .accessibilityValue("\(rpm) 转每分钟")
            }
            Spacer(minLength: 0)
            if let fuel {
                topBadge(Text("\(fuel) L/100km"), width: width)
                    .accessibilityLabel("瞬时油耗")
                    .accessibilityValue("\(fuel) 升每百公里")
            }
        }
        .frame(width: viewport.width)
    }

    private func topBadge(_ label: Text, width: CGFloat, notice: Bool = false) -> some View {
        // Gear ink fills about 30 pt at the default size. Keep the paired numeric readouts
        // just below that, rather than reducing driving data to a footnote.
        let font: Font = notice ? .footnote.weight(.semibold) : .custom(style.postScriptName, fixedSize: gearHeight * 0.60)
        return label.font(font.monospacedDigit())
            .foregroundStyle(Color(red: 0.956, green: 0.969, blue: 0.941))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(minWidth: width, maxWidth: width, minHeight: 28)
            .modifier(CockpitInstrumentBadge())
    }
}

private struct CockpitInstrumentBadge: ViewModifier {
    func body(content: Content) -> some View {
        let shape = CockpitCutCorner()
        content
            .background(Color(red: 0.06, green: 0.11, blue: 0.09).opacity(0.96), in: shape)
            .overlay { shape.stroke(Color(red: 0.42, green: 0.56, blue: 0.50), lineWidth: 1) }
    }
}

private struct CockpitCutCorner: Shape {
    func path(in rect: CGRect) -> Path {
        let cut = min(7, rect.width / 4, rect.height / 4)
        var path = Path()
        path.addLines([
            CGPoint(x: rect.minX + cut, y: rect.minY), CGPoint(x: rect.maxX - cut, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY + cut), CGPoint(x: rect.maxX, y: rect.maxY - cut),
            CGPoint(x: rect.maxX - cut, y: rect.maxY), CGPoint(x: rect.minX + cut, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY - cut), CGPoint(x: rect.minX, y: rect.minY + cut),
        ])
        path.closeSubpath()
        return path
    }
}

/// Keep the speed on its preferred line when there is room and extend the
/// scroll content when larger text needs more height above it.
private struct CockpitInstrumentLayout: Layout {
    let viewport: CGSize
    let speedHeight: CGFloat
    let speedCenter: CGFloat
    private let gap: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = measure(subviews).reduce(gap) { $0 + $1.height }
        return CGSize(width: viewport.width, height: max(viewport.height, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let sizes = measure(subviews)
        let topRow = sizes[0], speedAndGear = sizes[1]
        let firstAvailable = bounds.minY + topRow.height + gap
        let lastAvailable = bounds.maxY - speedAndGear.height
        let preferred = bounds.minY + viewport.height * speedCenter - speedHeight / 2
        let speedTop = max(firstAvailable, min(lastAvailable, preferred))
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(topRow))
        subviews[1].place(at: CGPoint(x: bounds.midX, y: speedTop), anchor: .top, proposal: ProposedViewSize(speedAndGear))
    }

    private func measure(_ subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(ProposedViewSize(width: viewport.width, height: nil)) }
    }
}
