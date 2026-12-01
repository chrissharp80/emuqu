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

    /// How long the strap is kept after the app goes to the background with
    /// no session: two and a half minutes of wall-clock time.
    ///
    /// Long enough for the trips that end in coming straight back: iOS
    /// Settings → Bluetooth, a reply to a message, a look at Polar Flow. Let
    /// go at once, each of those is a fresh connect on the way back, which
    /// waits for the strap to advertise and repeats the SDK's setup of it
    /// (25–70 s on a busy link, minutes when the strap is slow to advertise).
    /// Short enough that a phone put away for the night, or left in a bag,
    /// lets the strap go within minutes: another app gets it, and an idle
    /// link holding the Heart Rate Service open does not run the strap's and
    /// the phone's batteries.
    nonisolated static let backgroundGraceSec: TimeInterval = 150
    /// How often a hold looks at the clock and the link while the app is awake.
    nonisolated static let backgroundHoldCheckSec: TimeInterval = 5

    /// Going to the background with no session.
    ///
    /// Only a linked strap whose beats are arriving is held: each beat wakes
    /// the app on its `bluetooth-central` background mode, so the hold is
    /// looked at for as long as it lasts. Anything else (a connect still
    /// pending, a lookup scanning, a silent feed) wakes nothing, and a timer
    /// does not run while the app is suspended, so it is let go now. A hold
    /// ends at `grace` of wall-clock time, judged on every wake and every beat
    /// past it, or as soon as the strap drops or its beats stop, unless the
    /// app is back first (`strapReturnedToForeground`).
    func holdStrapForBackground(grace: TimeInterval = PolarManager.backgroundGraceSec) {
        linkRuntime.backgroundReleaseTask?.cancel()
        guard connectionState == .connected, feedStatus == .live else {
            endBackgroundHold()
            return
        }
        linkRuntime.backgroundReleaseAt = Date().addingTimeInterval(grace)
        linkRuntime.backgroundReleaseTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.keepsBackgroundHold() {
                _ = await self.linkRuntime.signal.wait(timeout: PolarManager.backgroundHoldCheckSec)
            }
            guard !Task.isCancelled else { return }
            self?.endBackgroundHold()
        }
    }

    private func keepsBackgroundHold(now: Date = Date()) -> Bool {
        guard let releaseAt = linkRuntime.backgroundReleaseAt else { return false }
        return now < releaseAt && connectionState == .connected && feedStatus == .live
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
    /// the link. True when the strap was let go.
    func releaseStrapForBackground() -> Bool {
        guard connectionState != .scanning, !stream.isStreaming,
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
