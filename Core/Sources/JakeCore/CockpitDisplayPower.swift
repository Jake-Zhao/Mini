/// In-memory ownership of a single window's display settings. UIKit applies
/// the returned changes; a nil value means leave that setting alone.
public struct CockpitDisplayPower {
    public struct Changes {
        public fileprivate(set) var brightness: Double?
        public fileprivate(set) var idleTimerDisabled: Bool?
    }

    private enum BrightnessLease { case off, owned(baseline: Double), unowned }
    private static let maximum = 1.0
    private var brightnessLease = BrightnessLease.off
    private var idleTimerBaseline: Bool?

    public init() {}

    public mutating func brightnessChanged(to current: Double) {
        // Notifications don't say who changed it. A user or the system wins,
        // even if the value later returns to the maximum during this session.
        if case .owned = brightnessLease, current != Self.maximum { brightnessLease = .unowned }
    }

    public mutating func update(demand: WindshieldHUDSession.Demand, brightness: Double?,
                                idleTimerDisabled: Bool) -> Changes {
        var changes = Changes()
        if let brightness { brightnessChanged(to: brightness) }
        if demand == .projection {
            if case .off = brightnessLease {
                if let brightness, brightness != Self.maximum {
                    brightnessLease = .owned(baseline: brightness)
                    changes.brightness = Self.maximum
                } else {
                    brightnessLease = .unowned
                }
            }
        } else {
            if case .owned(let baseline) = brightnessLease, brightness == Self.maximum {
                changes.brightness = baseline
            }
            brightnessLease = .off
        }

        if demand != .none {
            if idleTimerBaseline == nil {
                idleTimerBaseline = idleTimerDisabled
                if !idleTimerDisabled { changes.idleTimerDisabled = true }
            }
        } else if let baseline = idleTimerBaseline {
            if !baseline && idleTimerDisabled { changes.idleTimerDisabled = false }
            idleTimerBaseline = nil
        }
        return changes
    }
}
