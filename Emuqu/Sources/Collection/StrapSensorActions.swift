import Foundation

/// What the strap screens ask of the Bluetooth link, as intents. The views
/// call these and read state; the order of link calls an intent needs (drop
/// the live link before forgetting the strap, cancel a connect in flight)
/// lives here, once.
///
/// Built on demand from the manager's parts (`PolarManager.sensorActions`),
/// so it holds no reference back to the manager.
@MainActor
struct StrapSensorActions {
    let discovery: StrapDiscoveryCoordinator
    let pairings: StrapPairings
    let recording: StrapRecordingCoordinator
    let linkState: StrapLinkState
    let stream: StrapStreamSession
    let device: StrapRecordingState

    /// The strap feeds a recording: streaming beats (a quick reading, an
    /// overnight stream or a workout) or a recording on the strap the app
    /// drives.
    var feedsRecording: Bool { stream.isStreaming || device.recordingState != .idle }

    func findStraps() { discovery.startScanning() }
    func stopFinding() { discovery.stopScanning() }
    func pair(deviceId: String) { discovery.connect(deviceId: deviceId) }
    func reconnectLastStrap() { discovery.connectToLastDevice() }
    func abandonConnect() { discovery.cancelConnection() }
    func dropLink() { discovery.disconnect() }

    /// Forget `deviceId`: drop its live link, or cancel a connect to it in
    /// flight, then remove it from the paired list. Removed alone, the link
    /// would stay up to a strap the app no longer lists.
    func forget(deviceId: String) {
        if linkState.connectionState == .connected, linkState.connectedDeviceId == deviceId {
            discovery.disconnect()
        } else if linkState.connectionState == .connecting, linkState.pendingDeviceId == deviceId {
            discovery.cancelConnection()
        }
        pairings.removeKnownDevice(id: deviceId)
    }

    /// Cancels the download whose progress the Record screen shows.
    func stopTransfer() { recording.cancelShownTransfer() }
    func eraseStoredRecordings() async throws { try await recording.discardStoredExercises() }
}
