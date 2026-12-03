import XCTest
@testable import NavigationLabCore

final class CommuteTests: XCTestCase {
    private let scope = CommutePresets([
        "MINI_COMMUTE_MORNING_QUERY": "POC Alias Morning",
        "MINI_COMMUTE_EVENING_QUERY": "POC Alias Evening"
    ])
    private let ready = NavigationAccess(sdkAvailable: true, keyConfigured: true, consent: .granted, location: .precise)
    private let morning = DriveNavigationPlace(id: "fixture-am", name: "POC Alias Morning", address: "", latitude: 0, longitude: 1)
    private let evening = DriveNavigationPlace(id: "fixture-pm", name: "POC Alias Evening", address: "", latitude: 0, longitude: 2)

    func testShanghaiHalfOpenWindowsAndExplicitHolidayAndMakeupDays() throws {
        let examples: [(String, CommuteSlot?)] = [
            ("2026-12-07T00:29:59Z", nil), ("2026-12-07T00:30:00Z", .morning),
            ("2026-12-07T01:29:59Z", .morning), ("2026-12-07T01:30:00Z", nil),
            ("2026-12-07T09:29:59Z", nil), ("2026-12-07T09:30:00Z", .evening),
            ("2026-12-07T12:29:59Z", .evening), ("2026-12-07T12:30:00Z", nil),
            ("2026-12-06T00:30:00Z", nil)
        ]
        for (time, expected) in examples {
            XCTAssertEqual(CommuteSchedule.occurrence(at: try date(time), overrides: [:])?.slot, expected, time)
        }
        XCTAssertNil(CommuteSchedule.occurrence(at: try date("2026-12-07T09:30:00Z"), overrides: ["2026-12-07": .rest]))
        XCTAssertEqual(CommuteSchedule.occurrence(at: try date("2026-12-06T00:30:00Z"), overrides: ["2026-12-06": .work])?.slot,
                       .morning)
    }

    func testOnlyConfirmedMatchingPresetsWithAccessMayClaimAndNoRepeatAcrossForegroundOrRelaunch() throws {
        var preferences = CommutePreferences()
        var trigger = CommuteTrigger()
        let am = try date("2026-12-07T00:30:00Z")
        let pm = try date("2026-12-07T09:30:00Z")
        func claim(_ at: Date, demo: Bool = false, access: NavigationAccess? = nil) -> AutomaticTrip? {
            trigger.claim(at: at, presets: scope, isDemo: demo, access: access ?? ready, idle: true, preferences: &preferences)
        }
        trigger.setActive(true)
        XCTAssertNil(claim(am)) // Off by default.
        preferences.enabled = true
        XCTAssertNil(claim(am)) // An injected query does not count as a place confirmation.
        XCTAssertTrue(preferences.confirm(morning, for: .morning, query: morning.name, presets: scope))
        XCTAssertTrue(preferences.confirm(evening, for: .evening, query: evening.name, presets: scope))
        XCTAssertNil(claim(am, demo: true))
        XCTAssertNil(claim(am, access: .init(sdkAvailable: true, keyConfigured: false, consent: .granted, location: .precise)))
        XCTAssertNil(claim(am, access: .init(sdkAvailable: true, keyConfigured: true, consent: .granted, location: .denied)))
        XCTAssertEqual(claim(am)?.destination.id, "fixture-am")
        XCTAssertNil(claim(am))
        XCTAssertNil(claim(pm)) // Only one automatic attempt in this foreground visit.
        trigger.enterBackground()
        XCTAssertNil(claim(pm))
        trigger.setActive(true)
        XCTAssertNil(claim(am)) // Already consumed, even after returning to foreground.
        XCTAssertEqual(claim(pm)?.destination.id, "fixture-pm")
        var fresh = CommuteTrigger()
        fresh.setActive(true)
        let reloaded = try JSONDecoder().decode(CommutePreferences.self, from: JSONEncoder().encode(preferences))
        preferences = reloaded
        XCTAssertNil(fresh.claim(at: pm, presets: scope, isDemo: false, access: ready, idle: true, preferences: &preferences))
    }

    func testManualCancelSuppressesWindowAndChangedQueryNeedsNewConfirmation() throws {
        var preferences = CommutePreferences()
        preferences.enabled = true
        XCTAssertTrue(preferences.confirm(morning, for: .morning, query: morning.name, presets: scope))
        let changed = CommutePresets(["MINI_COMMUTE_MORNING_QUERY": "POC Alias Revised"])
        XCTAssertNil(preferences.confirmed(.morning, presets: changed))
        let date = try date("2026-12-07T00:45:00Z")
        preferences.suppressWindow(at: date)
        var fresh = CommuteTrigger()
        fresh.setActive(true)
        XCTAssertNil(fresh.claim(at: date, presets: scope, isDemo: false, access: ready, idle: true, preferences: &preferences))
    }

    func testBuildingQueryRejectsParentWrongNumberAndAmbiguity() {
        func place(_ name: String, address: String = "") -> DriveNavigationPlace {
            .init(id: "synthetic", name: name, address: address, latitude: 0, longitude: 3)
        }
        let query = "合成园区１号楼"
        XCTAssertFalse(PlaceSelection.canConfirm(place("合成园区", address: "邻近1号楼"), for: query))
        XCTAssertFalse(PlaceSelection.canConfirm(place("合成园区11号楼"), for: query))
        XCTAssertFalse(PlaceSelection.canConfirm(place("合成园区1号楼或2号楼"), for: query))
        XCTAssertFalse(PlaceSelection.canConfirm(place("合成园区1号楼"), for: "合成园区甲号楼"))
        XCTAssertTrue(PlaceSelection.canConfirm(place("合成园区-1号楼"), for: query))
        XCTAssertFalse(PlaceSelection.canConfirm(place("合成园区12号楼"), for: "合成园区A座"))
        XCTAssertFalse(PlaceSelection.canConfirm(place("合成园区"), for: "合成园区 12"))
        let first = place("合成园区1号楼", address: "合成标签")
        let duplicate = DriveNavigationPlace(id: "other", name: first.name, address: first.address, latitude: 0, longitude: 4)
        XCTAssertFalse(PlaceSelection.canSelect(first, for: query, from: [first, duplicate]))
        XCTAssertTrue(PlaceSelection.canSelect(first, for: query, from: [first, place("合成园区11号楼")]))
    }

    private func date(_ value: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: value)) }
}
