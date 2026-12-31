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

    /// The strap screens' intents (`StrapSensorActions`), over the same parts.
    var sensorActions: StrapSensorActions {
        StrapSensorActions(
            discovery: discovery, pairings: pairings, recording: recording,
            linkState: linkState, stream: stream, device: deviceRecording
        )
    }

    /// Going to the background with no session.
    ///
    /// Only a linked strap whose beats are arriving is held: each beat wakes
    /// the app on its `bluetooth-central` background mode, so the hold is
    /// looked at for as long as it lasts. Anything else (a connect still
    /// pending, a lookup scanning, a silent feed) wakes nothing, and a timer
    /// does not run while the app is suspended, so it is let go now. A hold
    /// ends at `grace` of wall-clock time (`StrapLinkConstants.backgroundGraceSec`), judged on every wake and every beat
    /// past it, or as soon as the strap drops or its beats stop, unless the
    /// app is back first (`strapReturnedToForeground`).
    func holdStrapForBackground(grace: TimeInterval = StrapLinkConstants.backgroundGraceSec) {
        linkRuntime.backgroundReleaseTask?.cancel()
        guard connectionState == .connected, feedStatus.isDelivering else {
            endBackgroundHold()
            return
        }
        linkRuntime.backgroundReleaseAt = Date().addingTimeInterval(grace)
        linkRuntime.backgroundReleaseTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.keepsBackgroundHold() {
                _ = await self.linkRuntime.signal.wait(timeout: StrapLinkConstants.backgroundHoldCheckSec)
            }
            guard !Task.isCancelled else { return }
            self?.endBackgroundHold()
        }
    }

    private func keepsBackgroundHold(now: Date = Date()) -> Bool {
        guard let releaseAt = linkRuntime.backgroundReleaseAt else { return false }
        return now < releaseAt && connectionState == .connected && feedStatus.isDelivering
    }

    private func endBackgroundHold() {
        linkRuntime.backgroundReleaseTask = nil
        linkRuntime.backgroundReleaseAt = nil
        if releaseStrapForBackground() { linkRuntime.releasedForBackground = true }
    }

    /// Back in the foreground: a strap still held needs nothing, and one let
    /// go in the background is connected again.
    func strapReturnedToForeground() {
        linkRuntime.backgroundReleaseTask?.cancel()
        linkRuntime.backgroundReleaseTask = nil
        linkRuntime.backgroundReleaseAt = nil
        guard linkRuntime.releasedForBackground else { return }
        linkRuntime.releasedForBackground = false
        discovery.connectToLastDevice()
    }

    /// Outside a session the app does not keep the strap in the background
    /// past the hold. It lets go of it completely, so another app (Polar
    /// Flow, a gym machine) gets a connection of its own instead of one this
    /// app is still holding and setting up; coming back connects again. A
    /// link is disconnected, a connect the user started is cancelled, and a
    /// strap being chased after a drop is abandoned; each also ends the Heart
    /// Rate Service's connection, pending connect and scan. A session, a
    /// recording being started or stopped, or a download from the strap keeps
    /// the link: a download counts from its first question to the strap to
    /// its last (`transfersInFlight`), between its bounded phases too. True
    /// when the strap was let go.
    /// A transfer that kept the strap linked when the app went to the
    /// background (`releaseStrapForBackground` refuses during one) lets it go
    /// when it ends, once the background hold has run out.
    func releaseStrapAfterBackgroundTransfer() {
        guard linkRuntime.backgroundReleaseAt == nil, !linkRuntime.releasedForBackground else { return }
        if releaseStrapForBackground() { linkRuntime.releasedForBackground = true }
    }

    func releaseStrapForBackground() -> Bool {
        guard connectionState != .scanning, !stream.isStreaming, deviceRecording.transfersInFlight == 0,
              deviceRecording.recordingState == .idle, deviceRecording.activeTransfer == nil else { return false }
        if connectionState == .connected {
            discovery.disconnect()
        } else if pendingDeviceId != nil {
            discovery.cancelConnection()
        } else if !discovery.abandonReconnect() {
            return false
        }
        debugLog("[PolarManager] App in the background with no session; letting go of the strap")
        return true
    }
}
