import Foundation
#if canImport(PolarBleSdk)
    import PolarBleSdk
#endif

/// Taking a recording off the strap's own memory.
///
/// Every flow in the app that downloads a recording — the device-recording
/// Stop, Retry, Recover, the morning and a pause, a workout's end, crash
/// recovery, the strap merge on a past session, and the rescue before arming
/// — goes through `fetchRecording`. There is one stop, one reader, one
/// — goes through `fetchRecording`. There is one stop, one reader, one
/// retry/reconnect loop and one date filter, so every flow refuses a
/// recording from an earlier session, runs under a hard deadline and
/// answers the Cancel button.
extension StrapRecordingCoordinator {
    // MARK: - The one fetch

    /// Stops the strap's running recording, if any, and downloads the
    /// recording that belongs to `recordedSince`: the newest one that started
    /// at or after it, or simply the newest when it is nil. A strap holding
    /// only older recordings throws `noRecordingSinceSessionStart` rather
    /// than hand back an earlier night as this one.
    ///
    /// Each phase runs under `budget`'s hard deadline, and a Cancel of
    /// `transfer` (`cancel(_:)`) ends it at once. Whatever happens, the app's recording state is left
    /// settled, never mid-`.stopping` or `.fetching`. `transfer` is the
    /// calling flow's (`beginTransfer`), which a Cancel marks.
    func fetchRecording(
        recordedSince: Date?, budget: StrapRecordingPolicy.TransferBudget, transfer: StrapTransfer
    ) async throws -> StrapRecording {
        try await fetchRecording(.newest(since: recordedSince), budget: budget, transfer: transfer)
    }

    /// `fetchRecording(recordedSince:budget:)` for the recording this app
    /// started for a device-recording session: on a Verity Sense, the
    /// recordings the sensor listed just before that start are left out
    /// (`StrapRecordingSelection.armedRecording`).
    func fetchArmedRecording(
        recordedSince: Date?, budget: StrapRecordingPolicy.TransferBudget, transfer: StrapTransfer
    ) async throws -> StrapRecording {
        try await fetchRecording(.armedRecording(since: recordedSince), budget: budget, transfer: transfer)
    }

    /// One H10 exercise by the id it is stored under: the rescue of each
    /// recording the app does not hold before a start clears the strap.
    func fetchRecording(
        exerciseId: String, budget: StrapRecordingPolicy.TransferBudget, transfer: StrapTransfer
    ) async throws -> StrapRecording {
        try await fetchRecording(.exercise(id: exerciseId), budget: budget, transfer: transfer)
    }

    private func fetchRecording(
        _ selection: StrapRecordingSelection, budget: StrapRecordingPolicy.TransferBudget, transfer: StrapTransfer
    ) async throws -> StrapRecording {
        guard let api = strapAPI, let deviceId = linkState.connectedDeviceId,
              linkState.connectionState == .connected else { throw PolarManager.PolarError.notConnected }
        device.transfersInFlight += 1
        defer { device.transfersInFlight -= 1 }
        if budget.showsProgress { device.shownTransfer = transfer }
        do {
            let stopped = try await runBounded(seconds: budget.stopSeconds, phase: "stop", transfer: transfer) {
                try await self.stopRunningRecording(api: api, deviceId: deviceId, showsProgress: budget.showsProgress, transfer: transfer)
            }
            let recording = try await runBounded(seconds: budget.downloadSeconds, phase: "download", transfer: transfer) {
                try await self.downloadWithRetries(
                    api: api, deviceId: deviceId, selection: selection,
                    showsProgress: budget.showsProgress, justStopped: stopped, transfer: transfer
                )
            }
            await noteDownloaded(recording, showsProgress: budget.showsProgress)
            return recording
        } catch {
            throw settleFailedTransfer(error, transfer: transfer)
        }
    }

    /// The quiet form: nil instead of an error, with the reason logged, and
    /// no progress on the Record screen. `budget` is `unattended` for the
    /// flows nobody watches, `userWaits` for a button waiting on its own
    /// spinner. A Verity Sense is only asked while its offline recording runs
    /// (`quickFetchDecision`); an H10 keeps its file either way and is always
    /// asked.
    func fetchRecordingIfAvailable(
        recordedSince: Date?, budget: StrapRecordingPolicy.TransferBudget = .unattended, transfer: StrapTransfer
    ) async -> StrapRecording? {
        let decision = StrapRecordingPolicy.quickFetchDecision(
            hasAPI: strapAPI != nil, hasDeviceId: linkState.connectedDeviceId != nil,
            isRecordingOnDevice: device.isRecordingOnDevice, deviceType: linkState.connectedDeviceType
        )
        guard decision == .fetchH10 || decision == .fetchVeritySense else {
            debugLog("[PolarManager] Strap download skipped: \(decision)")
            return nil
        }
        do {
            return try await fetchRecording(recordedSince: recordedSince, budget: budget, transfer: transfer)
        } catch {
            reportUnattendedFailure(error)
            return nil
        }
    }

    /// Say what actually failed, and never promise the night is safe: a
    /// fallback message must not make a claim the fallback cannot verify.
    private func reportUnattendedFailure(_ error: Error) {
        let stillOnStrap = device.isRecordingOnDevice || device.hasStoredExercise
        let tail = stillOnStrap
            ? "The strap still holds its own copy — recover it from the Record screen before starting anything new, which clears it."
            : "Scoring the live stream instead."
        debugLogExternal("Couldn't read the strap's internal recording — \(error). \(tail)", cause: .strap)
    }

    // MARK: - Starting, bounding and cancelling a transfer

    /// A flow that is about to take something off the strap starts here,
    /// once, and passes the transfer to every step, its reconnect and each
    /// item of a loop included, ending it when it is done (`endTransfer`).
    /// Beginning never clears a Cancel: one tapped while the flow was still
    /// reconnecting survives into the download, and one tapped during
    /// another flow is not undone by this one starting.
    func beginTransfer() -> StrapTransfer {
        StrapTransfer()
    }

    func endTransfer(_ transfer: StrapTransfer) {
        if device.shownTransfer === transfer { device.shownTransfer = nil }
    }

    /// A Cancel of one flow's transfer: it is marked, which stops its retry
    /// loop between attempts and its readiness waits (the transfer flows pass
    /// `!transfer.isCancelled` as the wait's `keepWaiting`, which
    /// `whenFeatureUsable` also checks before each retry), and the phase it
    /// is running ends, so a call the strap never answers ends at once.
    /// Other flows' transfers are left running.
    func cancel(_ transfer: StrapTransfer) {
        transfer.cancel()
        debugLog("[PolarManager] Fetch cancellation requested")
    }

    /// The Cancel on the Record screen's download progress: the transfer
    /// whose progress it shows (`StrapRecordingState.shownTransfer`).
    func cancelShownTransfer() {
        guard let shown = device.shownTransfer else { return }
        cancel(shown)
    }

    /// One phase under its hard deadline, cancellable by a Cancel of `transfer`.
    func runBounded<T: Sendable>(
        seconds: UInt64, phase: String, transfer: StrapTransfer, _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        if transfer.isCancelled { throw CancellationError() }
        let timeout = PolarManager.PolarError.fetchFailed("strap \(phase) timed out after \(seconds)s (strap unresponsive)")
        let task = Task { try await Deadline.race(seconds: TimeInterval(seconds), timeout: timeout, operation: operation) }
        let handle = StrapTransferHandle(cancel: { task.cancel() })
        device.activeTransfer = handle
        transfer.setRunningPhase(handle.cancel)
        defer {
            transfer.setRunningPhase(nil)
            if device.activeTransfer?.id == handle.id { device.activeTransfer = nil }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Nothing is in flight any more, so the state machine is settled; the
    /// strap's own flag stays what the strap last said. A cancelled transfer
    /// reads as one to the caller, since the user asked for it to stop; when
    /// it had also failed some other way (a phase deadline that ran out
    /// after the Cancel), that cause goes in the log rather than being lost.
    private func settleFailedTransfer(_ error: Error, transfer: StrapTransfer) -> Error {
        device.fetchProgress = nil
        if device.recordingState != .idle { device.recordingState = .idle }
        guard error is CancellationError || transfer.isCancelled else {
            debugLog("[PolarManager] Strap transfer failed: \(error)")
            return error
        }
        let cause = error is CancellationError ? "" : " (it had also failed: \(error))"
        debugLog("[PolarManager] Strap transfer cancelled by user\(cause)")
        return PolarManager.PolarError.fetchFailed("Cancelled by user")
    }

    /// The strap keeps its copy after a download, so it still holds one. The
    /// download is on record, but not as saved: the beats are only in memory
    /// until the flow that took them writes them to disk and says so
    /// (`noteSaved`, `noteDownloadsSaved`), and until then the strap's copy
    /// stays recoverable and is never cleared. The finished progress clears
    /// itself after a beat; the transfer does not wait for it.
    private func noteDownloaded(_ recording: StrapRecording, showsProgress: Bool) async {
        device.recordingState = .idle
        device.hasStoredExercise = true
        if let start = recording.startedAt {
            device.storedExerciseDate = start
            device.downloadLedger.markDownloaded(recordingStartedAt: start)
        }
        debugLog("[PolarManager] Downloaded \(recording.points.count) beats, started \(recording.startedAt?.description ?? "unknown")")
        guard showsProgress else { return }
        await device.showDownloadCompleteBriefly(message: "Downloaded \(recording.points.count) heartbeats!")
    }

    // MARK: - Reconnecting for a transfer

    /// Brings the strap back when the link has dropped, and reads what it is
    /// recording and holding before anything is decided from those flags.
    /// True when the strap is connected. Bounded by
    /// `StrapRecordingPolicy.reconnectWindowSeconds` and ended at once by
    /// Cancel or Skip, which mark `transfer`.
    func reconnectForTransfer(_ transfer: StrapTransfer) async -> Bool {
        guard linkState.connectionState != .connected else { return true }
        debugLog("[PolarManager] Strap not connected — reconnecting for the transfer…")
        discovery.connectToLastDevice()
        let window = StrapRecordingPolicy.reconnectWindowSeconds
        device.transfersInFlight += 1
        defer { device.transfersInFlight -= 1 }
        do {
            return try await runBounded(seconds: UInt64(window) + 5, phase: "reconnect", transfer: transfer) {
                await self.awaitLinkAndRecordingState(until: Date().addingTimeInterval(window))
            }
        } catch {
            debugLog("[PolarManager] Strap did not come back for the transfer: \(error)")
            return false
        }
    }

    private func awaitLinkAndRecordingState(until deadline: Date) async -> Bool {
        guard await link.awaitConnection(until: deadline) else { return false }
        await refreshRecordingState(until: deadline)
        return true
    }

    /// Reads whether the strap is recording and what it holds, once its
    /// recording feature is usable. True when the status was read; false when
    /// it could not be, leaving `isRecordingOnDevice` / `hasStoredExercise`
    /// at their previous values, which a caller deciding from them should
    /// not take as fresh.
    @discardableResult
    func refreshRecordingState(until deadline: Date) async -> Bool {
        let feature: StrapFeature = linkState.connectedDeviceType == .veritySense ? .offlineRecording : .h10Recording
        do {
            _ = try await link.whenFeatureUsable(feature, until: deadline) {
                try await checkRecordingStatus()
            }
            await checkForStoredExercises()
            return true
        } catch {
            debugLog("[PolarManager] Strap recording status unavailable — the recording flags keep their last values: \(error)")
            return false
        }
    }

    // MARK: - The one stop

    /// Stop whatever the strap is recording, as its own status reports it.
    /// True when a recording was running and is now stopped.
    private func stopRunningRecording(
        api: any StrapRadio, deviceId: String, showsProgress: Bool, transfer: StrapTransfer
    ) async throws -> Bool {
        if linkState.connectedDeviceType == .veritySense {
            return try await stopVeritySenseIfRecording(api: api, deviceId: deviceId, showsProgress: showsProgress, transfer: transfer)
        }
        return try await stopH10Recording(
            api: api, deviceId: deviceId, awaitFinalize: true, showsProgress: showsProgress, transfer: transfer,
            streamHoldsIt: false
        )
    }

    /// The one H10 stop. Asks the strap, stops it if it is recording, and
    /// returns the app's state to idle from the strap's own answer, so the
    /// next start is not refused for a recording that no longer runs. A stop
    /// that a download follows waits for the file to finalize. A recording
    /// whose beats the session saved from the stream (`streamHoldsIt`) goes on
    /// the saved record.
    ///
    /// A deadline (`Deadline.race`) that has already given up on this
    /// stop cancels the task but cannot cancel the strap's status query, whose
    /// late answer resumes it. Acting on it would stop the strap after the
    /// caller moved on, possibly ending a recording started since, so a
    /// cancelled stop sends nothing.
    ///
    /// `transfer` is the flow's whose Cancel ends the readiness wait; nil for
    /// a stop no Cancel may skip (a stale Cancel must not leave the strap
    /// running).
    func stopH10Recording(
        api: any StrapRadio, deviceId: String, awaitFinalize: Bool, showsProgress: Bool, transfer: StrapTransfer?,
        streamHoldsIt: Bool
    ) async throws -> Bool {
        if showsProgress { await device.updateProgress(.stopping, progress: 0.05, message: "Checking recording status...") }
        let status = try await link.whenFeatureUsable(
            .h10Recording, until: Date().addingTimeInterval(StrapRecordingPolicy.featureReadyWindowSeconds),
            while: { transfer?.isCancelled != true },
            perform: { try await h10RecordingStatus(api: api, deviceId: deviceId) }
        )
        try Task.checkCancellation()
        guard status.ongoing else {
            applyStatus(ongoing: false)
            return false
        }
        device.recordingState = .stopping
        if showsProgress { await device.updateProgress(.stopping, progress: 0.1, message: "Stopping recording...") }
        try await api.stopRecording(deviceId)
        let startedAt = StrapExerciseDecoder.recordingStart(fromExerciseId: status.entryId)
        markRecordingStopped(startedAt: startedAt)
        if streamHoldsIt, let startedAt { device.downloadLedger.markSaved(recordingStartedAt: startedAt) }
        if awaitFinalize { await awaitH10FileFinalize(api: api, deviceId: deviceId, entryId: status.entryId, showsProgress: showsProgress, transfer: transfer) }
        return true
    }

    /// The strap confirmed the stop: nothing records, and the strap now holds
    /// the finished file.
    private func markRecordingStopped(startedAt: Date?) {
        device.recordingState = .idle
        device.isRecordingOnDevice = false
        device.hasStoredExercise = true
        if let startedAt { device.storedExerciseDate = startedAt }
        debugLog("[PolarManager] Strap recording stopped (started \(startedAt?.description ?? "unknown"))")
    }

    /// A Verity Sense lists only completed recordings, so a running one is
    /// stopped first and the listing is read until it holds the recording
    /// just closed (`awaitVerityListing`). A stop that fails is logged and the
    /// completed recordings are read anyway.
    private func stopVeritySenseIfRecording(
        api: any StrapRadio, deviceId: String, showsProgress: Bool, transfer: StrapTransfer
    ) async throws -> Bool {
        let ongoing = try await link.whenFeatureUsable(
            .offlineRecording, until: Date().addingTimeInterval(StrapRecordingPolicy.featureReadyWindowSeconds),
            while: { !transfer.isCancelled },
            perform: { try await veritySenseRecordingStatus(api: api, deviceId: deviceId) }
        )
        guard ongoing else { return false }
        if showsProgress { await device.updateProgress(.stopping, progress: 0.05, message: "Stopping recording...") }
        let listedBefore = await verityListedKeys(api: api, deviceId: deviceId)
        do {
            try await stopOfflinePpiRecording()
        } catch {
            debugLog("[PolarManager] Could not stop the Verity Sense recording — reading completed ones: \(error)")
            return false
        }
        await awaitVerityListing(api: api, deviceId: deviceId, before: listedBefore, transfer: transfer)
        return true
    }

    /// Wait for the H10 to list the finished file before the download reads
    /// it. A full night is not written to flash in a fixed pause; a download
    /// fired too early hits a file that is not ready and spends the budget on
    /// retries. Polls the (fast) listing for the recording just stopped
    /// (`entryId`; any entry when the strap gave none), so an older exercise
    /// still listed does not end the wait. Bounded so a missing file falls
    /// through to the retry loop.
    private func awaitH10FileFinalize(
        api: any StrapRadio, deviceId: String, entryId: String, showsProgress: Bool, transfer: StrapTransfer?
    ) async {
        if showsProgress { await device.updateProgress(.finalizing, progress: 0.2, message: "Strap is saving data...") }
        let started = Date()
        for poll in 1 ... 30 {
            if transfer?.isCancelled == true || Task.isCancelled { return }
            if await h10Lists(entryId: entryId, api: api, deviceId: deviceId) {
                debugLog("[MorningTiming] H10 finalize ready after \(Int(Date().timeIntervalSince(started) * 1000))ms (\(poll) polls)")
                return
            }
            await sleepQuietly(500_000_000, context: "awaitH10FileFinalize")
        }
        debugLog("[MorningTiming] H10 finalize: no listed entry after ~15s — proceeding to the retry loop")
    }

    private func h10Lists(entryId: String, api: any StrapRadio, deviceId: String) async -> Bool {
        do {
            return try await listStoredExercises(api: api, deviceId: deviceId).contains { entryId.isEmpty || $0.entryId == entryId }
        } catch {
            debugLog("[PolarManager] Listing during finalize failed: \(error)")
            return false
        }
    }

    /// The inline stop at a session's end when nothing will be downloaded
    /// (a workout whose stream covered it, a skipped morning download), so
    /// the strap cannot keep recording off-body and refuse the next session.
    /// Bounded, and not subject to Cancel: a stale Cancel must not leave the
    /// strap running. No-op for a Verity Sense and when nothing records.
    ///
    /// `streamHoldsIt` is true when the session already saved this
    /// recording's beats from the live stream. The stopped recording then goes
    /// on the saved record (`StrapDownloadLedger.markSaved`), so the next start's rescue does not download
    /// it again; without it a walk's complete stream looked lost at bedtime.
    func stopDeviceRecordingIfNeeded(streamHoldsIt: Bool) async {
        guard StrapRecordingPolicy.shouldStopDeviceRecording(
            deviceType: linkState.connectedDeviceType, hasAPI: strapAPI != nil,
            hasDeviceId: linkState.connectedDeviceId != nil, isRecordingOnDevice: device.isRecordingOnDevice
        ), let api = strapAPI, let deviceId = linkState.connectedDeviceId else { return }
        let budget = StrapRecordingPolicy.TransferBudget.unattended
        do {
            _ = try await Deadline.race(
                seconds: TimeInterval(budget.stopSeconds),
                timeout: PolarManager.PolarError.fetchFailed("H10 stop timed out after \(budget.stopSeconds)s")
            ) {
                try await self.stopH10Recording(
                    api: api, deviceId: deviceId, awaitFinalize: false, showsProgress: false, transfer: nil,
                    streamHoldsIt: streamHoldsIt
                )
            }
        } catch {
            if device.recordingState != .idle { device.recordingState = .idle }
            debugLogExternal("H10 didn't confirm the recording stop — \(error). It is asked again before the next recording starts.", cause: .strap)
        }
    }

    /// `stopDeviceRecordingIfNeeded` for a workout already saved and on
    /// screen, whose stream held every beat. Nothing waits on it, so a strap
    /// that does not answer costs only its own deadline. It holds the strap
    /// as a transfer does (`transfersInFlight`): an arming started meanwhile
    /// waits for it (`requireArmingAllowed`) instead of racing its status
    /// read, whose late answer could otherwise stop the new recording, and
    /// the link is not released under it (`mayReleaseLink`). A link that
    /// dropped since the stop is brought back first.
    ///
    /// `streamHoldsIt` is true only when the workout was saved: the stopped
    /// recording then goes on the saved record. An unsaved workout leaves it
    /// off, so the strap's copy stays recoverable.
    func stopRecordingAfterSave(streamHoldsIt: Bool) async {
        device.transfersInFlight += 1
        defer { device.transfersInFlight -= 1 }
        let transfer = beginTransfer()
        defer { endTransfer(transfer) }
        guard await reconnectForTransfer(transfer) else {
            debugLogExternal("The strap didn't come back after the workout, so its own recording couldn't be stopped. It is asked again before the next recording starts.", cause: .strap)
            return
        }
        await stopDeviceRecordingIfNeeded(streamHoldsIt: streamHoldsIt)
    }

    // MARK: - The one download loop

    /// Quick retries while a just-stopped file finishes writing, then link
    /// resets for a transfer the SDK has wedged (`StrapRecordingPolicy.retryStep`).
    private func downloadWithRetries(
        api: any StrapRadio, deviceId: String, selection: StrapRecordingSelection, showsProgress: Bool, justStopped: Bool,
        transfer: StrapTransfer
    ) async throws -> StrapRecording {
        var attempt = 1
        while true {
            if transfer.isCancelled || Task.isCancelled { throw CancellationError() }
            do {
                return try await readWhenUsable(
                    api: api, deviceId: deviceId, selection: selection, attempt: attempt, showsProgress: showsProgress, transfer: transfer
                )
            } catch {
                let failure = Self.classify(error)
                debugLog("[PolarManager] Strap download attempt \(attempt) failed (\(failure)) \(Self.errorIdentity(error)): \(error)", level: .warning)
                try await prepareNextAttempt(
                    StrapRecordingPolicy.retryStep(after: failure, attempt: attempt, justStopped: justStopped),
                    after: error, attempt: attempt, showsProgress: showsProgress, transfer: transfer
                )
                attempt += 1
            }
        }
    }

    private func readWhenUsable(
        api: any StrapRadio, deviceId: String, selection: StrapRecordingSelection, attempt: Int, showsProgress: Bool,
        transfer: StrapTransfer
    ) async throws -> StrapRecording {
        try await link.whenFeatureUsable(
            downloadFeature, until: Date().addingTimeInterval(StrapRecordingPolicy.featureReadyWindowSeconds),
            while: { !transfer.isCancelled },
            perform: {
                try await readRecording(
                    api: api, deviceId: deviceId, selection: selection, attempt: attempt, showsProgress: showsProgress
                )
            }
        )
    }

    private var downloadFeature: StrapFeature {
        linkState.connectedDeviceType == .veritySense ? .offlineRecording : .h10Recording
    }

    /// The error's type, domain and code, logged with each failed download
    /// so device logs show which typed errors the SDK really surfaces.
    nonisolated static func errorIdentity(_ error: Error) -> String {
        let nsError = error as NSError
        return "type=\(String(reflecting: type(of: error))) domain=\(nsError.domain) code=\(nsError.code)"
    }

    /// What a failed attempt means for the next one. Polar's file-transfer
    /// answers that a retry cannot change count with the app's own: no such
    /// file (PFTP 103) is a file not written yet, and not permitted (PFTP 106)
    /// is a strap that will not hand the file over. An error of any other
    /// type is transient: the SDK erases error types on its listing and
    /// per-entry paths, so a narrower default would cut retries for a
    /// recoverable download.
    static func classify(_ error: Error) -> StrapRecordingPolicy.DownloadFailure {
        switch error as? PolarManager.PolarError {
        case .noRecordingSinceSessionStart?, .pairingLost?: return .deterministic
        case .noRecordingFound?: return .nothingListed
        default: break
        }
        switch strapFileAnswer(error) {
        case .missing?: return .nothingListed
        case .refused?: return .deterministic
        case nil: return .transient
        }
    }

    /// What a Polar file-transfer error says about the file asked for.
    enum StrapFileAnswer { case missing, refused }

    /// `.missing` for PFTP NO_SUCH_FILE_OR_DIRECTORY (103), `.refused` for
    /// OPERATION_NOT_PERMITTED (106), nil for anything else.
    nonisolated static func strapFileAnswer(_ error: Error) -> StrapFileAnswer? {
        #if canImport(PolarBleSdk)
            guard case let BlePsFtpException.responseError(errorCode: code) = error else { return nil }
            switch Protocol_PbPFtpError(rawValue: code) {
            case .noSuchFileOrDirectory?: return .missing
            case .operationNotPermitted?: return .refused
            default: return nil
            }
        #else
            return nil
        #endif
    }

    /// Whether a failed download of a stored recording means the strap will
    /// not hand it over at all: the file is refused or not there, which no
    /// later attempt changes, unlike a timeout or a dropped link.
    nonisolated static func strapWillNotHandOver(_ error: Error) -> Bool {
        if case PolarManager.PolarError.noRecordingFound = error { return true }
        return strapFileAnswer(error) != nil
    }

    private func prepareNextAttempt(
        _ step: StrapRecordingPolicy.RetryStep, after error: Error, attempt: Int, showsProgress: Bool, transfer: StrapTransfer
    ) async throws {
        switch step {
        case .giveUp:
            throw error
        case let .pause(milliseconds):
            try await Task.sleep(nanoseconds: milliseconds * 1_000_000)
        case .resetLink:
            if showsProgress {
                await device.updateProgress(.reconnecting, progress: 0.35, attempt: attempt + 1, maxAttempts: StrapRecordingPolicy.maxDownloadAttempts, message: "Resetting connection...")
            }
            await resetLinkForRetry(transfer)
        }
    }

    /// Reset the link, then wait on its own events for the strap to come back
    /// and its recording feature to be usable again.
    private func resetLinkForRetry(_ transfer: StrapTransfer) async {
        debugLog("[PolarManager] Resetting the strap link before the next download attempt...")
        if link.beginLinkReset() {
            _ = await link.awaitDisconnection(until: Date().addingTimeInterval(StrapRecordingPolicy.linkDropWaitSeconds))
        }
        let outcome = await link.awaitFeature(
            downloadFeature,
            until: Date().addingTimeInterval(StrapRecordingPolicy.featureReadyWindowSeconds),
            while: { !transfer.isCancelled }
        )
        debugLog("[PolarManager] Link reset for retry — \(downloadFeature): \(outcome)")
    }

    // MARK: - The one reader

    private func readRecording(
        api: any StrapRadio, deviceId: String, selection: StrapRecordingSelection, attempt: Int, showsProgress: Bool
    ) async throws -> StrapRecording {
        device.recordingState = .fetching
        if showsProgress {
            await device.updateProgress(.fetchingData, progress: 0.5, attempt: attempt, maxAttempts: StrapRecordingPolicy.maxDownloadAttempts, message: "Downloading...")
        }
        let recording = try await readFromStrap(api: api, deviceId: deviceId, selection: selection)
        try Task.checkCancellation()
        return recording
    }

    /// A Verity Sense files no exercise ids, so an `.exercise` selection
    /// names nothing on it and finds nothing, rather than taking every
    /// completed recording.
    private func readFromStrap(api: any StrapRadio, deviceId: String, selection: StrapRecordingSelection) async throws -> StrapRecording {
        guard linkState.connectedDeviceType == .veritySense else {
            return try await readH10Recording(api: api, deviceId: deviceId, selection: selection)
        }
        switch selection {
        case let .newest(since): return try await readVeritySenseRecording(recordedSince: since)
        case let .armedRecording(since): return try await readArmedVerityRecording(deviceId: deviceId, recordedSince: since)
        case .exercise: throw PolarManager.PolarError.noRecordingFound
        }
    }

    /// The recordings since `recordedSince` that the sensor did not list just
    /// before its recording began. With no such listing, or nothing left
    /// once it is applied, every recording since `recordedSince`, as
    /// `readVeritySenseRecording` reads them.
    private func readArmedVerityRecording(deviceId: String, recordedSince: Date?) async throws -> StrapRecording {
        guard let listed = device.verityLedger.armingListing(deviceId: deviceId) else {
            debugLog("[PolarManager] No Verity Sense listing from the start; reading every recording since \(String(describing: recordedSince))")
            return try await readVeritySenseRecording(recordedSince: recordedSince)
        }
        do {
            return try await readVeritySenseRecording(recordedSince: recordedSince, excludingKeys: listed)
        } catch PolarManager.PolarError.noRecordingFound {
            debugLog("[PolarManager] Nothing on the Verity Sense beyond what it listed at the start; reading every recording since \(String(describing: recordedSince))")
            return try await readVeritySenseRecording(recordedSince: recordedSince)
        }
    }

    private func readH10Recording(api: any StrapRadio, deviceId: String, selection: StrapRecordingSelection) async throws -> StrapRecording {
        let entry = try await selectedRecording(api: api, deviceId: deviceId, selection: selection)
        let exercise = try await api.fetchExercise(deviceId, entry: entry)
        return StrapRecording(
            points: Self.convertToRRPoints(exercise),
            startedAt: StrapExerciseDecoder.recordingStart(fromExerciseId: entry.entryId)
        )
    }

    private func selectedRecording(
        api: any StrapRadio, deviceId: String, selection: StrapRecordingSelection
    ) async throws -> PolarExerciseEntry {
        switch selection {
        case let .newest(since), let .armedRecording(since):
            return try await sessionRecording(api: api, deviceId: deviceId, recordedSince: since)
        case let .exercise(id): return try await storedExercise(id: id, api: api, deviceId: deviceId)
        }
    }

    private func storedExercise(id: String, api: any StrapRadio, deviceId: String) async throws -> PolarExerciseEntry {
        let entries = try await listStoredExercises(api: api, deviceId: deviceId)
        guard let entry = entries.first(where: { $0.entryId == id }) else { throw PolarManager.PolarError.noRecordingFound }
        return entry
    }

    /// The newest stored exercise that belongs to this session.
    private func sessionRecording(api: any StrapRadio, deviceId: String, recordedSince: Date?) async throws -> PolarExerciseEntry {
        let entries = try await listStoredExercises(api: api, deviceId: deviceId)
        if let entry = Self.newestSessionEntry(entries, recordedSince: recordedSince) {
            return entry
        }
        if !entries.isEmpty, let recordedSince {
            debugLog("[PolarManager] \(entries.count) stored exercise(s) on the H10, none started since \(recordedSince) — not scoring an older recording as this session")
            throw PolarManager.PolarError.noRecordingSinceSessionStart
        }
        throw PolarManager.PolarError.noRecordingFound
    }

    /// With a session start, only a recording inside the session's span
    /// counts (`StrapRecordingPolicy.recording(startedAt:belongsToSessionStartedAt:)`,
    /// the rule recovery uses: from the start, less the id's slack, to 24 h
    /// after it), so a later session's recording is not taken; without one,
    /// the newest of all.
    private static func newestSessionEntry(_ entries: [PolarExerciseEntry], recordedSince: Date?) -> PolarExerciseEntry? {
        guard let recordedSince else {
            return StrapExerciseDecoder.newestRecording(entries, exerciseId: \.entryId, notBefore: nil)
        }
        let inSpan = entries.filter { entry in
            guard let start = StrapExerciseDecoder.recordingStart(fromExerciseId: entry.entryId) else { return false }
            return StrapRecordingPolicy.recording(startedAt: start, belongsToSessionStartedAt: recordedSince)
        }
        return StrapExerciseDecoder.newestRecording(inSpan, exerciseId: \.entryId, notBefore: recordedSince)
    }

    /// The Verity Sense's completed offline recordings since `recordedSince`,
    /// joined into one series.
    private func readVeritySenseRecording(recordedSince: Date?, excludingKeys: Set<String> = []) async throws -> StrapRecording {
        let recording = try await fetchOfflinePpiRecording(recordedSince: recordedSince, excludingKeys: excludingKeys)
        guard !recording.points.isEmpty else { throw PolarManager.PolarError.noRecordingFound }
        return recording
    }

    private static func convertToRRPoints(_ exercise: PolarExerciseData) -> [RRPoint] {
        debugLog("[PolarManager] Converting exercise data: \(exercise.samples.count) samples")
        return StrapExerciseDecoder.rrPoints(fromIntervalsMs: exercise.samples.map(Int.init))
    }
}

/// The phase of a strap transfer that is running now, so Cancel can end it.
struct StrapTransferHandle: Sendable {
    let id = UUID()
    let cancel: @Sendable () -> Void
}

/// Which recording a transfer takes off the strap.
enum StrapRecordingSelection: Sendable {
    /// The newest one that started at or after `since`; the newest of all
    /// when nil.
    case newest(since: Date?)
    /// As `newest`, for the recording this app started for a
    /// device-recording session. On a Verity Sense, the recordings listed
    /// just before that start are left out
    /// (`VerityRecordingLedger.armingListing`); an H10 reads as `newest`.
    case armedRecording(since: Date?)
    /// One H10 exercise, by the id it is stored under.
    case exercise(id: String)
}
