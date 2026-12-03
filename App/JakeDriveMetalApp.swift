import JakeCore
import SwiftUI

@main
@MainActor
struct JakeDriveMetalApp: App {
    @StateObject private var model = LabModel()
    @StateObject private var media = CockpitMediaStore()

    init() {
        // Retire invalid stored choices without resetting an explicitly selected installed font.
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: CockpitGlyphStyle.key), CockpitGlyphStyle(rawValue: raw) == nil {
            defaults.set(CockpitGlyphStyle.barlowCondensed.rawValue, forKey: CockpitGlyphStyle.key)
        }
    }

    var body: some Scene {
        WindowGroup { CockpitView(model: model, media: media) }
    }
}

@MainActor
struct CockpitView: View {
    @ObservedObject var model: LabModel
    @ObservedObject var media: CockpitMediaStore
    @AppStorage(CockpitGlyphStyle.key) private var style: CockpitGlyphStyle = .barlowCondensed
    @StateObject private var navigation = IntegratedNavigationController()
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var display = CockpitDisplayController()
    @State private var settingsPresented = false
    @State private var settingsPath: [CockpitSettingsRoute] = []

    var body: some View {
        drivingFace
            .windshieldHUDDisplay(display, readout: model.reflectedReadout, guidance: guidance)
            .background { CockpitWindowProbe(display: display).frame(width: 0, height: 0) }
            .statusBarHidden(true)
            .onChange(of: scenePhase, initial: true) { _, phase in
                display.setPhaseActive(phase == .active)
                model.setActive(phase == .active)
                navigation.update(active: phase == .active, live: model.liveEnabled)
            }
            .onChange(of: model.liveEnabled, initial: true) { _, live in
                navigation.update(active: scenePhase == .active, live: live)
            }
            .sheet(isPresented: $settingsPresented, onDismiss: {
                display.dismissControls()
                navigation.setControlsVisible(false)
                model.setControlsOpen(false)
            }) {
                CockpitSettingsView(model: model, media: media, display: display, glyphStyle: $style,
                                    path: $settingsPath, requestHUD: requestHUD,
                                    close: { settingsPresented = false })
                    .environmentObject(navigation)
            }
            .preferredColorScheme(.dark)
    }

    /// Real navigation runs only in LIVE and DEMO's synthetic route only in DEMO,
    /// so the HUD never pairs one source's speed with the other's camera.
    private var guidance: WhiteBladeGuidance {
        model.liveEnabled ? navigation.guidance : model.demoGuidance
    }

    @ViewBuilder private var drivingFace: some View {
        let style = CockpitGlyphRun.isInstalled(style) ? style : .barlowCondensed
        let session = display.session
        switch session.stage {
        case .cockpit:
            if session.pending == nil {
                VideoCockpitView(
                    readout: CockpitReadout(isLive: model.liveEnabled, connectionStatus: model.connectionStatus,
                                           speedKph: model.hudSpeedKph, gear: model.hudGear, rpm: model.spokenRPM,
                                           hasLiveData: model.liveEnabled && (model.hudSpeedKph != nil || model.hudGear != .unknown || model.spokenRPM != "-"),
                                           fuelLPer100Km: model.hudFuelLPer100Km),
                    style: style, media: media, playsBackground: scenePhase == .active && !session.controlsOpen,
                    enterHUD: hudShortcut, openSettings: { openSettings() }
                )
            } else {
                // Remove the video surface before the HUD or calibration is revealed.
                Color.black.ignoresSafeArea()
            }
        case .projection(let calibration):
            if scenePhase == .active {
                WindshieldHUDView(readout: model.reflectedReadout, style: .barlowCondensed, mirror: calibration.mirror,
                                  guidance: guidance, openControls: { openSettings() }, exit: display.exitHUD)
            } else {
                Color.black.ignoresSafeArea()
            }
        case .calibration(let mount):
            if scenePhase == .active {
                WindshieldHUDCalibrationView(mount: mount, style: .barlowCondensed,
                                             initialMirror: display.calibration(for: mount)?.mirror ?? .identity,
                                             save: { if display.saveCalibration($0) { openHUDSettings() } },
                                             cancel: openHUDSettings)
            } else {
                Color.black.ignoresSafeArea()
            }
        case .paused(let reason):
            ZStack {
                Color.black.ignoresSafeArea()
                if session.context.isActive && !session.controlsOpen {
                    WindshieldHUDPausedView(reason: reason, openControls: openHUDSettings, exit: display.exitHUD)
                }
            }
        }
    }

    private var hudShortcut: (@MainActor @Sendable () -> Void)? {
        guard scenePhase == .active,
              display.cockpitProjectionAvailable || display.cockpitNeedsCalibration else { return nil }
        return { [display] in display.enterHUDFromCockpit() }
    }

    private func openSettings(_ path: [CockpitSettingsRoute] = []) {
        guard !settingsPresented, !display.session.controlsOpen else { return }
        settingsPath = path
        navigation.setControlsVisible(true)
        model.setControlsOpen(true)
        display.openControls()
        settingsPresented = true
    }

    private func openHUDSettings() { openSettings([.windshieldHUD]) }

    private func requestHUD(_ request: WindshieldHUDSession.Request) {
        if display.request(request) { settingsPresented = false }
    }
}
