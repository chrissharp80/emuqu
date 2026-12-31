// Screen state while Get Me Back is up: keep-awake, the brightness override, and restarting
// location with the scene phase.

import CoreLocation
import SwiftUI
import UIKit

extension GetMeBackView {
    func withLifecycle(_ content: some View) -> some View {
        content
            .onAppear {
                prepareScreenState()
            }
            .onDisappear {
                resetScreenState()
            }
            .onChange(of: scenePhase) { _, phase in handleScenePhase(phase) }
    }

    /// Backgrounding stops the ambient location service and leaves the
    /// screen at whatever brightness the slider set. Back in the foreground
    /// with the screen still up, restart the service (without prompting) so
    /// the SOS country stays current, and re-apply the user's brightness;
    /// going to the background hands the system brightness back.
    private func handleScenePhase(_ phase: ScenePhase) {
        if phase == .active {
            dependencies.location.ambientLocationService.startIfAuthorized()
            if let brightnessOverride { screenWake.overrideBrightness(CGFloat(brightnessOverride)) }
        } else if phase == .background {
            screenWake.restoreBrightness()
        }
    }

    /// Keep-awake follows the user preference (`shouldKeepScreenOnDuringRecording`:
    /// on by default, off in Low Power Mode): they are presumably looking at
    /// the arrow while walking. It is a hold on the app's
    /// `ScreenWakeController`, so a strap download keeping the screen on is
    /// not cut short when this screen closes, nor this screen by the download.
    ///
    /// `AmbientLocationService.start()` runs here rather than in the global
    /// foreground onChange so the "where am I now" answer and the
    /// arrow-back-to-origin display have a warm cache the moment Get-Me-Back is
    /// engaged. A restored trail resumes recording here too.
    private func prepareScreenState() {
        if dependencies.app.settingsManager.settings.shouldKeepScreenOnDuringRecording, keepAwakeHold == nil {
            keepAwakeHold = screenWake.keepAwake(reason: "Get Me Back")
        }
        dependencies.location.ambientLocationService.start()
        // A no-op without a restored trail or while already engaged.
        recorder.resume()
    }

    /// Gives back this screen's keep-awake hold, whatever the setting says by
    /// now (a toggle flipped mid-view cannot leave the screen pinned awake),
    /// and the system brightness.
    private func resetScreenState() {
        if let keepAwakeHold {
            screenWake.release(keepAwakeHold)
            self.keepAwakeHold = nil
        }
        screenWake.restoreBrightness()
        brightnessOverride = nil
    }
}
