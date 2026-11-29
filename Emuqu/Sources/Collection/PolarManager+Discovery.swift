import Foundation

// BLE scanning and connect/disconnect live on `StrapDiscoveryCoordinator`.

extension PolarManager {
    /// Built on demand from the parts it uses. The SDK handle is created on
    /// the first scan or connect; the closure holds the manager weakly, so the
    /// coordinator never keeps it alive.
    var discovery: StrapDiscoveryCoordinator {
        StrapDiscoveryCoordinator(
            link: link, found: discoveryResults, pairings: pairings, stream: stream,
            prepareRadio: { [weak self] in self?.ensureApiReady() }
        )
    }

    /// Outside a session the app does not keep the strap. Going to the
    /// background lets go of it completely, so another app (Polar Flow, a
    /// gym machine) gets a connection of its own instead of one this app is
    /// still holding and setting up; coming back connects again, heart rate
    /// first. A session, a recording being started or stopped, or a download
    /// from the strap keeps the link. True when the strap was let go.
    func releaseStrapForBackground() -> Bool {
        guard connectionState == .connected || connectionState == .connecting, !stream.isStreaming,
              deviceRecording.recordingState == .idle, deviceRecording.activeTransfer == nil else { return false }
        debugLog("[PolarManager] App in the background with no session; letting go of the strap")
        if connectionState == .connecting { discovery.cancelConnection() } else { discovery.disconnect() }
        return true
    }
}
