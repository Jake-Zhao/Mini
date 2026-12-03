import Foundation
import JakeCore

/// Bound to one SDK receiver at registration. Even equal session/revision numbers do not identify a receiver.
public struct RouteStamp: Equatable, Sendable {
    public let session: UUID
    public let revision: UInt64
    private let receiver = UUID()

    public init(session: UUID, revision: UInt64) {
        self.session = session
        self.revision = revision
    }
}

public struct NavigationPosition: Equatable, Comparable, Sendable {
    public let segment: Int
    public let link: Int

    public init(segment: Int, link: Int) {
        self.segment = segment
        self.link = link
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.segment, lhs.link) < (rhs.segment, rhs.link)
    }
}

/// Private to the navigation pipeline. Only a randomly allocated ID crosses into JakeCore.
public struct NavigationCamera {
    public let type: Int
    public let limitKph: Int
    public let remainingMeters: Int
    fileprivate let point: CameraPoint

    public init(type: Int, limitKph: Int, remainingMeters: Int, latitude: Double, longitude: Double) {
        self.type = type
        self.limitKph = limitKph
        self.remainingMeters = remainingMeters
        point = CameraPoint(latitude: latitude, longitude: longitude)
    }
}

private struct CameraPoint: Hashable {
    let latitude: Double
    let longitude: Double

    var valid: Bool {
        (-90...90).contains(latitude) && (-180...180).contains(longitude) && (latitude != 0 || longitude != 0)
    }
}

public enum NavigationPacket {
    case frame(NavigationPosition, icon: Int, segmentMeters: Int, routeMeters: Int)
    case matchedFix(NavigationPosition, fixUptime: TimeInterval)
    case locationUnavailable
    case lanes(background: String, selected: String)
    case hideLanes
    case roadLimit(Int)
    case cameras([NavigationCamera])
}

public struct RouteGuidanceGate {
    private struct Frame {
        let position: NavigationPosition
        let maneuver: WhiteBladeManeuver
        let segmentMeters: Int
        let routeMeters: Int
        let uptime: TimeInterval
    }

    private struct Fix {
        let position: NavigationPosition
        let uptime: TimeInterval
    }

    private struct Camera {
        let point: CameraPoint
        let limitKph: Int
        let passAtRouteMeters: Int
        let received: TimeInterval
    }

    private enum Detail: Hashable { case lanes, roadLimit, camera }
    private enum Hint {
        case lanes([WhiteBladeLane])
        case roadLimit(Int)
        case camera(Camera)
    }

    private struct Pending {
        let hint: Hint
        let position: NavigationPosition
        let uptime: TimeInterval
    }

    private static let freshness: TimeInterval = 3
    private var stamp: RouteStamp?
    private var routeUID: UInt?
    private var lengths: [Int] = []
    private var linkCounts: [Int] = []
    private var routeCameras: Set<CameraPoint> = []
    private var cameraSession: UUID?
    private var cameraIDs: [CameraPoint: String] = [:]
    private var cameraPassMeters: [CameraPoint: Int] = [:]
    private var gpsConfirmed = false
    private var lastUptime = -Double.infinity
    private var lastPosition: NavigationPosition?
    private var frame: Frame?
    private var fix: Fix?
    private var pending: [Detail: Pending] = [:]
    private var lanes: [WhiteBladeLane] = []
    private var roadLimit: Int?
    private var camera: Camera?
    private var published = WhiteBladeGuidance.empty

    public init() {}

    public mutating func begin(_ stamp: RouteStamp) {
        retireGeneration()
        if cameraSession != stamp.session {
            cameraIDs.removeAll()
            cameraSession = stamp.session
        }
        self.stamp = stamp
    }

    public mutating func retireGeneration() {
        let ids = cameraIDs
        let session = cameraSession
        self = RouteGuidanceGate()
        cameraIDs = ids
        cameraSession = session
    }

    public mutating func install(stamp: RouteStamp, routeUID: UInt, segmentLengths: [Int],
                                 linkCounts: [Int], cameras: [NavigationCamera]) -> Bool {
        guard self.stamp == stamp, self.routeUID == nil, routeUID != 0, !segmentLengths.isEmpty,
              segmentLengths.count == linkCounts.count, segmentLengths.allSatisfy({ $0 >= 0 }),
              linkCounts.allSatisfy({ $0 >= 0 }) else { return false }
        self.routeUID = routeUID
        lengths = segmentLengths
        self.linkCounts = linkCounts
        // Count every route entry at a point. Multiple occurrences cannot identify one traversal.
        let indexed = Dictionary(grouping: cameras.filter { $0.point.valid }, by: \.point)
        routeCameras = Set(indexed.compactMap { point, occurrences in
            occurrences.count == 1 && occurrences[0].type == 0 ? point : nil
        })
        return true
    }

    public mutating func confirmGPS(_ stamp: RouteStamp) -> Bool {
        guard self.stamp == stamp, routeUID != nil, !gpsConfirmed else { return false }
        gpsConfirmed = true
        return true
    }

    public mutating func receive(stamp: RouteStamp, routeUID: UInt, packet: NavigationPacket,
                                 uptime: TimeInterval, deliveredAt: TimeInterval? = nil) -> DriveNavigationEvent? {
        guard self.stamp == stamp, self.routeUID == routeUID, gpsConfirmed,
              uptime.isFinite, uptime >= lastUptime else { return nil }
        lastUptime = uptime
        let now = deliveredAt ?? uptime
        guard (0...Self.freshness).contains(now - uptime) else { return invalidate(stamp: stamp) }
        switch packet {
        case let .frame(position, icon, segmentMeters, routeMeters):
            guard positionIsValid(position), lastPosition.map({ position >= $0 }) ?? true,
                  (0...lengths[position.segment]).contains(segmentMeters), let maneuver = Self.maneuver(icon) else {
                return invalidate(stamp: stamp)
            }
            if frame?.position != position {
                clearDetails()
            } else if frame?.maneuver != maneuver {
                clear(.lanes)
            }
            lastPosition = position
            frame = Frame(position: position, maneuver: maneuver, segmentMeters: segmentMeters,
                          routeMeters: routeMeters, uptime: uptime)
        case let .matchedFix(position, fixUptime):
            guard positionIsValid(position), (0...Self.freshness).contains(uptime - fixUptime) else {
                return invalidate(stamp: stamp)
            }
            if let fix, fixUptime <= fix.uptime { return refresh(at: now) }
            if fix?.position != position { clearDetails() }
            fix = Fix(position: position, uptime: fixUptime)
        case .locationUnavailable:
            return invalidate(stamp: stamp)
        case let .lanes(background, selected):
            if let decoded = Self.decodeLanes(background: background, selected: selected),
               let frame = context(at: uptime), Self.matches(decoded, maneuver: frame.maneuver) {
                if lanes != decoded { lanes = [] }
                queue(.lanes, hint: .lanes(decoded), position: frame.position, at: uptime)
            } else { clear(.lanes) }
        case .hideLanes:
            clear(.lanes)
        case let .roadLimit(limit):
            if (1...255).contains(limit), let frame = context(at: uptime) {
                if roadLimit != limit { roadLimit = nil }
                queue(.roadLimit, hint: .roadLimit(limit), position: frame.position, at: uptime)
            } else { clear(.roadLimit) }
        case let .cameras(candidates):
            if let frame = context(at: uptime), let camera = nextCamera(candidates, on: frame, at: uptime) {
                if self.camera?.point != camera.point || self.camera?.limitKph != camera.limitKph { self.camera = nil }
                queue(.camera, hint: .camera(camera), position: frame.position, at: uptime)
            } else { clear(.camera) }
        }
        return refresh(at: now)
    }

    public mutating func invalidate(stamp: RouteStamp) -> DriveNavigationEvent? {
        guard self.stamp == stamp else { return nil }
        frame = nil
        fix = nil
        clearDetails()
        return publish(.empty)
    }

    public mutating func refresh(at uptime: TimeInterval) -> DriveNavigationEvent? {
        guard let frame = context(at: uptime), let fix else {
            clearDetails()
            return publish(.empty)
        }
        if let camera, frame.routeMeters < frame.segmentMeters || frame.routeMeters <= camera.passAtRouteMeters {
            self.camera = nil
        }
        for (detail, value) in pending {
            if uptime - value.uptime > Self.freshness || value.position != frame.position {
                pending[detail] = nil
            } else if frame.uptime > value.uptime, fix.uptime > value.uptime {
                apply(value.hint, to: frame)
                pending[detail] = nil
            }
        }
        if let camera, uptime - camera.received > Self.freshness { self.camera = nil }
        let cameraID = camera.flatMap { cameraIDs[$0.point] }
        return publish(WhiteBladeGuidance(maneuver: frame.maneuver, distanceMeters: frame.segmentMeters,
                                          lanes: Self.matches(lanes, maneuver: frame.maneuver) ? lanes : [],
                                          roadLimitKph: roadLimit, cameraLimitKph: camera?.limitKph, cameraID: cameraID))
    }

    private func positionIsValid(_ position: NavigationPosition) -> Bool {
        linkCounts.indices.contains(position.segment) && (0..<linkCounts[position.segment]).contains(position.link)
    }

    private func context(at uptime: TimeInterval) -> Frame? {
        guard gpsConfirmed, let frame, let fix, frame.position == fix.position,
              (0...Self.freshness).contains(uptime - frame.uptime),
              (0...Self.freshness).contains(uptime - fix.uptime) else { return nil }
        return frame
    }

    private mutating func publish(_ snapshot: WhiteBladeGuidance) -> DriveNavigationEvent? {
        guard let stamp, published != snapshot else { return nil }
        published = snapshot
        return snapshot == .empty ? .guidanceUnavailable(session: stamp.session, revision: stamp.revision)
            : .progress(session: stamp.session, revision: stamp.revision, guidance: snapshot)
    }

    private mutating func clear(_ detail: Detail) {
        pending[detail] = nil
        switch detail {
        case .lanes: lanes = []
        case .roadLimit: roadLimit = nil
        case .camera: camera = nil
        }
    }

    private mutating func clearDetails() {
        pending.removeAll()
        lanes = []
        roadLimit = nil
        camera = nil
    }

    /// SDK detail packets do not carry segment/link identities. Accept them only between
    /// matching GPS/frame pairs for the same position. Never carry them across a transition.
    private mutating func queue(_ detail: Detail, hint: Hint, position: NavigationPosition, at uptime: TimeInterval) {
        pending[detail] = Pending(hint: hint, position: position, uptime: uptime)
    }

    private mutating func apply(_ hint: Hint, to frame: Frame) {
        switch hint {
        case .lanes(let value): lanes = Self.matches(value, maneuver: frame.maneuver) ? value : []
        case .roadLimit(let value): roadLimit = value
        case .camera(let value):
            guard frame.routeMeters >= frame.segmentMeters,
                  frame.routeMeters > value.passAtRouteMeters else { camera = nil; return }
            if cameraIDs[value.point] == nil { cameraIDs[value.point] = UUID().uuidString }
            cameraPassMeters[value.point] = value.passAtRouteMeters
            camera = value
        }
    }

    private func nextCamera(_ samples: [NavigationCamera], on frame: Frame, at uptime: TimeInterval) -> Camera? {
        guard frame.routeMeters >= frame.segmentMeters else { return nil }
        let candidates = samples.filter {
            $0.type == 0 && (1...255).contains($0.limitKph) && $0.remainingMeters > 0
                && $0.remainingMeters <= frame.routeMeters && routeCameras.contains($0.point)
                && (cameraPassMeters[$0.point].map { frame.routeMeters > $0 } ?? true)
        }
        guard let first = candidates.min(by: { $0.remainingMeters < $1.remainingMeters }),
              candidates.filter({ $0.remainingMeters == first.remainingMeters || $0.point == first.point }).count == 1
        else { return nil }
        let passAt = frame.routeMeters - first.remainingMeters
        let previousPassAt = cameraPassMeters[first.point]
        return Camera(point: first.point, limitKph: first.limitKph, passAtRouteMeters: max(passAt, previousPassAt ?? passAt),
                      received: uptime)
    }

    // Numeric values from AMapNaviCommonObj.h in the pinned SDK.
    private static func maneuver(_ icon: Int) -> WhiteBladeManeuver? {
        switch icon {
        case 2, 4, 6: .left
        case 3, 5, 7: .right
        case 65: .keepLeft
        case 66: .keepRight
        case 8, 19: .uTurn
        case 9, 20: .straight
        case 11, 12, 17, 18, 21...28: .roundabout
        default: nil
        }
    }

    private static func decodeLanes(background: String, selected: String) -> [WhiteBladeLane]? {
        let backs = background.split(separator: "|", omittingEmptySubsequences: false)
        let selections = selected.split(separator: "|", omittingEmptySubsequences: false)
        guard (1...6).contains(backs.count), backs.count == selections.count else { return nil }
        var result: [WhiteBladeLane] = []
        for (back, pick) in zip(backs, selections) {
            guard let allowed = laneDirections(back), let recommended = pick == "255" ? [] : laneDirections(pick),
                  recommended.isSubset(of: allowed) else { return nil }
            result.append(.init(allowed: allowed, recommended: recommended))
        }
        return result
    }

    private static func laneDirections(_ code: Substring) -> Set<WhiteBladeManeuver>? {
        switch code {
        case "0": [.straight]
        case "1": [.left]
        case "2": [.straight, .left]
        case "3": [.right]
        case "4": [.straight, .right]
        default: nil
        }
    }

    private static func matches(_ lanes: [WhiteBladeLane], maneuver: WhiteBladeManeuver) -> Bool {
        lanes.contains { !$0.recommended.isEmpty }
            && lanes.allSatisfy { $0.recommended.isEmpty || $0.recommended == [maneuver] }
    }
}
