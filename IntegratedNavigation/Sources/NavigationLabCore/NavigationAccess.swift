public enum PrivacyConsent: Sendable { case undecided, declined, granted }
public enum LocationAccess: Sendable { case undetermined, denied, restricted, approximate, precise }

public struct NavigationAccess: Equatable, Sendable {
    public var sdkAvailable: Bool
    public var keyConfigured: Bool
    public var consent: PrivacyConsent
    public var location: LocationAccess

    public init(sdkAvailable: Bool, keyConfigured: Bool, consent: PrivacyConsent, location: LocationAccess) {
        self.sdkAvailable = sdkAvailable
        self.keyConfigured = keyConfigured
        self.consent = consent
        self.location = location
    }

    public var configurationProblem: DriveNavigationProblem? {
        if !sdkAvailable { return .sdkUnavailable }
        if !keyConfigured { return .missingKey }
        return nil
    }

    public var searchProblem: DriveNavigationProblem? {
        configurationProblem ?? (consent == .granted ? nil : .consentRequired)
    }

    public var navigationProblem: DriveNavigationProblem? {
        searchProblem ?? (location == .precise ? nil : .locationUnavailable)
    }

    public var canRequestLocation: Bool { searchProblem == nil && location == .undetermined }
}
