/// Public, address-free data that may cross from an active navigation session into the cockpit.
/// Provider identities, precise coordinates, search terms and POIs never belong in this snapshot.
public enum WhiteBladeManeuver: String, CaseIterable, Hashable, Sendable {
    case straight, left, right, keepLeft, keepRight, uTurn, roundabout
}

public struct WhiteBladeLane: Equatable, Sendable {
    public let allowed: Set<WhiteBladeManeuver>
    public let recommended: Set<WhiteBladeManeuver>

    public init(allowed: Set<WhiteBladeManeuver>, recommended: Set<WhiteBladeManeuver>) {
        self.allowed = allowed
        self.recommended = recommended
    }
}

public struct WhiteBladeGuidance: Equatable, Sendable {
    public static let empty = Self()
    public let maneuver: WhiteBladeManeuver?
    public let distanceMeters: Int?
    public let lanes: [WhiteBladeLane]
    public let roadLimitKph: Int?
    public let cameraLimitKph: Int?
    /// An opaque event identity scoped to the current route. Not a location or provider POI ID.
    public let cameraID: String?
    /// DEMO's synthetic route. It may pair only with a DEMO readout.
    public let isSimulated: Bool

    public init(maneuver: WhiteBladeManeuver? = nil, distanceMeters: Int? = nil,
                lanes: [WhiteBladeLane] = [], roadLimitKph: Int? = nil,
                cameraLimitKph: Int? = nil, cameraID: String? = nil, simulated: Bool = false) {
        isSimulated = simulated
        let distance = distanceMeters.flatMap { $0 >= 0 ? $0 : nil }
        self.maneuver = distance == nil ? nil : maneuver
        self.distanceMeters = maneuver == nil ? nil : distance
        // Never drop just one bad lane and shift the apparent positions of the rest.
        self.lanes = (1...6).contains(lanes.count) && lanes.contains(where: { !$0.recommended.isEmpty }) &&
            lanes.allSatisfy { !$0.allowed.isEmpty && $0.recommended.isSubset(of: $0.allowed) } ? lanes : []
        self.roadLimitKph = roadLimitKph.flatMap { $0 > 0 ? $0 : nil }
        let camera = cameraLimitKph.flatMap { $0 > 0 ? $0 : nil }
        let identified = cameraID.map { !$0.isEmpty } == true
        self.cameraLimitKph = identified ? camera : nil
        self.cameraID = camera == nil || !identified ? nil : cameraID
    }
}
