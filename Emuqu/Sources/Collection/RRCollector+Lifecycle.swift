import Foundation
import UIKit

// MARK: - Lifecycle & Persisted State

extension RRCollector {
    // MARK: - Data Rescue Callback

    /// Hook PolarManager's rescue callback so a recording taken off the strap
    /// for no session (the rescue before arming, a download that turned out
    /// to be another session's) is backed up and recoverable from Lost
    /// Sessions instead of dropped, and so the strap's start sequence asks
    /// the archive-aware question of which stored recordings the app holds.
    /// A finished review then merges a rescue into the night it began during
    /// (`SessionRecoveryCoordinator.scheduleStrandedMerge`).
    func setupDataRescueCallback() {
        polarManager.deviceRecording.onUnrecoveredDataRescued = { [weak self] recording in
            self?.backUpRescuedRecording(recording)
        }
        polarManager.deviceRecording.savedRecordingCheck = { [weak self] start in
            self?.strapGuards.isStrapRecordingSaved(startedAt: start) ?? false
        }
        morning.onReviewEnded = { [weak self] in
            _ = self?.recovery.scheduleStrandedMerge()
            self?.downloadHeldStrapRecordings()
        }
        polarManager.deviceRecording.onStrapContentsRead = { [weak self] in
            self?.downloadHeldStrapRecordings()
        }
        // A download refused because work held the recorder (a review's
        // acceptance still holds it when the review ends) runs when the last
        // claim is released.
        ObservationLoop.observe(self, read: { $0.sessionState.recorderClaims.isEmpty }, onChange: { collector, isFree in
            if isFree { collector.downloadHeldStrapRecordings() }
        })
    }

    /// Downloads, unasked, the strap's stored recordings of nights the user
    /// kept that the app lacks, as soon as nothing stands in the way: the app
    /// open, the strap connected and not recording, and no session using it
    /// (`offersStrapRecovery`, `strapRecordingOwner`). That is when the strap
    /// answers in seconds; a morning's download, sent on the night's link as
    /// the app goes to the background, often gets no answer. Each recording
    /// goes to the rescue backup (`StrapRecordingCoordinator.rescueHeldRecordings`)
    /// and is merged into its night, adding the beats that night lacks
    /// (`SessionRecoveryCoordinator.scheduleStrandedMerge`). A recording
    /// still running, one of another app, or one of a discarded night is left
    /// for the Recover card. One at a time; run when a link has read the
    /// strap's contents, when the app comes to the front, when a review ends
    /// and when the last claim on the recorder is released. A failure leaves
    /// the recording on the strap for the next of those. A strap the app
    /// went to the background during is let go when the download ends.
    func downloadHeldStrapRecordings() {
        guard heldStrapDownload == nil, mayDownloadHeldStrapRecordings else { return }
        debugLog("[RRCollector] The strap holds a recording the app lacks — downloading it while the strap is connected and free")
        let download = Task { [weak self] in
            guard let self else { return }
            defer { heldStrapDownload = nil; polarManager.deviceRecording.unaskedDownload = nil }
            defer { releaseStrapIfInBackground() }
            await downloadHeldStrapRecordingsNow()
        }
        heldStrapDownload = download
        polarManager.deviceRecording.unaskedDownload = download
    }

    /// Lets the strap go when the app is no longer in front.
    private func releaseStrapIfInBackground() {
        if !appIsInFront() { polarManager.releaseStrapAfterBackgroundTransfer() }
    }

    /// One download of the kept nights' recordings the strap holds, then the
    /// merge of what was saved into those nights.
    private func downloadHeldStrapRecordingsNow() async {
        do {
            let saved = try await polarManager.recording.rescueHeldRecordings(
                belongsToKeptNight: { [strapGuards] start in strapGuards.keepsNight(runningAt: start) }
            )
            guard saved > 0 else {
                debugLog("[RRCollector] The strap holds no recording of a kept night the app lacks; nothing downloaded")
                return
            }
            debugLog("[RRCollector] Downloaded \(saved) recording(s) the strap held — merging them into their nights")
            _ = recovery.scheduleStrandedMerge()
        } catch where Task.isCancelled {
            debugLog("[RRCollector] The unasked download ended: the strap was needed. What it did not save stays on the strap")
        } catch {
            debugLog("[RRCollector] The strap's recording did not download (\(error)); it stays on the strap for the next try")
        }
    }

    /// `StrapRecordingPolicy.mayDownloadHeldRecordings`, read from the app now.
    private var mayDownloadHeldStrapRecordings: Bool {
        let link = polarManager.linkState
        let device = polarManager.deviceRecording
        return StrapRecordingPolicy.mayDownloadHeldRecordings(.init(
            appInFront: appIsInFront(),
            h10Connected: link.connectionState == .connected && link.connectedDeviceType == .h10,
            transfersInFlight: device.transfersInFlight,
            recordingState: device.recordingState,
            strapRecording: device.isRecordingOnDevice,
            recorderHeld: sessionState.blocksStart(),
            holdsRecordingNoSessionOwns: offersStrapRecovery
        ))
    }

    /// RawRRBackup is not thread-safe, so this stays on the main actor; the
    /// brief I/O (JSON + SHA256 + write) runs inside an operation the user is
    /// already waiting on. Dated by the recording's own start: recovery takes
    /// the capture date as the session start, and "now" would file last
    /// night's beats under tonight. The backup's id once it is on disk. A
    /// failed one is shown to the user, not only logged, and returns nil so
    /// the strap's start sequence keeps the strap's copy instead of clearing it.
    ///
    /// No session holds the recording, so it goes under an id of its own. A
    /// recording the strap dated is listed as a rescue (`IdLedger.strapRescues`):
    /// one that began during a night the archive keeps is merged into that
    /// night once the night is finished (`SessionRecoveryCoordinator.mergeStrandedFullerBackups`).
    private func backUpRescuedRecording(_ recording: StrapRecording) -> UUID? {
        let rescueId = UUID()
        let start = recording.startedAt.flatMap { $0 <= Date() ? $0 : nil }
        debugLog("[RRCollector] Rescuing \(recording.points.count) unrecovered points from device → backup \(rescueId.uuidString.prefix(8))")
        do {
            try rawBackup.backup(
                points: recording.points, sessionId: rescueId, deviceId: polarManager.linkState.connectedDeviceId,
                captureDate: start
            )
            if start != nil { IdLedger.strapRescues.note(rescueId) }
            debugLog("[RRCollector] Rescued \(recording.points.count) points to RawRRBackup (recoverable via Lost Sessions)")
            return rescueId
        } catch {
            debugLog("[RRCollector] Failed to rescue device data: \(error)", level: .error)
            sessionState.lastError = error
            return nil
        }
    }

    // MARK: - Emergency Backup

    /// Force-flush streaming data to disk immediately (iCloud catches up later).
    /// Called on app lifecycle events (background, terminate) so iOS jetsam
    /// kills never lose more than the last few heartbeats.
    /// Debounced: willResignActive and didEnterBackground fire back-to-back;
    /// only the first flush within 2 seconds actually runs.
    /// Pass `force: true` from willTerminate to bypass debounce (last chance to save).
    ///
    /// This does NOT launch CloudKit uploads. It runs during willResignActive /
    /// didEnterBackground / willTerminate; firing async network requests without
    /// a UIApplication background task causes iOS to kill the app when the ~30-
    /// second background window expires. The disk backup below is synchronous
    /// and safe, and iCloud catches up on the next regular 5-minute cycle.
    func emergencyBackupFlush(force: Bool = false) {
        // Debounce: willResignActive + didEnterBackground fire within milliseconds.
        // Skip debounce for willTerminate — it's our last chance before the process dies.
        if !force, let last = lastEmergencyFlush, Date().timeIntervalSince(last) < 2 { return }
        guard let session = sessionState.currentSession, streamingLifecycle.isOvernightStreaming || streamingLifecycle.isStreamingMode else { return }
        let buffer = polarManager.stream.streamedRRPoints
        guard !buffer.isEmpty else { return }
        lastEmergencyFlush = Date()
        rawBackup.incrementalBackup(
            points: buffer,
            sessionId: session.id,
            deviceId: polarManager.linkState.connectedDeviceId,
            captureDate: session.startDate,
            force: true
        )
        debugLog("[RRCollector] 🛟 Emergency backup flush: \(buffer.count) beats saved to disk")
    }

    /// Register for app lifecycle notifications so we flush data before iOS can kill us.
    ///
    /// Tokens are stored in `notificationObservers` so `deinit` removes
    /// them — block-based observers are NOT auto-removed on dealloc and would
    /// otherwise linger in `NotificationCenter` for every collector built
    /// (tests/previews build many), as `SessionReanalysisCoordinator` does
    /// for its listeners.
    /// The flush runs inline, not in a `Task`: UIKit exits as soon as the
    /// termination notification returns, so a deferred flush would never run and
    /// up to a minute of beats would go with it. Observers on `.main` make
    /// `assumeIsolated` sound.
    func setupLifecycleObservers() {
        observe(UIApplication.willResignActiveNotification) { $0.emergencyBackupFlush() }
        observe(UIApplication.didEnterBackgroundNotification) { $0.emergencyBackupFlush() }
        observe(UIApplication.willTerminateNotification) { $0.emergencyBackupFlush(force: true) }
        observe(UIApplication.didBecomeActiveNotification) { $0.downloadHeldStrapRecordings() }
    }

    /// Runs `action` on this collector, inline on the main queue, each time
    /// `name` is posted, for as long as the collector lives.
    private func observe(_ name: Notification.Name, _ action: @escaping @MainActor @Sendable (RRCollector) -> Void) {
        notificationObservers.add(NotificationCenter.default.addObserver(
            forName: name, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { action(self) }
        })
    }
}
