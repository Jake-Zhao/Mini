import XCTest
@testable import NavigationLabCore

final class NavigationAccessTests: XCTestCase {
    func testNoSDKAndBlankKeyAreNotReadyEvenWithConsentAndPermission() {
        XCTAssertEqual(NavigationAccess(sdkAvailable: false, keyConfigured: true,
                                        consent: .granted, location: .precise).navigationProblem, .sdkUnavailable)
        XCTAssertEqual(NavigationAccess(sdkAvailable: true, keyConfigured: false,
                                        consent: .granted, location: .precise).searchProblem, .missingKey)
        XCTAssertEqual(NavigationAccess(sdkAvailable: true, keyConfigured: false,
                                        consent: .granted, location: .precise).navigationProblem, .missingKey)
    }

    func testPrivacyDenialPreventsSearchAndLocationPermissionRequests() {
        let access = NavigationAccess(sdkAvailable: true, keyConfigured: true, consent: .declined, location: .undetermined)
        XCTAssertEqual(access.searchProblem, .consentRequired)
        XCTAssertEqual(access.navigationProblem, .consentRequired)
        XCTAssertFalse(access.canRequestLocation)
    }

    func testApproximateLocationAndDenialPermitTextSearchButNotGPS() {
        for location in [LocationAccess.denied, .restricted, .approximate, .undetermined] {
            let access = NavigationAccess(sdkAvailable: true, keyConfigured: true, consent: .granted, location: location)
            XCTAssertNil(access.searchProblem)
            XCTAssertEqual(access.navigationProblem, .locationUnavailable)
            XCTAssertEqual(access.canRequestLocation, location == .undetermined)
        }
        XCTAssertNil(NavigationAccess(sdkAvailable: true, keyConfigured: true,
                                      consent: .granted, location: .precise).navigationProblem)
    }
}
