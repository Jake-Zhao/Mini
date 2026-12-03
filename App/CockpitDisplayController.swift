import Combine
import JakeCore
import SwiftUI
import UIKit

/// The presentation owner lives with the root window, not with a HUD frame or
/// with the BLE model. UIKit events release display settings before a view update.
@MainActor
final class CockpitDisplayController: ObservableObject {
    @Published private(set) var session = WindshieldHUDSession()
    @Published private(set) var cameraWarning = WhiteBladeCameraWarning()
    private var warningEvent: WhiteBladeCameraWarning.Event?
    private var reduceMotion = false
    private var power = CockpitDisplayPower()
    private weak var window: UIWindow?
    private weak var scene: UIWindowScene?
    private var builtInScreen: UIScreen?
    private var geometryObserver: NSKeyValueObservation?
    private var observers: [AnyCancellable] = []
    private var sceneActive = false
    private var phaseActive = false
    private var live = true

    func attach(to nextWindow: UIWindow?) {
        guard let nextWindow, let nextScene = nextWindow.windowScene else {
            detach()
            return
        }
        guard nextWindow !== window || nextScene !== scene else { return }
        detach()
        window = nextWindow
        scene = nextScene
        sceneActive = nextScene.activationState == .foregroundActive
        let screen = nextScene.screen
        // Write only through this window's screen. UIKit exposes brightness
        // only on the device screen; .main is used just for the identity check.
        builtInScreen = nextScene.session.role == .windowApplication && screen === UIScreen.main ? screen : nil

        let center = NotificationCenter.default
        observers = [
            center.publisher(for: UIScene.didActivateNotification, object: nextScene).sink { [weak self] _ in
                self?.setSceneActive(true)
            },
            Publishers.Merge(center.publisher(for: UIScene.willDeactivateNotification, object: nextScene),
                             center.publisher(for: UIScene.didEnterBackgroundNotification, object: nextScene)).sink { [weak self] _ in
                self?.setSceneActive(false)
            },
            center.publisher(for: UIScene.didDisconnectNotification, object: nextScene).sink { [weak self] _ in
                self?.detach()
            },
            center.publisher(for: UIWindow.didBecomeKeyNotification, object: nextWindow).sink { [weak self] _ in
                self?.refreshContext()
            },
            center.publisher(for: UIWindow.didResignKeyNotification, object: nextWindow).sink { [weak self] _ in
                self?.refreshContext()
            },
            Publishers.Merge(center.publisher(for: ProcessInfo.thermalStateDidChangeNotification),
                             center.publisher(for: .NSProcessInfoPowerStateDidChange))
                .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refreshContext() },
        ]
        if let builtInScreen {
            observers.append(center.publisher(for: UIScreen.brightnessDidChangeNotification, object: builtInScreen)
                .sink { [weak self, weak builtInScreen] _ in
                    if let self, let builtInScreen { power.brightnessChanged(to: Double(builtInScreen.brightness)) }
                })
        }
        // Unlike size alone, effectiveGeometry also detects a switch between
        // the two landscape directions. It reports the interface, not the phone's heading.
        geometryObserver = nextScene.observe(\.effectiveGeometry) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.refreshContext() }
            } else {
                Task { @MainActor [weak self] in self?.refreshContext() }
            }
        }
        refreshContext()
    }

    func detach() {
        guard window != nil || scene != nil || geometryObserver != nil else { return }
        geometryObserver = nil
        observers.removeAll()
        window = nil
        scene = nil
        sceneActive = false
        refreshContext() // releases against the screen that was actually changed
        builtInScreen = nil
    }

    func setPhaseActive(_ active: Bool) {
        phaseActive = active
        refreshContext()
    }

    func setLive(_ live: Bool) {
        self.live = live
        refreshContext()
    }

    func openControls() { change { $0.openControls() } }

    var cockpitProjectionAvailable: Bool {
        if case .projection? = cockpitEntry { return true }
        return false
    }

    var cockpitNeedsCalibration: Bool {
        if case .calibration? = cockpitEntry { return true }
        return false
    }

    private var cockpitEntry: WindshieldHUDSession.Stage? {
        let top = selectedTop
        return session.cockpitEntry(top: top, calibration: calibration(for: .init(top: top)))
    }

    func enterHUDFromCockpit(isLive: Bool) {
        // Re-read the mode, window and mount at recognition time.
        setLive(isLive)
        let top = selectedTop
        change { _ = $0.enterFromCockpit(top: top, calibration: calibration(for: .init(top: top))) }
    }

    func request(_ request: WindshieldHUDSession.Request) -> Bool {
        refreshContext()
        var next = session
        guard next.request(request) else { return false }
        commit(next)
        return true
    }

    func dismissControls() {
        refreshContext()
        change { $0.dismissControls() }
    }

    func exitHUD() { change { $0.exit() } }

    private var selectedTop: WindshieldHUDTop {
        UserDefaults.standard.string(forKey: WindshieldHUDTop.preferenceKey)
            .flatMap(WindshieldHUDTop.init(rawValue:)) ?? .vehicleLeft
    }

    func calibration(for mount: WindshieldHUDMount) -> WindshieldHUDCalibration? {
        let load: (String) -> WindshieldHUDMirror? = { key in
            UserDefaults.standard.string(forKey: key).flatMap(WindshieldHUDMirror.init(rawValue:))
        }
        guard let mirror = load(mount.calibrationKey) ?? mount.legacyMirror(load: load) else { return nil }
        return WindshieldHUDCalibration(mount: mount, mirror: mirror)
    }

    func chooseCalibrationTop(_ top: WindshieldHUDTop) {
        change { $0.chooseCalibrationTop(top) }
    }

    func saveCalibration(_ mirror: WindshieldHUDMirror) -> Bool {
        refreshContext()
        guard case .calibration(let mount) = session.stage else { return false }
        UserDefaults.standard.set(mirror.rawValue, forKey: mount.calibrationKey)
        UserDefaults.standard.set(mount.top.rawValue, forKey: WindshieldHUDTop.preferenceKey)
        exitHUD()
        return true
    }

    fileprivate func updateCameraWarning(_ event: WhiteBladeCameraWarning.Event?, reduceMotion: Bool) {
        warningEvent = event
        self.reduceMotion = reduceMotion
        advanceCameraWarning(presenting: session.demand == .projection)
    }

    private func advanceCameraWarning(presenting: Bool) {
        var next = cameraWarning
        next.update(warningEvent, presenting: presenting, reduceMotion: reduceMotion, at: ProcessInfo.processInfo.systemUptime)
        if next != cameraWarning { cameraWarning = next }
    }

    private func setSceneActive(_ active: Bool) {
        sceneActive = active
        refreshContext()
    }

    private func refreshContext() {
        let orientation: WindshieldHUDOrientation?
        switch scene?.effectiveGeometry.interfaceOrientation {
        case .portrait: orientation = .portrait
        case .portraitUpsideDown: orientation = .portraitUpsideDown
        case .landscapeLeft: orientation = .landscapeLeft
        case .landscapeRight: orientation = .landscapeRight
        default: orientation = nil
        }
        let process = ProcessInfo.processInfo
        let context = WindshieldHUDSession.Context(
            isActive: phaseActive && sceneActive && window?.isKeyWindow == true,
            hasBuiltInDisplay: builtInScreen != nil && scene?.screen === builtInScreen,
            orientation: orientation, isLive: live,
            highBrightnessAllowed: !process.isLowPowerModeEnabled &&
                (process.thermalState == .nominal || process.thermalState == .fair)
        )
        change { $0.update(context) }
    }

    private func change(_ update: (inout WindshieldHUDSession) -> Void) {
        var next = session
        update(&next)
        commit(next)
    }

    private func commit(_ next: WindshieldHUDSession) {
        guard next != session else { return }
        let app = UIApplication.shared
        let changes = power.update(demand: next.demand, brightness: builtInScreen.map { Double($0.brightness) },
                                   idleTimerDisabled: app.isIdleTimerDisabled)
        if let brightness = changes.brightness { builtInScreen?.brightness = CGFloat(brightness) }
        if let idleTimerDisabled = changes.idleTimerDisabled { app.isIdleTimerDisabled = idleTimerDisabled }
        advanceCameraWarning(presenting: next.demand == .projection)
        session = next
    }
}

@MainActor
extension View {
    func windshieldHUDDisplay(_ display: CockpitDisplayController, readout: WindshieldHUDReadout,
                               guidance: WhiteBladeGuidance) -> some View {
        modifier(WindshieldHUDDisplayModifier(display: display, event: .init(readout: readout, guidance: guidance)))
    }
}

/// Attach to the stable root so a face transition cannot restart an alert.
@MainActor
private struct WindshieldHUDDisplayModifier: ViewModifier {
    let display: CockpitDisplayController
    let event: WhiteBladeCameraWarning.Event?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Input: Equatable {
        let event: WhiteBladeCameraWarning.Event?
        let reduceMotion: Bool
    }

    func body(content: Content) -> some View {
        content.environmentObject(display)
            .onChange(of: Input(event: event, reduceMotion: reduceMotion), initial: true) { _, input in
                display.updateCameraWarning(input.event, reduceMotion: input.reduceMotion)
            }
    }
}

/// Resolve the actual containing window rather than looking for an arbitrary scene.
@MainActor
struct CockpitWindowProbe: UIViewRepresentable {
    let display: CockpitDisplayController

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.display = display
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ uiView: Probe, context: Context) {}
    static func dismantleUIView(_ uiView: Probe, coordinator: ()) { uiView.unbind() }

    final class Probe: UIView {
        weak var display: CockpitDisplayController?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // An adapted settings sheet can cover the presenter. Keep observing
            // its scene until disconnect or teardown rather than treating that as focus loss.
            guard window != nil else { return }
            Task { @MainActor [weak self] in
                guard let self, let window else { return }
                display?.attach(to: window)
            }
        }

        func unbind() {
            display?.detach()
            display = nil
        }
    }
}
