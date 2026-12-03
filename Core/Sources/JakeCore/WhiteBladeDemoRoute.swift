/// A fixed synthetic route for DEMO. Progress comes only from the DEMO speed
/// integrated in metres per second, so a stopped or unknown-speed demo car holds its place.
/// Nothing here comes from a provider, a location or a vehicle.
public struct WhiteBladeDemoRoute: Equatable, Sendable {
    struct Camera: Equatable, Sendable {
        let limitKph: Int
        /// The camera point, measured as remaining distance to the leg's maneuver.
        let atRemainingMeters: Double
    }

    struct Leg: Equatable, Sendable {
        let maneuver: WhiteBladeManeuver
        let lengthMeters: Double
        let roadLimitKph: Int?
        let lanes: [WhiteBladeLane]
        let lanesWithinMeters: Double
        let camera: Camera?
    }

    /// A camera is announced at most this far ahead and withdrawn once passed.
    static let cameraNoticeMeters = 500.0
    /// A long frame gap (pause, background) must not jump the route forward.
    static let maxStepSeconds = 0.5
    /// The shown distance moves in whole steps, like a navigation readout, not every frame.
    static let distanceStepMeters = 10.0

    static let legs: [Leg] = {
        func lane(_ allowed: Set<WhiteBladeManeuver>, _ recommended: Set<WhiteBladeManeuver> = []) -> WhiteBladeLane {
            WhiteBladeLane(allowed: allowed, recommended: recommended)
        }
        return [
            Leg(maneuver: .right, lengthMeters: 620, roadLimitKph: 60,
                lanes: [lane([.left]), lane([.straight]), lane([.straight]), lane([.straight, .right], [.right])],
                lanesWithinMeters: 300, camera: Camera(limitKph: 60, atRemainingMeters: 180)),
            Leg(maneuver: .keepLeft, lengthMeters: 900, roadLimitKph: 80,
                lanes: [lane([.straight], [.straight]), lane([.straight], [.straight]), lane([.straight]), lane([.straight])],
                lanesWithinMeters: 350, camera: nil),
            Leg(maneuver: .left, lengthMeters: 480, roadLimitKph: 50,
                lanes: [lane([.left, .uTurn], [.left]), lane([.left], [.left]), lane([.straight]), lane([.straight, .right])],
                lanesWithinMeters: 250, camera: Camera(limitKph: 50, atRemainingMeters: 120)),
            Leg(maneuver: .uTurn, lengthMeters: 360, roadLimitKph: 40,
                lanes: [lane([.uTurn], [.uTurn]), lane([.left]), lane([.straight])],
                lanesWithinMeters: 200, camera: nil),
            Leg(maneuver: .roundabout, lengthMeters: 750, roadLimitKph: 60, lanes: [], lanesWithinMeters: 0, camera: nil),
            Leg(maneuver: .straight, lengthMeters: 1200, roadLimitKph: 80, lanes: [], lanesWithinMeters: 0,
                camera: Camera(limitKph: 80, atRemainingMeters: 300)),
            Leg(maneuver: .keepRight, lengthMeters: 540, roadLimitKph: 80,
                lanes: [lane([.straight]), lane([.straight]), lane([.straight], [.straight]), lane([.straight], [.straight])],
                lanesWithinMeters: 300, camera: nil),
        ]
    }()

    static var lapMeters: Double { legs.reduce(0) { $0 + $1.lengthMeters } }

    public private(set) var lap = 0
    public private(set) var leg = 0
    private var traveledMeters = 0.0

    public init() {}

    public mutating func reset() { self = Self() }

    public mutating func advance(speedKph: Double?, seconds: Double) {
        guard let speedKph, speedKph.isFinite, speedKph > 0, speedKph <= 255,
              seconds.isFinite, seconds > 0 else { return }
        var meters = speedKph / 3.6 * min(seconds, Self.maxStepSeconds)
        while meters > 0 {
            let left = Self.legs[leg].lengthMeters - traveledMeters
            if meters < left {
                traveledMeters += meters
                return
            }
            meters -= left
            traveledMeters = 0
            leg += 1
            if leg == Self.legs.count {
                leg = 0
                lap += 1
            }
        }
    }

    public var guidance: WhiteBladeGuidance {
        let current = Self.legs[leg]
        let remaining = current.lengthMeters - traveledMeters
        let camera = current.camera.flatMap { camera in
            remaining > camera.atRemainingMeters && remaining - camera.atRemainingMeters <= Self.cameraNoticeMeters ? camera : nil
        }
        return WhiteBladeGuidance(
            maneuver: current.maneuver,
            distanceMeters: Int((remaining / Self.distanceStepMeters).rounded(.up) * Self.distanceStepMeters),
            lanes: remaining <= current.lanesWithinMeters ? current.lanes : [],
            roadLimitKph: current.roadLimitKph, cameraLimitKph: camera?.limitKph,
            cameraID: camera.map { _ in "demo-\(lap)-\(leg)" }, simulated: true
        )
    }
}
