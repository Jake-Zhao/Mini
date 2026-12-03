import Foundation
import JakeCore

/// A user-confirmed place in the provider's coordinate system (GCJ-02 for AMap).
/// Never log or export a destination, query, coordinate or raw provider payload.
public struct DriveNavigationPlace: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let address: String
    public let latitude: Double
    public let longitude: Double

    public init(id: String, name: String, address: String, latitude: Double, longitude: Double) {
        self.id = id
        self.name = name
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
    }

    public var isUsable: Bool {
        !id.isEmpty && !name.isEmpty && latitude.isFinite && longitude.isFinite
            && abs(latitude) <= 90 && abs(longitude) <= 180 && (latitude != 0 || longitude != 0)
    }
}

/// A revision identifies one calculated route in one provider session.
public enum DriveNavigationEvent: Equatable, Sendable {
    case calculating(session: UUID, revision: UInt64)
    case progress(session: UUID, revision: UInt64, guidance: WhiteBladeGuidance)
    case guidanceUnavailable(session: UUID, revision: UInt64)
    case arrived(session: UUID)
    case failed(session: UUID, reason: DriveNavigationProblem)
}

public enum DriveNavigationProblem: Error, Equatable, Sendable {
    case sdkUnavailable, missingKey, consentRequired, locationUnavailable, searchFailed, routeFailed, navigationUnavailable
}

@MainActor
public protocol DriveNavigationProvider: AnyObject {
    /// Does not initialize the SDK, request location, or imply that a route exists.
    var configurationProblem: DriveNavigationProblem? { get }
    var onEvent: ((DriveNavigationEvent) -> Void)? { get set }
    func setPrivacyConsent(_ granted: Bool)
    func search(query: String, city: String) async throws -> [DriveNavigationPlace]
    func start(to place: DriveNavigationPlace, session: UUID) throws
    func stop()
}
