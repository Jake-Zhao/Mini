import Foundation

/// A LIVE readout takes only resolved LIVE telemetry. A DEMO readout is marked
/// so the HUD labels it and it never pairs with real guidance. The parking
/// calibration artwork is separate from both.
public struct WindshieldHUDReadout: Equatable {
    public static let unknown = Self(live: nil)

    public let speedKph: Int?
    public let gear: Gear
    public let isDemo: Bool

    public init(live: HUDState?) {
        isDemo = false
        guard let live, live.origin == .live else {
            speedKph = nil
            gear = .unknown
            return
        }
        speedKph = live.speedKph.flatMap { (0...255).contains($0) ? Int($0.rounded()) : nil }
        gear = live.gear
    }

    /// Values the user picked or the DEMO sequence produced, never vehicle data.
    public init(demo speedKph: Double?, gear: Gear) {
        isDemo = true
        self.speedKph = speedKph.flatMap { (0...255).contains($0) ? Int($0.rounded()) : nil }
        self.gear = gear
    }

    public var speedText: String { speedKph.map(String.init) ?? "-" }
    public var gearText: String { gear.text }
}

public enum WindshieldHUDTop: String, CaseIterable { case vehicleLeft, vehicleRight }

/// UIKit interface directions. The physical phone top is on the left in
/// `.landscapeRight` and on the right in `.landscapeLeft`.
public enum WindshieldHUDOrientation: CaseIterable, Equatable {
    case portrait, portraitUpsideDown, landscapeLeft, landscapeRight

    fileprivate var turnsToHardwarePortrait: Int {
        switch self {
        case .portrait: return 0
        case .portraitUpsideDown: return 2
        case .landscapeLeft: return -1
        case .landscapeRight: return 1
        }
    }
}

public struct WindshieldHUDMount: Equatable {
    public let top: WindshieldHUDTop

    public init(top: WindshieldHUDTop) { self.top = top }

    public var calibrationKey: String { "cockpit.windshieldHUD.v2.\(top.rawValue)" }

    fileprivate var alignedLandscape: WindshieldHUDOrientation {
        top == .vehicleLeft ? .landscapeRight : .landscapeLeft
    }

    /// V1 stored compensation in the then-current interface axes. An opposite
    /// landscape saved in those axes needs an extra half-turn in vehicle axes.
    public func legacyMirror(load: (String) -> WindshieldHUDMirror?) -> WindshieldHUDMirror? {
        let prefix = "cockpit.windshieldHUD.v1.\(top.rawValue)."
        let aligned = alignedLandscape == .landscapeRight ? "right" : "left"
        let opposite = aligned == "right" ? "left" : "right"
        let saved = load(prefix + aligned)
        let converted: WindshieldHUDMirror?
        switch load(prefix + opposite) {
        case .identity?: converted = .halfTurn
        case .horizontal?: converted = .vertical
        case .vertical?: converted = .horizontal
        case .halfTurn?: converted = .identity
        case nil: converted = nil
        }
        // Conflicting older confirmations need one new confirmation in vehicle axes.
        if let saved, let converted, saved != converted { return nil }
        return saved ?? converted
    }
}

/// Defined in the normally readable landscape canvas, with x right and y down.
public enum WindshieldHUDMirror: String, CaseIterable, Sendable {
    case identity, horizontal, vertical, halfTurn

    public var scaleX: Double { self == .horizontal || self == .halfTurn ? -1 : 1 }
    public var scaleY: Double { self == .vertical || self == .halfTurn ? -1 : 1 }
}

public struct WindshieldHUDCalibration: Equatable {
    public let mount: WindshieldHUDMount
    public let mirror: WindshieldHUDMirror

    public init(mount: WindshieldHUDMount, mirror: WindshieldHUDMirror) {
        self.mount = mount
        self.mirror = mirror
    }
}

/// Reflect in vehicle coordinates before rotating into the current interface.
public struct WindshieldHUDTransform: Equatable {
    public static let canvasSize = CGSize(width: 960, height: 390)

    public let mirror: WindshieldHUDMirror
    private let quarterTurns: Int

    public var clockwiseDegrees: Double { quarterTurns == 3 ? -90 : Double(quarterTurns) * 90 }

    public init(mount: WindshieldHUDMount, mirror: WindshieldHUDMirror, orientation: WindshieldHUDOrientation) {
        self.mirror = mirror
        let difference = mount.alignedLandscape.turnsToHardwarePortrait - orientation.turnsToHardwarePortrait
        quarterTurns = (difference + 4) % 4
    }

    /// Map a vector measured from the canvas center into interface coordinates.
    public func orient(_ offset: CGPoint) -> CGPoint {
        let x = offset.x * CGFloat(mirror.scaleX)
        let y = offset.y * CGFloat(mirror.scaleY)
        switch quarterTurns {
        case 1: return CGPoint(x: -y, y: x)
        case 2: return CGPoint(x: -x, y: -y)
        case 3: return CGPoint(x: y, y: -x)
        default: return CGPoint(x: x, y: y)
        }
    }

    public func scale(toFit viewport: CGSize) -> CGFloat {
        let bounds = orient(CGPoint(x: Self.canvasSize.width, y: Self.canvasSize.height))
        return max(0, min(viewport.width / abs(bounds.x), viewport.height / abs(bounds.y)))
    }
}

/// One foreground driving presentation in the app's single iPhone window.
public struct WindshieldHUDSession: Equatable {
    public struct Context: Equatable {
        public let isActive: Bool
        public let hasBuiltInDisplay: Bool
        public let orientation: WindshieldHUDOrientation?
        public let highBrightnessAllowed: Bool

        /// LIVE and DEMO both project. The readout and guidance carry their own source.
        public init(isActive: Bool = false, hasBuiltInDisplay: Bool = false, orientation: WindshieldHUDOrientation? = nil,
                    highBrightnessAllowed: Bool = true) {
            self.isActive = isActive
            self.hasBuiltInDisplay = hasBuiltInDisplay
            self.orientation = orientation
            self.highBrightnessAllowed = highBrightnessAllowed
        }
    }

    public enum Pause: Equatable { case focus, controls, display, orientation, power }
    public enum Stage: Equatable {
        case cockpit, calibration(WindshieldHUDMount), projection(WindshieldHUDCalibration), paused(Pause)
    }
    public enum Request: Equatable { case calibrate(WindshieldHUDMount) }
    public enum Demand: Equatable { case none, cockpit, projection }

    public private(set) var context = Context()
    public private(set) var controlsOpen = false
    public private(set) var pending: Request?
    public private(set) var stage: Stage = .cockpit

    public init() {}

    public var demand: Demand {
        guard context.isActive, !controlsOpen else { return .none }
        switch stage {
        case .cockpit: return .cockpit
        case .projection: return .projection
        case .calibration, .paused: return .none
        }
    }

    private var calibrationBlocker: Pause? {
        guard context.isActive else { return .focus }
        guard context.hasBuiltInDisplay else { return .display }
        return context.orientation == nil ? .orientation : nil
    }

    private var projectionBlocker: Pause? {
        if let calibrationBlocker { return calibrationBlocker }
        return context.highBrightnessAllowed ? nil : .power
    }

    public func blocker(for request: Request) -> Pause? {
        switch request {
        case .calibrate: return calibrationBlocker
        }
    }

    public mutating func update(_ context: Context) {
        self.context = context
        if let pending, blocker(for: pending) != nil { self.pending = nil }
        switch stage {
        case .calibration:
            if let calibrationBlocker { stage = .paused(calibrationBlocker) }
        case .projection:
            if let projectionBlocker { stage = .paused(projectionBlocker) }
        case .cockpit, .paused: break
        }
    }

    public mutating func openControls() {
        controlsOpen = true
        switch stage {
        case .calibration, .projection: stage = .paused(.controls)
        case .cockpit, .paused: break
        }
    }

    public func cockpitEntry(top: WindshieldHUDTop, calibration: WindshieldHUDCalibration?) -> Stage? {
        guard stage == .cockpit, !controlsOpen, pending == nil, projectionBlocker == nil else { return nil }
        let mount = WindshieldHUDMount(top: top)
        guard let calibration else { return .calibration(mount) }
        return calibration.mount == mount ? .projection(calibration) : nil
    }

    @discardableResult
    public mutating func enterFromCockpit(top: WindshieldHUDTop, calibration: WindshieldHUDCalibration?) -> Bool {
        guard let entry = cockpitEntry(top: top, calibration: calibration) else { return false }
        stage = entry
        return true
    }

    public mutating func chooseCalibrationTop(_ top: WindshieldHUDTop) {
        guard case .calibration = stage else { return }
        stage = .calibration(.init(top: top))
    }

    /// Arm while settings are visible, then show calibration after dismissal.
    public mutating func request(_ request: Request) -> Bool {
        guard controlsOpen, pending == nil, blocker(for: request) == nil else { return false }
        pending = request
        return true
    }

    public mutating func dismissControls() {
        controlsOpen = false
        let request = pending
        pending = nil
        if case let .calibrate(mount)? = request {
            stage = calibrationBlocker.map(Stage.paused) ?? .calibration(mount)
        } else {
            stage = .cockpit
        }
    }

    public mutating func exit() {
        pending = nil
        stage = .cockpit
    }
}

/// The camera fields are already scoped to one confirmed point ahead on the
/// active route by the guidance producer. A road limit alone cannot arm this warning,
/// and LIVE speed never pairs with a simulated camera (or DEMO speed with a real one).
public struct WhiteBladeCameraWarning: Equatable {
    public struct Event: Equatable {
        fileprivate let id: String
        public let limitKph: Int

        public init?(readout: WindshieldHUDReadout, guidance: WhiteBladeGuidance) {
            guard readout.isDemo == guidance.isSimulated,
                  let id = guidance.cameraID, let limit = guidance.cameraLimitKph,
                  let speed = readout.speedKph, speed > limit else { return nil }
            self.id = id
            limitKph = limit
        }
    }

    public struct Ink: Equatable {
        public let red: Double
        public let green: Double
        public let blue: Double

        init(_ red: Double, _ green: Double, _ blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        fileprivate func mixed(with target: Self, fraction: Double) -> Self {
            Self(red + (target.red - red) * fraction,
                 green + (target.green - green) * fraction,
                 blue + (target.blue - blue) * fraction)
        }
    }

    public enum Phase: Equatable {
        case normal, pulsing(startedAt: TimeInterval), steady

        public func ink(at now: TimeInterval) -> Ink? {
            let steady = Ink(1, 134.0 / 255, 124.0 / 255)
            switch self {
            case .normal: return nil
            case .steady: return steady
            case .pulsing(let startedAt):
                let duration = WhiteBladeCameraWarning.pulseDuration
                guard now < startedAt + duration else { return steady }
                let progress = max(0, (now - startedAt) / duration)
                let ivory = Ink(245.0 / 255, 1, 248.0 / 255)
                let hot = Ink(1, 91.0 / 255, 76.0 / 255)
                let wave = (1 - cos(4 * .pi * progress)) / 2
                return ivory.mixed(with: steady, fraction: progress).mixed(with: hot, fraction: wave)
            }
        }
    }

    public static let pulseDuration: TimeInterval = 2.6
    private static let restartDelay: TimeInterval = 2.0
    private var cameraID: String?
    private var phase: Phase?
    private var lastEndedAt: TimeInterval?

    public init() {}

    public mutating func update(_ event: Event?, presenting: Bool, reduceMotion: Bool, at now: TimeInterval) {
        if cameraID != event?.id {
            if cameraID != nil { lastEndedAt = now }
            cameraID = event?.id
            phase = nil
        }
        guard event != nil else { return }
        switch phase {
        case nil where presenting:
            let coolingDown = lastEndedAt.map { now - $0 < Self.restartDelay } ?? false
            phase = reduceMotion || coolingDown ? .steady : .pulsing(startedAt: now)
        case let .pulsing(startedAt)? where !presenting || reduceMotion || now >= startedAt + Self.pulseDuration:
            phase = .steady
        default: break
        }
    }

    public func phase(for event: Event?) -> Phase {
        guard let event else { return .normal }
        return event.id == cameraID ? phase ?? .normal : .normal
    }
}
