import XCTest
@testable import JakeCore

final class OBDAdapterSelectionTests: XCTestCase {
    private let own = UUID(uuidString: "11111111-0000-0000-0000-000000000000")!
    private let other = UUID(uuidString: "22222222-0000-0000-0000-000000000000")!

    func testTwoIdenticalNamesRequireChoiceEvenIfWindowIsInterrupted() {
        var selection = OBDAdapterSelection(savedValue: nil)
        // Both advertisements matched the same name. Only distinct IDs count.
        XCTAssertTrue(selection.observe(own, hasAdapterHint: true))
        XCTAssertTrue(selection.observe(own, hasAdapterHint: true))
        XCTAssertFalse(selection.requiresChoice)
        XCTAssertTrue(selection.observe(other, hasAdapterHint: true))
        XCTAssertTrue(selection.requiresChoice)
        XCTAssertNil(selection.boundID)
        XCTAssertNil(selection.reconnectID)
        var uninterrupted = selection
        XCTAssertEqual(uninterrupted.finishDiscovery(), .choose)

        selection.resetDiscovery() // foreground lost before the discovery timer fired
        XCTAssertTrue(selection.observe(other, hasAdapterHint: true))
        XCTAssertEqual(selection.finishDiscovery(), .choose)
        let coldLaunch = OBDAdapterSelection(savedValue: selection.savedValue)
        XCTAssertTrue(coldLaunch.requiresChoice)
        XCTAssertNil(coldLaunch.reconnectID)
    }

    func testBoundAdapterOfflineDoesNotUseSameNameAlternative() {
        var selection = OBDAdapterSelection(savedValue: own.uuidString)
        XCTAssertFalse(selection.observe(other, hasAdapterHint: true))
        XCTAssertEqual(selection.finishDiscovery(), .retry)
        XCTAssertEqual(selection.reconnectID, own)
        XCTAssertEqual(selection.savedValue, own.uuidString)
    }

    func testSingleCandidateNotRememberedUntilChannelValidationAndColdLaunchUsesID() {
        var selection = OBDAdapterSelection(savedValue: nil)
        XCTAssertFalse(selection.observe(other, hasAdapterHint: false))
        XCTAssertTrue(selection.observe(own, hasAdapterHint: true))
        XCTAssertTrue(selection.observe(own, hasAdapterHint: true))
        XCTAssertFalse(selection.confirmChannel(for: own), "the discovery window is still open")
        XCTAssertEqual(selection.finishDiscovery(), .connect(own))
        XCTAssertNil(selection.savedValue)
        XCTAssertFalse(selection.confirmChannel(for: other))
        XCTAssertTrue(selection.confirmChannel(for: own))

        var coldLaunch = OBDAdapterSelection(savedValue: selection.savedValue)
        XCTAssertEqual(coldLaunch.reconnectID, own, "cold launch uses this ID for direct retrieval")
        XCTAssertTrue(coldLaunch.observe(own, hasAdapterHint: false), "scan fallback needs no name or service hint")
        XCTAssertFalse(coldLaunch.observe(other, hasAdapterHint: true))
    }

    func testFailedOrCancelledProbeDoesNotPersistAndLateConfirmationIsIgnored() {
        var selection = OBDAdapterSelection(savedValue: nil)
        XCTAssertTrue(selection.observe(other, hasAdapterHint: true))
        XCTAssertEqual(selection.finishDiscovery(), .connect(other))
        selection.resetDiscovery()
        XCTAssertFalse(selection.confirmChannel(for: other))
        XCTAssertNil(selection.savedValue)
        XCTAssertTrue(selection.observe(own, hasAdapterHint: true))
        XCTAssertEqual(selection.finishDiscovery(), .connect(own))
    }

    func testReselectCanBeCancelledOrExplicitlyReplacePersistedAdapter() {
        var selection = OBDAdapterSelection(savedValue: own.uuidString)
        XCTAssertFalse(selection.choose(other), "no explicit choice session is open")
        selection.beginChoice()
        XCTAssertNil(selection.reconnectID, "reselection pauses auto-connecting the previous adapter")
        XCTAssertEqual(selection.savedValue, own.uuidString, "browsing has not committed a replacement")
        XCTAssertTrue(selection.observe(own, hasAdapterHint: false))
        XCTAssertTrue(selection.observe(other, hasAdapterHint: true))
        XCTAssertEqual(selection.finishDiscovery(), .choose)
        selection.cancelReselection()
        XCTAssertEqual(selection.reconnectID, own)

        selection.beginChoice()
        XCTAssertTrue(selection.observe(other, hasAdapterHint: true))
        XCTAssertEqual(selection.finishDiscovery(), .choose)
        XCTAssertTrue(selection.choose(other))
        XCTAssertFalse(selection.confirmChannel(for: own))
        var coldLaunch = OBDAdapterSelection(savedValue: selection.savedValue)
        XCTAssertEqual(coldLaunch.reconnectID, other, "explicit selection is remembered without a channel probe")
        XCTAssertFalse(coldLaunch.observe(own, hasAdapterHint: true))
    }

    func testForgetCannotSilentlyRebindOnColdLaunch() {
        var selection = OBDAdapterSelection(savedValue: own.uuidString)
        selection.forget()
        XCTAssertNil(selection.boundID)
        var coldLaunch = OBDAdapterSelection(savedValue: selection.savedValue)
        XCTAssertNil(coldLaunch.reconnectID)
        XCTAssertTrue(coldLaunch.observe(other, hasAdapterHint: true))
        XCTAssertEqual(coldLaunch.finishDiscovery(), .choose)
        XCTAssertTrue(coldLaunch.choose(other))
        XCTAssertEqual(coldLaunch.reconnectID, other)
    }
}
