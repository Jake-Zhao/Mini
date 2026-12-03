import XCTest
@testable import JakeCore

final class WindshieldHUDTests: XCTestCase {
    func testLiveReadoutSeparatesRealZeroFromPerFieldExpiry() {
        let sample = Telemetry(epoch: 9, origin: .live,
                               speed: Reading(0, time: 10, epoch: 9, origin: .live),
                               gear: Reading(.reverse, time: 10, epoch: 9, origin: .live))
        let atSpeedDeadline = WindshieldHUDReadout(live: sample.resolve(at: 11.5))
        XCTAssertEqual(atSpeedDeadline.speedText, "0")
        XCTAssertEqual(atSpeedDeadline.gearText, "R")

        let atGearDeadline = WindshieldHUDReadout(live: sample.resolve(at: 14))
        XCTAssertEqual(atGearDeadline.speedText, "-")
        XCTAssertEqual(atGearDeadline.gearText, "R")
        XCTAssertEqual(WindshieldHUDReadout(live: sample.resolve(at: 14.01)), .unknown)
    }

    func testCalibratedShortcutUsesTheSameMountInEveryInterfaceDirection() {
        let calibration = WindshieldHUDCalibration(mount: .init(top: .vehicleRight), mirror: .horizontal)
        for orientation in WindshieldHUDOrientation.allCases {
            var state = WindshieldHUDSession()
            state.update(.init(isActive: true, hasBuiltInDisplay: true, orientation: orientation))
            XCTAssertEqual(state.cockpitEntry(top: .vehicleRight, calibration: calibration), .projection(calibration))
            XCTAssertTrue(state.enterFromCockpit(top: .vehicleRight, calibration: calibration))
            XCTAssertEqual(state.stage, .projection(calibration))
            XCTAssertEqual(state.demand, .projection)
            XCTAssertFalse(state.controlsOpen)
            XCTAssertNil(state.pending)

            state.openControls()
            XCTAssertEqual(state.stage, .paused(.controls))
            XCTAssertEqual(state.demand, .none)
            state.dismissControls()
            XCTAssertEqual(state.stage, .cockpit)
            XCTAssertEqual(state.demand, .cockpit)
            XCTAssertTrue(state.enterFromCockpit(top: .vehicleRight, calibration: calibration))
            state.exit()
            XCTAssertEqual(state.stage, .cockpit)
            XCTAssertEqual(state.demand, .cockpit)
        }
    }

    func testFirstTapOffersCalibrationWithoutAcquiringHighBrightness() {
        let saved = WindshieldHUDCalibration(mount: .init(top: .vehicleLeft), mirror: .halfTurn)
        let selected = WindshieldHUDMount(top: .vehicleRight)
        for orientation in [WindshieldHUDOrientation.portrait, .landscapeLeft] {
            var state = WindshieldHUDSession()
            state.update(.init(isActive: true, hasBuiltInDisplay: true, orientation: orientation))
            XCTAssertNil(state.cockpitEntry(top: .vehicleRight, calibration: saved))
            XCTAssertEqual(state.cockpitEntry(top: .vehicleRight, calibration: nil), .calibration(selected))
            XCTAssertTrue(state.enterFromCockpit(top: .vehicleRight, calibration: nil))
            XCTAssertEqual(state.stage, .calibration(selected))
            XCTAssertEqual(state.demand, .none)
            XCTAssertNil(state.pending)

            state.chooseCalibrationTop(.vehicleLeft)
            XCTAssertEqual(state.stage, .calibration(saved.mount))
            state.exit()
            XCTAssertTrue(state.enterFromCockpit(top: .vehicleLeft, calibration: saved))
            XCTAssertEqual(state.stage, .projection(saved))
        }
    }

    func testShortcutRespectsProjectionBlockersWithAndWithoutCalibration() {
        let calibration = WindshieldHUDCalibration(mount: .init(top: .vehicleLeft), mirror: .horizontal)
        let blockers: [WindshieldHUDSession.Context] = [
            .init(isActive: false, hasBuiltInDisplay: true, orientation: .landscapeLeft),
            .init(isActive: true, hasBuiltInDisplay: false, orientation: .landscapeLeft),
            .init(isActive: true, hasBuiltInDisplay: true),
            .init(isActive: true, hasBuiltInDisplay: true, orientation: .portrait, highBrightnessAllowed: false),
        ]
        for context in blockers {
            var state = WindshieldHUDSession()
            state.update(context)
            let unchanged = state
            XCTAssertFalse(state.enterFromCockpit(top: .vehicleLeft, calibration: calibration))
            XCTAssertFalse(state.enterFromCockpit(top: .vehicleLeft, calibration: nil))
            XCTAssertEqual(state, unchanged)
        }
    }

    func testSettingsCalibrationWaitsForDismissalAndCannotBeInterruptedByShortcut() {
        let mount = WindshieldHUDMount(top: .vehicleLeft)
        let calibration = WindshieldHUDCalibration(mount: mount, mirror: .identity)
        var state = WindshieldHUDSession()
        state.update(.init(isActive: true, hasBuiltInDisplay: true, orientation: .landscapeLeft))
        XCTAssertFalse(state.request(.calibrate(mount)))
        state.openControls()
        XCTAssertFalse(state.enterFromCockpit(top: .vehicleLeft, calibration: calibration))
        XCTAssertNil(state.pending)
        XCTAssertTrue(state.request(.calibrate(mount)))
        XCTAssertEqual(state.stage, .cockpit)
        XCTAssertEqual(state.demand, .none)
        XCTAssertFalse(state.enterFromCockpit(top: .vehicleLeft, calibration: calibration))
        state.dismissControls()
        XCTAssertEqual(state.stage, .calibration(mount))
        XCTAssertFalse(state.enterFromCockpit(top: .vehicleLeft, calibration: calibration))
        XCTAssertEqual(state.stage, .calibration(mount))
        XCTAssertEqual(state.demand, .none)
    }

    func testBrightnessAndIdleAreTakenOnceAndRestoredOnRelease() {
        var power = CockpitDisplayPower()
        let entry = power.update(demand: .projection, brightness: 0.42, idleTimerDisabled: false)
        XCTAssertEqual(entry.brightness, 1)
        XCTAssertEqual(entry.idleTimerDisabled, true)
        let unchanged = power.update(demand: .projection, brightness: 1, idleTimerDisabled: true)
        XCTAssertNil(unchanged.brightness)
        XCTAssertNil(unchanged.idleTimerDisabled)
        let release = power.update(demand: .none, brightness: 1, idleTimerDisabled: true)
        XCTAssertEqual(release.brightness, 0.42)
        XCTAssertEqual(release.idleTimerDisabled, false)
        let repeatedRelease = power.update(demand: .none, brightness: 0.42, idleTimerDisabled: false)
        XCTAssertNil(repeatedRelease.brightness)
        XCTAssertNil(repeatedRelease.idleTimerDisabled)
    }

    func testUntrustedAndOldSessionReadingsCannotAppearInProjection() {
        for origin in [Origin.demo, .replay] {
            let sample = Telemetry(epoch: 4, origin: origin,
                                   speed: Reading(72, time: 10, epoch: 4, origin: origin),
                                   gear: Reading(.forward(3), time: 10, epoch: 4, origin: origin))
            XCTAssertEqual(WindshieldHUDReadout(live: sample.resolve(at: 10)), .unknown)
        }
        let mismatch = Telemetry(epoch: 5, origin: .live,
                                 speed: Reading(72, time: 10, epoch: 4, origin: .live),
                                 gear: Reading(.forward(3), time: 10, epoch: 5, origin: .demo))
        XCTAssertEqual(WindshieldHUDReadout(live: mismatch.resolve(at: 10)), .unknown)
        XCTAssertEqual(WindshieldHUDReadout(live: nil), .unknown)
    }

    func testRangeAndQualityAreNotReplacedWithSimulatedData() {
        let sample = Telemetry(epoch: 8, origin: .live,
                               speed: Reading(256, time: 3, epoch: 8, origin: .live),
                               gear: Reading(.drive, time: 3, epoch: 8, origin: .live, quality: .malformed))
        XCTAssertEqual(WindshieldHUDReadout(live: sample.resolve(at: 3)), .unknown)
        let speedOnly = Telemetry(epoch: 8, origin: .live, speed: Reading(128, time: 3, epoch: 8, origin: .live))
        let visible = WindshieldHUDReadout(live: speedOnly.resolve(at: 3))
        XCTAssertEqual(visible.speedText, "128")
        XCTAssertEqual(visible.gearText, "-")
    }

    func testPhysicalTopSetsRotationForEveryInterfaceDirection() {
        let mark = CGPoint(x: -63, y: -21)
        let cases: [(WindshieldHUDTop, WindshieldHUDOrientation, Double, CGPoint)] = [
            (.vehicleLeft, .portrait, 90, CGPoint(x: 21, y: -63)),
            (.vehicleLeft, .portraitUpsideDown, -90, CGPoint(x: -21, y: 63)),
            (.vehicleLeft, .landscapeLeft, 180, CGPoint(x: 63, y: 21)),
            (.vehicleLeft, .landscapeRight, 0, mark),
            (.vehicleRight, .portrait, -90, CGPoint(x: -21, y: 63)),
            (.vehicleRight, .portraitUpsideDown, 90, CGPoint(x: 21, y: -63)),
            (.vehicleRight, .landscapeLeft, 0, mark),
            (.vehicleRight, .landscapeRight, 180, CGPoint(x: 63, y: 21)),
        ]
        for (top, orientation, degrees, point) in cases {
            let transform = WindshieldHUDTransform(mount: .init(top: top), mirror: .identity, orientation: orientation)
            XCTAssertEqual(transform.clockwiseDegrees, degrees)
            XCTAssertEqual(transform.orient(mark), point)
        }
    }

    func testMirrorUsesVehicleAxesBeforePortraitRotation() {
        let left = WindshieldHUDMount(top: .vehicleLeft)
        let right = WindshieldHUDMount(top: .vehicleRight)
        let mark = CGPoint(x: -63, y: -21)
        let results: [(WindshieldHUDMirror, CGPoint, CGPoint)] = [
            (.identity, CGPoint(x: 21, y: -63), CGPoint(x: -21, y: 63)),
            (.horizontal, CGPoint(x: 21, y: 63), CGPoint(x: -21, y: -63)),
            (.vertical, CGPoint(x: -21, y: -63), CGPoint(x: 21, y: 63)),
            (.halfTurn, CGPoint(x: -21, y: 63), CGPoint(x: 21, y: -63)),
        ]
        for (mirror, leftPoint, rightPoint) in results {
            XCTAssertEqual(WindshieldHUDTransform(mount: left, mirror: mirror, orientation: .portrait).orient(mark), leftPoint)
            XCTAssertEqual(WindshieldHUDTransform(mount: right, mirror: mirror, orientation: .portrait).orient(mark), rightPoint)
        }
    }

    func testFitUsesRotatedBoundsWithoutCroppingOrStretching() {
        let mount = WindshieldHUDMount(top: .vehicleLeft)
        let corners = [CGPoint(x: -480, y: -195), .init(x: -480, y: 195), .init(x: 480, y: -195), .init(x: 480, y: 195)]
        for orientation in WindshieldHUDOrientation.allCases {
            let portrait = orientation == .portrait || orientation == .portraitUpsideDown
            let viewport = portrait ? CGSize(width: 390, height: 844) : CGSize(width: 700, height: 390)
            for mirror in WindshieldHUDMirror.allCases {
                let transform = WindshieldHUDTransform(mount: mount, mirror: mirror, orientation: orientation)
                let scale = transform.scale(toFit: viewport)
                XCTAssertEqual(scale, (portrait ? 844 : 700) / 960, accuracy: 0.00001)
                for corner in corners {
                    let point = transform.orient(corner)
                    XCTAssertLessThanOrEqual(abs(point.x) * scale, viewport.width / 2)
                    XCTAssertLessThanOrEqual(abs(point.y) * scale, viewport.height / 2)
                }
                let crossAxisViewport = portrait ? CGSize(width: 300, height: 900) : CGSize(width: 900, height: 300)
                XCTAssertEqual(transform.scale(toFit: crossAxisViewport), 300 / 390, accuracy: 0.00001)
                XCTAssertEqual(transform.scale(toFit: .zero), 0)
            }
        }
    }

    func testLegacyCompensationMapsIntoTheFixedVehicleAxes() {
        let left = WindshieldHUDMount(top: .vehicleLeft)
        let right = WindshieldHUDMount(top: .vehicleRight)
        XCTAssertNotEqual(left.calibrationKey, right.calibrationKey)
        XCTAssertNil(left.legacyMirror { _ in nil })
        let aligned = "cockpit.windshieldHUD.v1.vehicleLeft.right"
        let opposite = "cockpit.windshieldHUD.v1.vehicleLeft.left"
        XCTAssertEqual(left.legacyMirror { [aligned: .horizontal, opposite: .vertical][$0] }, .horizontal)
        XCTAssertNil(left.legacyMirror { [aligned: .horizontal, opposite: .identity][$0] })
        XCTAssertEqual(right.legacyMirror { ["cockpit.windshieldHUD.v1.vehicleRight.left": .identity][$0] }, .identity)
        XCTAssertNil(right.legacyMirror { ["cockpit.windshieldHUD.v1.vehicleLeft.right": .horizontal][$0] })
        let mark = CGPoint(x: -63, y: -21)
        for mirror in WindshieldHUDMirror.allCases {
            let saved = left.legacyMirror { $0 == opposite ? mirror : nil }
            guard let saved else { return XCTFail("Missing saved compensation") }
            let converted = WindshieldHUDTransform(mount: left, mirror: saved, orientation: .landscapeLeft).orient(mark)
            XCTAssertEqual(converted, CGPoint(x: mark.x * CGFloat(mirror.scaleX), y: mark.y * CGFloat(mirror.scaleY)))
        }
    }

    func testProjectionStaysActiveAcrossKnownInterfaceDirections() {
        var state = projecting()
        let stage = state.stage
        for orientation in WindshieldHUDOrientation.allCases {
            state.update(.init(isActive: true, hasBuiltInDisplay: true, orientation: orientation))
            XCTAssertEqual(state.stage, stage)
            XCTAssertEqual(state.demand, .projection)
        }
    }

    func testUnknownOrientationAndExternalDisplayBlockCalibration() {
        let mount = WindshieldHUDMount(top: .vehicleRight)
        for condition in [WindshieldHUDSession.Context(isActive: true, hasBuiltInDisplay: true),
                          .init(isActive: true, hasBuiltInDisplay: false, orientation: .landscapeRight)] {
            var state = WindshieldHUDSession()
            state.update(condition)
            state.openControls()
            XCTAssertFalse(state.request(.calibrate(mount)))
            XCTAssertEqual(state.demand, .none)
        }
    }

    func testLowPowerAllowsParkingCalibrationInPortraitButCannotProject() {
        let mount = WindshieldHUDMount(top: .vehicleLeft)
        var state = WindshieldHUDSession()
        state.update(.init(isActive: true, hasBuiltInDisplay: true, orientation: .portrait, highBrightnessAllowed: false))
        XCTAssertFalse(state.enterFromCockpit(top: .vehicleLeft, calibration: .init(mount: mount, mirror: .horizontal)))
        state.openControls()
        XCTAssertTrue(state.request(.calibrate(mount)))
        state.dismissControls()
        XCTAssertEqual(state.stage, .calibration(mount))
        XCTAssertEqual(state.demand, .none)
    }

    func testLossOfFocusCancelsPendingCalibrationBeforeTheSheetFinishesDismissing() {
        let active = WindshieldHUDSession.Context(isActive: true, hasBuiltInDisplay: true, orientation: .landscapeLeft)
        let mount = WindshieldHUDMount(top: .vehicleRight)
        var state = WindshieldHUDSession()
        state.update(active)
        state.openControls()
        XCTAssertTrue(state.request(.calibrate(mount)))
        state.update(.init(isActive: false, hasBuiltInDisplay: true, orientation: .landscapeLeft))
        state.update(active)
        state.dismissControls()
        XCTAssertEqual(state.stage, .cockpit)
        XCTAssertEqual(state.demand, .cockpit)
    }

    func testProjectionBlockersReleaseHighBrightnessWithoutAutomaticReturn() {
        let cases: [(WindshieldHUDSession.Context, WindshieldHUDSession.Pause)] = [
            (.init(isActive: false, hasBuiltInDisplay: true, orientation: .landscapeLeft), .focus),
            (.init(isActive: true, hasBuiltInDisplay: false, orientation: .landscapeLeft), .display),
            (.init(isActive: true, hasBuiltInDisplay: true), .orientation),
            (.init(isActive: true, hasBuiltInDisplay: true, orientation: .portrait, highBrightnessAllowed: false), .power),
        ]
        for (condition, reason) in cases {
            var state = projecting()
            state.update(condition)
            XCTAssertEqual(state.stage, .paused(reason))
            XCTAssertEqual(state.demand, .none)
            state.update(.init(isActive: true, hasBuiltInDisplay: true, orientation: .portrait))
            XCTAssertEqual(state.stage, .paused(reason))
            XCTAssertEqual(state.demand, .none)
            XCTAssertFalse(state.enterFromCockpit(top: .vehicleLeft, calibration: nil))
            state.exit()
            XCTAssertEqual(state.demand, .cockpit)
        }
    }

    func testExternalBrightnessChangeIsNotReappliedOrUndone() {
        var power = CockpitDisplayPower()
        XCTAssertEqual(power.update(demand: .projection, brightness: 0.36, idleTimerDisabled: false).brightness, 1)
        power.brightnessChanged(to: 0.68)
        XCTAssertNil(power.update(demand: .projection, brightness: 0.68, idleTimerDisabled: true).brightness)
        XCTAssertNil(power.update(demand: .none, brightness: 1, idleTimerDisabled: true).brightness,
                     "Even if brightness later returns to 1, don't undo a known user/system change")
        XCTAssertEqual(power.update(demand: .projection, brightness: 0.61, idleTimerDisabled: false).brightness, 1)
        XCTAssertEqual(power.update(demand: .none, brightness: 1, idleTimerDisabled: true).brightness, 0.61,
                       "A newly confirmed session snapshots a new baseline")
    }

    func testReleaseDoesNotOverwriteExternalChangeEvenWithoutNotification() {
        var power = CockpitDisplayPower()
        _ = power.update(demand: .projection, brightness: 0.36, idleTimerDisabled: true)
        let release = power.update(demand: .none, brightness: 0.68, idleTimerDisabled: true)
        XCTAssertNil(release.brightness)
        XCTAssertNil(release.idleTimerDisabled, "Do not undo a pre-existing keep-awake request")
    }

    func testCockpitKeepsItsOwnIdlePolicyWithoutRequestingMaximum() {
        var power = CockpitDisplayPower()
        let cockpit = power.update(demand: .cockpit, brightness: 0.54, idleTimerDisabled: false)
        XCTAssertNil(cockpit.brightness)
        XCTAssertEqual(cockpit.idleTimerDisabled, true)
        let projection = power.update(demand: .projection, brightness: 0.54, idleTimerDisabled: true)
        XCTAssertEqual(projection.brightness, 1)
        XCTAssertNil(projection.idleTimerDisabled)
        let exit = power.update(demand: .cockpit, brightness: 1, idleTimerDisabled: true)
        XCTAssertEqual(exit.brightness, 0.54)
        XCTAssertNil(exit.idleTimerDisabled, "The ordinary driving face still needs to stay awake")
        let settings = power.update(demand: .none, brightness: 0.54, idleTimerDisabled: true)
        XCTAssertNil(settings.brightness)
        XCTAssertEqual(settings.idleTimerDisabled, false)
    }

    func testWarningRequiresAnIdentifiedCameraWithAValidLimitAndFreshLiveSpeedAboveIt() {
        let point = WhiteBladeGuidance(roadLimitKph: 50, cameraLimitKph: 60, cameraID: "camera-a")
        XCTAssertNil(WhiteBladeCameraWarning.Event(readout: readout(speed: 59), guidance: point))
        XCTAssertNil(WhiteBladeCameraWarning.Event(readout: readout(speed: 60), guidance: point))
        XCTAssertEqual(WhiteBladeCameraWarning.Event(readout: readout(speed: 61), guidance: point)?.limitKph, 60)
        let cameraOnly = WhiteBladeGuidance(cameraLimitKph: 60, cameraID: "camera-a")
        XCTAssertNotNil(WhiteBladeCameraWarning.Event(readout: readout(speed: 61), guidance: cameraOnly))
        for missing in [WhiteBladeGuidance.empty, .init(roadLimitKph: 50), .init(cameraLimitKph: 60),
                        .init(cameraLimitKph: 0, cameraID: "camera-a"), .init(cameraID: "camera-a")] {
            XCTAssertNil(WhiteBladeCameraWarning.Event(readout: readout(speed: 90), guidance: missing))
        }
        let stale = Telemetry(epoch: 2, origin: .live, speed: Reading(90, time: 5, epoch: 2, origin: .live))
        XCTAssertNil(WhiteBladeCameraWarning.Event(readout: .init(live: stale.resolve(at: 7)), guidance: point))
        let demo = HUDState(speedKph: 90, gear: .drive, brake: .unknown, origin: .demo)
        XCTAssertNil(WhiteBladeCameraWarning.Event(readout: .init(live: demo), guidance: point))
        XCTAssertNil(WhiteBladeCameraWarning.Event(readout: .unknown, guidance: point))
    }

    func testDemoReadoutIsMarkedAndKeepsTheLiveRangeRule() {
        let demo = WindshieldHUDReadout(demo: 72.4, gear: .forward(6))
        XCTAssertTrue(demo.isDemo)
        XCTAssertEqual(demo.speedText, "72")
        XCTAssertEqual(demo.gearText, "D6")
        for invalid in [nil, -1, 256, .nan] as [Double?] {
            XCTAssertEqual(WindshieldHUDReadout(demo: invalid, gear: .unknown).speedText, "-")
        }
        XCTAssertFalse(WindshieldHUDReadout.unknown.isDemo)
        XCTAssertNotEqual(WindshieldHUDReadout(demo: nil, gear: .unknown), .unknown,
                          "An unknown DEMO readout stays labelled as DEMO")
    }

    func testCameraWarningNeverMixesLiveAndSimulatedSources() {
        let real = WhiteBladeGuidance(cameraLimitKph: 60, cameraID: "camera-a")
        let simulated = WhiteBladeGuidance(cameraLimitKph: 60, cameraID: "demo-0-0", simulated: true)
        let demo = WindshieldHUDReadout(demo: 72, gear: .drive)
        XCTAssertEqual(WhiteBladeCameraWarning.Event(readout: demo, guidance: simulated)?.limitKph, 60)
        XCTAssertNil(WhiteBladeCameraWarning.Event(readout: demo, guidance: real))
        XCTAssertNil(WhiteBladeCameraWarning.Event(readout: readout(speed: 72), guidance: simulated))
        XCTAssertNotNil(WhiteBladeCameraWarning.Event(readout: readout(speed: 72), guidance: real))
        XCTAssertNil(WhiteBladeCameraWarning.Event(readout: WindshieldHUDReadout(demo: 60, gear: .drive), guidance: simulated))
    }

    func testPulseHasTwoSlowPeaksAndSettlesWithoutExtinguishingInk() {
        let start = 20.0
        let phase = WhiteBladeCameraWarning.Phase.pulsing(startedAt: start)
        let duration = WhiteBladeCameraWarning.pulseDuration
        XCTAssertEqual(duration, 2.6)
        let firstPeak = phase.ink(at: start + duration / 4)
        let secondPeak = phase.ink(at: start + 3 * duration / 4)
        XCTAssertEqual(firstPeak?.green ?? 0, 91.0 / 255, accuracy: 0.000001)
        XCTAssertEqual(secondPeak?.green ?? 0, 91.0 / 255, accuracy: 0.000001)
        XCTAssertGreaterThan(phase.ink(at: start + duration / 2)?.green ?? 0, 0.74)
        for elapsed in stride(from: 0, through: duration, by: 0.01) {
            XCTAssertGreaterThanOrEqual(phase.ink(at: start + elapsed)?.red ?? 0, 245.0 / 255)
        }
        XCTAssertEqual(phase.ink(at: start + duration), WhiteBladeCameraWarning.Phase.steady.ink(at: start + duration))
        XCTAssertEqual(phase.ink(at: start + 60), phase.ink(at: start + duration))
    }

    func testChangingFacesCannotRestartTheSameActiveWarning() {
        let guidance = WhiteBladeGuidance(cameraLimitKph: 60, cameraID: "camera-a")
        let event = WhiteBladeCameraWarning.Event(readout: readout(speed: 80), guidance: guidance)
        var warning = WhiteBladeCameraWarning()
        warning.update(event, presenting: false, reduceMotion: false, at: 1)
        XCTAssertEqual(warning.phase(for: event), .normal)
        warning.update(event, presenting: true, reduceMotion: false, at: 2)
        XCTAssertEqual(warning.phase(for: event), .pulsing(startedAt: 2))
        warning.update(event, presenting: true, reduceMotion: false, at: 2.4)
        XCTAssertEqual(warning.phase(for: event), .pulsing(startedAt: 2))
        warning.update(event, presenting: false, reduceMotion: false, at: 2.5)
        warning.update(event, presenting: true, reduceMotion: false, at: 6)
        XCTAssertEqual(warning.phase(for: event), .steady)
    }

    func testWarningRecoveryAndCooldownAcrossReadingsAndCameraChanges() {
        let first = WhiteBladeGuidance(cameraLimitKph: 60, cameraID: "camera-a")
        let second = WhiteBladeGuidance(cameraLimitKph: 55, cameraID: "camera-b")
        let event = WhiteBladeCameraWarning.Event(readout: readout(speed: 68), guidance: first)
        let recovered = WhiteBladeCameraWarning.Event(readout: readout(speed: 52), guidance: first)
        let newCamera = WhiteBladeCameraWarning.Event(readout: readout(speed: 68), guidance: second)
        var warning = WhiteBladeCameraWarning()
        warning.update(event, presenting: true, reduceMotion: false, at: 1)
        warning.update(event, presenting: true, reduceMotion: false, at: 3.7)
        XCTAssertEqual(warning.phase(for: event), .steady)
        warning.update(recovered, presenting: true, reduceMotion: false, at: 4)
        XCTAssertEqual(warning.phase(for: recovered), .normal)
        warning.update(event, presenting: true, reduceMotion: false, at: 4.5)
        XCTAssertEqual(warning.phase(for: event), .steady)
        warning.update(nil, presenting: true, reduceMotion: false, at: 5)
        XCTAssertEqual(warning.phase(for: nil), .normal)
        warning.update(newCamera, presenting: true, reduceMotion: false, at: 7.5)
        XCTAssertEqual(warning.phase(for: newCamera), .pulsing(startedAt: 7.5))
    }

    func testReduceMotionStartsSteadyAndFinishesAPulseWithoutReplayingIt() {
        let guidance = WhiteBladeGuidance(cameraLimitKph: 60, cameraID: "camera-a")
        let event = WhiteBladeCameraWarning.Event(readout: readout(speed: 68), guidance: guidance)
        for reducedInitially in [true, false] {
            var warning = WhiteBladeCameraWarning()
            warning.update(event, presenting: true, reduceMotion: reducedInitially, at: 1)
            XCTAssertEqual(warning.phase(for: event), reducedInitially ? .steady : .pulsing(startedAt: 1))
            warning.update(event, presenting: true, reduceMotion: true, at: 1.5)
            XCTAssertEqual(warning.phase(for: event), .steady)
            warning.update(event, presenting: true, reduceMotion: false, at: 1.6)
            XCTAssertEqual(warning.phase(for: event), .steady)
        }
    }

    private func readout(speed: Double) -> WindshieldHUDReadout {
        WindshieldHUDReadout(live: .init(speedKph: speed, gear: .drive, brake: .unknown, origin: .live))
    }

    private func projecting() -> WindshieldHUDSession {
        var state = WindshieldHUDSession()
        state.update(.init(isActive: true, hasBuiltInDisplay: true, orientation: .landscapeLeft))
        let calibration = WindshieldHUDCalibration(mount: .init(top: .vehicleLeft), mirror: .vertical)
        XCTAssertTrue(state.enterFromCockpit(top: .vehicleLeft, calibration: calibration))
        XCTAssertEqual(state.demand, .projection)
        return state
    }
}
