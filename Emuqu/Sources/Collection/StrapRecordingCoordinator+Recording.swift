import CoreBluetooth
import Foundation

#if canImport(PolarBleSdk)
    import PolarBleSdk
#endif

extension StrapRecordingCoordinator {
    // MARK: - Recording Control (H10 Internal Memory)

    /// Start internal recording on the connected device.
    /// H10: exercise recording. Verity Sense: offline PPI recording.
    /// Both survive BLE disconnect and app backgrounding. `stillWanted` is
    /// asked again before each destructive step, so a session that ended
    /// meanwhile never has the strap cleared or started under it.
    func startRecording(while stillWanted: () -> Bool = { true }) async throws {
        #if canImport(PolarBleSdk)
            switch StrapRecordingPolicy.startDecision(
                hasAPI: strapAPI != nil,
                hasDeviceId: linkState.connectedDeviceId != nil,
                connectionState: linkState.connectionState,
                recordingState: device.recordingState,
                isRecordingOnDevice: device.isRecordingOnDevice,
                deviceType: linkState.connectedDeviceType
            ) {
            case .notConnected: throw PolarManager.PolarError.notConnected
            case .alreadyRecording: throw PolarManager.PolarError.alreadyRecording
            case .startVeritySense: try await startVeritySenseRecording(while: stillWanted)
            case .startH10: try await startH10Recording(while: stillWanted)
            }
        #else
            throw PolarManager.PolarError.sdkNotAvailable
        #endif
    }

    /// Start a recording that holds only the session about to begin.
    ///
    /// A recording still running on the strap belongs to an earlier session
    /// that was never retrieved. It is stopped, and its beats go to the rescue
    /// backup (recoverable from Lost Sessions) rather than being dropped.
    ///
    /// The strap is asked whether it is recording rather than the app's own
    /// flag being trusted: after a relaunch, or a night the app never saw end,
    /// that flag is false while the strap is still writing. Starting on top of
    /// that is refused by the strap, so the night would be neither recorded nor
    /// rescued.
    ///
    /// Arming never runs while the session that wants it is ending or while
    /// another transfer is using the strap (`requireArmingAllowed`), so the
    /// morning stop cannot wake the arming loop into clearing and starting the
    /// strap during the morning download.
    func startFreshRecording(while stillWanted: () -> Bool = { true }) async throws {
        await endUnaskedDownload()
        try requireArmingAllowed(stillWanted)
        if await deviceIsRecording() { try await setAsideRunningRecording() }
        try await startRecording(while: stillWanted)
    }

    /// H10: the running exercise is stopped and downloaded to the rescue
    /// backup here, and goes on the download record so the start's own rescue
    /// skips it. Verity Sense: the recording is only stopped. Its start
    /// sequence's rescue reads every stored recording the app lacks, this one
    /// included; downloading it here as well filed the same night twice.
    private func setAsideRunningRecording() async throws {
        let transfer = beginTransfer()
        defer { endTransfer(transfer) }
        guard linkState.connectedDeviceType == .veritySense else {
            let stale = try await fetchRecording(recordedSince: nil, budget: .attended, transfer: transfer)
            guard stale.points.isEmpty || device.rescueToBackup(stale) else {
                debugLogExternal("Couldn't save the recording the strap was running. Its new recording was not started, which would have deleted it.", cause: .strap)
                throw PolarManager.PolarError.strapHoldsUndownloadedRecording
            }
            return
        }
        guard let api = strapAPI, let deviceId = linkState.connectedDeviceId else { throw PolarManager.PolarError.notConnected }
        let listedBefore = await verityListedKeys(api: api, deviceId: deviceId)
        try await stopWithinBudget(api: api, deviceId: deviceId)
        // The sensor lists a recording only once it is complete.
        await awaitVerityListing(api: api, deviceId: deviceId, before: listedBefore, transfer: transfer)
    }

    /// Ends the download of held recordings nobody asked for and waits for it
    /// to let the strap go: a night's arming and the user's Discard come
    /// first. What it saved stays saved; the rest stays on the strap for the
    /// next time the strap is free.
    func endUnaskedDownload() async {
        guard let download = device.unaskedDownload else { return }
        debugLog("[PolarManager] Ending the unasked download of the strap's recordings: the strap is needed")
        download.cancel()
        await download.value
    }

    /// Throws `CancellationError` when the session no longer wants the strap
    /// armed or the task was cancelled. While a transfer is using the strap
    /// it throws `strapBusyWithTransfer`, which the arming's readiness wait
    /// (`StrapLinkControl.whenFeatureUsable`) waits out and tries again: a
    /// transfer can hold the strap for minutes, and a workout's arming taken
    /// as ended by it would never arm.
    func requireArmingAllowed(_ stillWanted: () -> Bool) throws {
        guard stillWanted(), !Task.isCancelled else {
            debugLog("[PolarManager] Arming withdrawn: the session is ending")
            throw CancellationError()
        }
        guard device.transfersInFlight == 0 else {
            debugLog("[PolarManager] Arming waits: a transfer is using the strap")
            throw PolarManager.PolarError.strapBusyWithTransfer
        }
    }

    /// What the strap says it is doing, falling back to what the app last knew
    /// when the strap cannot be asked.
    private func deviceIsRecording() async -> Bool {
        do {
            return try await checkRecordingStatus()
        } catch {
            debugLog("[PolarManager] Couldn't read the strap's recording status before arming: \(error)")
            return device.isRecordingOnDevice
        }
    }

    #if canImport(PolarBleSdk)
        /// The order is `StrapStartSequence`'s, so "rescue before clear" is
        /// asserted by tests rather than held in place by this reading top to
        /// bottom.
        private func startVeritySenseRecording(while stillWanted: () -> Bool) async throws {
            try link.requireUsable(.offlineRecording)
            device.recordingState = .starting
            try await settlingAbortedStart { try await runVeritySenseStartSteps(while: stillWanted) }
        }

        private func runVeritySenseStartSteps(while stillWanted: () -> Bool) async throws {
            var rescued = true
            for step in StrapStartSequence.steps(for: .veritySense) {
                try requireArmingAllowed(stillWanted)
                switch step {
                case .rescueExisting: rescued = await rescueUnrecoveredOfflineRecordings()
                case .clearExisting where rescued: await clearSavedOfflinePpiRecordings()
                // A night that did not download stays on the strap: deleting
                // it here lost it for good. The new recording starts beside it.
                case .clearExisting: break
                case .beginRecording:
                    await noteListingBeforeStart()
                    try await startOfflinePpiRecording()
                }
            }
        }

        /// A start that throws part-way (the session ended, a transfer took
        /// the strap, the strap was not ready) leaves nothing starting, so the
        /// app returns to `.idle`; left at `.starting`, every later start would be
        /// refused as already recording and the Record screen would stay disabled.
        private func settlingAbortedStart(_ start: () async throws -> Void) async throws {
            do {
                try await start()
            } catch {
                if device.recordingState == .starting { device.recordingState = .idle }
                throw error
            }
        }

        /// A clear that fails is logged and stepped over: the start may still
        /// succeed, and refusing to record because a stale file could not be
        /// deleted is worse than trying.
        private func clearExistingTolerantly(label: String) async {
            debugLog("[PolarManager] Clearing any existing \(label) on \(deviceLabel) before start...")
            do {
                try await clearAnyExistingExercises()
            } catch {
                debugLog("[PolarManager] Warning: Could not clear existing \(label): \(error)")
            }
        }

        /// Rescue any existing offline recordings BEFORE clearing.
        /// Previous data may not have been downloaded yet (e.g. app crashed, user
        /// kicked off a standalone session on the device). Download → backup → clear.
        /// Only recordings the app does not already hold at the bytes the
        /// sensor lists are read (`fetchUnsavedOfflinePpiRecordings`): the
        /// sensor keeps a recording after its download, and reading it again
        /// filed last night as a new rescue backup on every arming.
        /// True when the strap holds nothing that still needs downloading, so
        /// it is safe to clear.
        private func rescueUnrecoveredOfflineRecordings() async -> Bool {
            do {
                let existing = try await fetchUnsavedOfflinePpiRecordings()
                guard !existing.points.isEmpty else { return true }
                debugLog("[PolarManager] Found \(existing.points.count) unrecovered PPI points on \(deviceLabel) — rescuing before clear")
                guard device.rescueToBackup(existing) else {
                    debugLog("[PolarManager] Warning: the rescue backup failed — leaving the recordings on the strap")
                    return false
                }
                return true
            } catch PolarManager.PolarError.noRecordingFound {
                // swallow-ok: "no existing data on the strap" is the ordinary case, not a
                // failure — there is nothing to rescue and nothing to report.
                return true
            } catch {
                debugLog("[PolarManager] Warning: Could not rescue existing recordings — leaving them on the strap: \(error)")
                return false
            }
        }

        /// Rescue, clear, begin (`StrapStartSequence`). The clear deletes
        /// every stored exercise, so each one the app does not already hold is
        /// downloaded to the rescue backup first; one that cannot be stops
        /// the start rather than be deleted.
        private func startH10Recording(while stillWanted: () -> Bool) async throws {
            try link.requireUsable(.h10Recording)
            try await settlingAbortedStart {
                for step in StrapStartSequence.steps(for: .h10) {
                    try requireArmingAllowed(stillWanted)
                    try await runH10StartStep(step)
                }
            }
        }

        private func runH10StartStep(_ step: StrapStartSequence.Step) async throws {
            switch step {
            case .rescueExisting: try await rescueUndownloadedH10Recordings()
            case .clearExisting:
                device.recordingState = .starting
                await clearExistingTolerantly(label: "exercises")
            case .beginRecording: try await beginH10RecordingSurfacingFailure()
            }
        }

        /// Downloads every stored exercise the app does not hold, each to the
        /// rescue backup. Throws `strapHoldsUndownloadedRecording` when one
        /// cannot be downloaded or saved. One the strap will not hand over
        /// (`strapWillNotHandOver`) is the exception: no attempt reads it, so
        /// the night's own recording starts over it instead of waiting on it.
        private func rescueUndownloadedH10Recordings() async throws {
            guard let api = strapAPI, let deviceId = linkState.connectedDeviceId else { throw PolarManager.PolarError.notConnected }
            let transfer = beginTransfer()
            defer { endTransfer(transfer) }
            for entryId in try await unsavedExerciseIds(api: api, deviceId: deviceId) {
                debugLog("[PolarManager] Stored exercise \(entryId) was never downloaded — rescuing it before the clear")
                guard let rescued = try await rescueFetch(entryId, transfer: transfer) else { continue }
                guard device.rescueToBackup(rescued) else {
                    debugLogExternal("Couldn't save a recording the strap holds. It stays on the strap, and no new recording starts over it.", cause: .strap)
                    throw PolarManager.PolarError.strapHoldsUndownloadedRecording
                }
            }
        }

        /// The download of one stored exercise before the clear; nil when the
        /// strap will not hand it over, which is noted so the unasked download
        /// stops asking for it too. `transfer` is the rescue's, begun once for
        /// every recording it takes, so a Cancel during one ends the rest.
        private func rescueFetch(_ entryId: String, transfer: StrapTransfer) async throws -> StrapRecording? {
            do {
                return try await fetchRecording(exerciseId: entryId, budget: .attended, transfer: transfer)
            } catch where Self.strapWillNotHandOver(error) {
                device.refusedExerciseIds.insert(entryId)
                debugLogExternal("The strap would not hand over its stored recording \(entryId) — \(error). No attempt can read it, so the new recording starts over it.", cause: .strap)
                return nil
            } catch {
                debugLogExternal("Couldn't download a recording the strap holds — \(error). It stays on the strap, and no new recording starts over it.", cause: .strap)
                throw PolarManager.PolarError.strapHoldsUndownloadedRecording
            }
        }

        /// Takes off an H10, unasked, each stored recording this app filed
        /// that it does not hold and that began during a night the user kept
        /// (`belongsToKeptNight`), each to the rescue backup, which the
        /// rescue merge then adds to that night. Nothing is stopped, cleared
        /// or started: a strap that is recording is left alone (that may be
        /// another app's recording, and stopping it is the user's choice on
        /// the Recover card), and a recording with no date of this app's, or
        /// one whose night was discarded, stays for the Recover card. Run
        /// while the strap is connected and no session uses it, the moment a
        /// download is quick. Counts as a transfer from the first question to
        /// the last download, so no arming starts and nothing clears the
        /// strap in between. Returns how many were saved; throws
        /// `strapHoldsUndownloadedRecording` when one cannot be.
        @discardableResult
        func rescueHeldRecordings(belongsToKeptNight: (Date) -> Bool) async throws -> Int {
            guard linkState.connectedDeviceType == .h10, let api = strapAPI,
                  let deviceId = linkState.connectedDeviceId else { return 0 }
            try link.requireUsable(.h10Recording)
            device.transfersInFlight += 1
            defer { device.transfersInFlight -= 1 }
            guard await !deviceIsRecording() else { return 0 }
            let transfer = beginTransfer()
            defer { endTransfer(transfer) }
            var saved = 0
            for entryId in try await heldNightExerciseIds(api: api, deviceId: deviceId, belongsToKeptNight: belongsToKeptNight) {
                guard let rescued = try await heldFetch(entryId, transfer: transfer) else { continue }
                guard device.rescueToBackup(rescued) else { throw PolarManager.PolarError.strapHoldsUndownloadedRecording }
                saved += 1
            }
            // Each download set the stored date to its own start; the strap
            // is asked again so it names the newest it holds.
            await checkForStoredExercises()
            return saved
        }

        /// One held recording's download; nil, noted and left on the strap
        /// when the strap will not hand it over, so the next ones still come.
        /// `transfer` is begun once for every held recording, so a Cancel
        /// during one ends the rest.
        private func heldFetch(_ entryId: String, transfer: StrapTransfer) async throws -> StrapRecording? {
            do {
                return try await fetchRecording(exerciseId: entryId, budget: .attended, transfer: transfer)
            } catch where Self.strapWillNotHandOver(error) {
                device.refusedExerciseIds.insert(entryId)
                debugLogExternal("The strap would not hand over its stored recording \(entryId) — \(error). It is not asked for again this run.", cause: .strap)
                return nil
            }
        }

        /// Stored exercises this app filed (dated by their id), not yet held,
        /// that began during a night the user kept, and that the strap has not
        /// refused this run.
        private func heldNightExerciseIds(
            api: any StrapRadio, deviceId: String, belongsToKeptNight: (Date) -> Bool
        ) async throws -> [String] {
            try await listStoredExercises(api: api, deviceId: deviceId).compactMap { entry in
                guard !device.refusedExerciseIds.contains(entry.entryId),
                      let start = StrapExerciseDecoder.recordingStart(fromExerciseId: entry.entryId),
                      !device.isRecordingSaved(startedAt: start), belongsToKeptNight(start) else { return nil }
                return entry.entryId
            }
        }

        /// Stored exercises the app does not hold. One this app did not file
        /// cannot be dated or looked up, so it counts as not held.
        private func unsavedExerciseIds(api: any StrapRadio, deviceId: String) async throws -> [String] {
            try await listStoredExercises(api: api, deviceId: deviceId).compactMap { entry in
                let start = StrapExerciseDecoder.recordingStart(fromExerciseId: entry.entryId)
                return start.map { device.isRecordingSaved(startedAt: $0) } == true ? nil : entry.entryId
            }
        }

        private func beginH10RecordingSurfacingFailure() async throws {
            do {
                try await beginH10ExerciseRecording()
            } catch {
                throw surfaceStartFailure(error)
            }
        }

        private func beginH10ExerciseRecording() async throws {
            guard let api = strapAPI, let deviceId = linkState.connectedDeviceId else { throw PolarManager.PolarError.notConnected }
            let exerciseId = StrapExerciseDecoder.exerciseId()
            debugLog("[PolarManager] Starting \(deviceLabel) internal recording with exerciseId: \(exerciseId)")
            try await api.startRecording(deviceId, exerciseId: exerciseId, interval: .interval_1s, sampleType: .rr)
            device.recordingState = .recording
            device.isRecordingOnDevice = true
            debugLog("[PolarManager] Started \(deviceLabel) internal RR recording successfully")
        }

        /// Humanise raw Polar SDK errors before they surface to the user via
        /// `linkState.lastError`. Without this the alert shows e.g. "Recording failed:
        /// PolarBleSdk.PolarErrors error 3." A refusal for
        /// a low battery becomes `strapBatteryTooLow`, which callers act on.
        /// Both straps' start failures come through here.
        func surfaceStartFailure(_ error: Error) -> Error {
            debugLog("[PolarManager] ERROR starting recording: \(error)", level: .error)
            device.recordingState = .idle
            guard Self.isBatteryTooLow(error) else {
                linkState.lastError = PolarManager.PolarError.recordingFailed(PolarErrorMessages.humanizeStartFailure(error))
                return error
            }
            let refusal = PolarManager.PolarError.strapBatteryTooLow(percent: linkState.batteryLevel)
            linkState.lastError = refusal
            return refusal
        }

        /// Polar PFTP `BATTERY_TOO_LOW` (209 in the SDK's `pftp_error.proto`):
        /// the strap will not record to its own memory on this battery.
        nonisolated static func isBatteryTooLow(_ error: Error) -> Bool {
            guard case let BlePsFtpException.responseError(errorCode: code) = error else { return false }
            return Protocol_PbPFtpError(rawValue: code) == .batteryTooLow
        }

        private var deviceLabel: String {
            linkState.connectedDeviceType?.displayName ?? "device"
        }
    #endif

    /// Clear any existing exercises/recordings from the connected device. H10:
    /// removes stored exercises before a start (prevents error 106). Verity
    /// Sense: removes every offline PPI recording, which only the
    /// user-initiated "discard" asks for; a Verity start clears only what it
    /// saved (`clearSavedOfflinePpiRecordings`).
    func clearAnyExistingExercises() async throws {
        #if canImport(PolarBleSdk)
            guard linkState.connectedDeviceId != nil else { return }
            if linkState.connectedDeviceType == .veritySense {
                try await clearOfflinePpiRecordings()
            } else {
                try await clearStoredExercises()
            }
        #endif
    }

    #if canImport(PolarBleSdk)
        /// Verity Sense: clear offline PPI recordings. Throws when the sensor
        /// cannot be asked (not connected, offline-recording feature not
        /// ready), so Discard never reports a clear that did not happen.
        private func clearOfflinePpiRecordings() async throws {
            guard let api = strapAPI, let deviceId = linkState.connectedDeviceId else { throw PolarManager.PolarError.notConnected }
            try link.requireUsable(.offlineRecording)
            let removed = try await Self.removeOfflinePpiRecordings(api: api, deviceId: deviceId)
            guard removed > 0 else {
                debugLog("[PolarManager] No offline PPI recordings to clear on Verity Sense")
                return
            }
            debugLog("[PolarManager] Cleared \(removed) offline PPI recording(s) from Verity Sense")
        }

        /// H10: clear stored exercises (prevents error 106 operationNotPermitted).
        private func clearStoredExercises() async throws {
            guard let api = strapAPI, let deviceId = linkState.connectedDeviceId else { return }
            let entries = try await listStoredExercises(api: api, deviceId: deviceId)
            guard !entries.isEmpty else {
                debugLog("[PolarManager] No existing exercises to clear on H10")
                return
            }
            debugLog("[PolarManager] Found \(entries.count) existing exercise(s), removing...")
            for entry in entries {
                debugLog("[PolarManager] Removing exercise: \(entry.path)")
                try await api.removeExercise(deviceId, entry: entry)
            }
            debugLog("[PolarManager] Cleared \(entries.count) exercise(s) from H10")
        }

        /// Every offline PPI recording currently stored on a Verity Sense.
        ///
        /// Polar 8.2.0 returns an `AsyncThrowingStream`, so this collects the
        /// sequence directly. Not an Rx subscription wrapped in a
        /// `CheckedContinuation`: that shape has a failure mode this one cannot
        /// have — a stream that neither completes nor errors leaks the
        /// continuation and hangs the caller forever.
        ///
        /// Runs off the main actor so the SDK's entry values (not `Sendable`)
        /// stay in one region from listing to removal.
        nonisolated static func listPpiEntries(api: any StrapRadio, deviceId: String) async throws -> [PolarOfflineRecordingEntry] {
            try await listPpiRecordings(api: api, deviceId: deviceId).entries
        }

        /// `listPpiEntries`, with each recording's listed bytes summed over its
        /// sub-files (`StrapOfflineRecordingEntries.listedBytes`).
        nonisolated static func listPpiRecordings(api: any StrapRadio, deviceId: String) async throws -> VerityListing {
            var entries: [PolarOfflineRecordingEntry] = []
            for try await entry in api.listOfflineRecordings(deviceId) where entry.type == .ppi {
                entries.append(entry)
            }
            return VerityListing(
                entries: StrapOfflineRecordingEntries.onePerRecording(entries, path: \.path),
                bytes: StrapOfflineRecordingEntries.listedBytes(entries, path: \.path, size: \.size)
            )
        }

        /// `listPpiRecordings` as values that cross isolation.
        nonisolated static func listPpiSummary(api: any StrapRadio, deviceId: String) async throws -> VerityListingSummary {
            let listing = try await listPpiRecordings(api: api, deviceId: deviceId)
            let starts = listing.entries.map { (StrapOfflineRecordingEntries.recordingKey(forPath: $0.path), $0.date) }
            return VerityListingSummary(bytes: listing.bytes, starts: Dictionary(starts) { first, _ in first })
        }

        /// Before a new recording: removes each recording the saved record
        /// says the app wrote to disk with every beat its parse gave, while
        /// the sensor lists it at the same bytes
        /// (`VeritySavedRecording.mayClear`), and only once the sensor says it
        /// is not recording (`StrapRecordingPolicy.verityMayClear`). Every
        /// other recording, and everything when the sensor cannot be asked,
        /// stays. Never throws: a recording left on the sensor never stops
        /// the start.
        private func clearSavedOfflinePpiRecordings() async {
            guard let api = strapAPI, let deviceId = linkState.connectedDeviceId else { return }
            guard await Self.verityMayClear(api: api, deviceId: deviceId) else { return }
            let saved = device.verityLedger.saved(deviceId: deviceId)
            let removed = await Self.removeSavedPpiRecordings(api: api, deviceId: deviceId, saved: saved)
            for key in removed {
                device.verityLedger.forget(deviceId: deviceId, key: key)
            }
        }

        /// Lists, checks and removes in one region, so the SDK's entries (not
        /// `Sendable`) never leave it. Returns the keys removed; a failure
        /// stops the clear and leaves the rest on the sensor.
        nonisolated static func removeSavedPpiRecordings(
            api: any StrapRadio, deviceId: String, saved: [String: VeritySavedRecording]
        ) async -> [String] {
            var removed: [String] = []
            do {
                let listing = try await listPpiRecordings(api: api, deviceId: deviceId)
                try await removeEachSaved(listing, saved: saved, api: api, deviceId: deviceId) { removed.append($0) }
            } catch {
                debugLog("[PolarManager] Verity Sense clear stopped, the rest stays on the sensor: \(error)", level: .warning)
            }
            return removed
        }

        /// `removeIfSaved` for every recording listed, reporting each key removed.
        nonisolated private static func removeEachSaved(
            _ listing: VerityListing, saved: [String: VeritySavedRecording], api: any StrapRadio, deviceId: String,
            removed: (String) -> Void
        ) async throws {
            for entry in listing.entries {
                if let key = try await removeIfSaved(entry, listing: listing, saved: saved, api: api, deviceId: deviceId) { removed(key) }
            }
        }

        /// Removes `entry` when the saved record allows it and returns its
        /// key; logs it kept and returns nil otherwise.
        nonisolated private static func removeIfSaved(
            _ entry: PolarOfflineRecordingEntry, listing: VerityListing, saved: [String: VeritySavedRecording],
            api: any StrapRadio, deviceId: String
        ) async throws -> String? {
            let key = StrapOfflineRecordingEntries.recordingKey(forPath: entry.path)
            let listed = listing.bytes[key] ?? 0
            guard let record = saved[key], record.mayClear(listed: listed) else {
                debugLog("[PolarManager] Kept on the Verity Sense: \(key) (\(listed) bytes) has no saved copy holding every parsed beat")
                return nil
            }
            try await api.removeOfflineRecord(deviceId, entry: entry)
            debugLog("[PolarManager] Cleared from the Verity Sense: \(key) (\(record.savedBeats) beats from \(record.parsedSamples) samples on disk)")
            return key
        }

        /// Whether the sensor says its PPI recording is stopped: the status
        /// read must answer, and `.ppi` must not read as running.
        nonisolated private static func verityMayClear(api: any StrapRadio, deviceId: String) async -> Bool {
            let answer: StrapRecordingPolicy.VerityRecordingAnswer
            do {
                answer = try await StrapRecordingPolicy.verityRecordingAnswer(ppiRunning: api.getOfflineRecordingStatus(deviceId)[.ppi])
            } catch {
                debugLog("[PolarManager] Verity Sense recording status could not be read — \(error)", level: .warning)
                answer = .unanswered
            }
            let mayClear = StrapRecordingPolicy.verityMayClear(answer)
            if !mayClear { debugLog("[PolarManager] Verity Sense not cleared: its recording status is \(answer)", level: .warning) }
            return mayClear
        }

        /// The keys the sensor lists just before its recording begins, kept
        /// so tonight's read leaves those recordings out
        /// (`VerityRecordingLedger.armingListing`). A listing that fails
        /// keeps none and never stops the start.
        private func noteListingBeforeStart() async {
            guard let api = strapAPI, let deviceId = linkState.connectedDeviceId else { return }
            do {
                let keys = try await Self.listPpiSummary(api: api, deviceId: deviceId).bytes.keys
                device.verityLedger.storeArmingListing(deviceId: deviceId, keys: Set(keys))
            } catch {
                debugLog("[PolarManager] Verity Sense listing before the start failed; tonight's read takes every recording since the start: \(error)")
                device.verityLedger.storeArmingListing(deviceId: deviceId, keys: nil)
            }
        }

        /// Lists and removes every offline PPI recording; returns the count removed.
        nonisolated static func removeOfflinePpiRecordings(api: any StrapRadio, deviceId: String) async throws -> Int {
            let entries = try await listPpiEntries(api: api, deviceId: deviceId)
            for entry in entries {
                debugLog("[PolarManager] Removing offline PPI recording: \(entry.date)")
                try await api.removeOfflineRecord(deviceId, entry: entry)
            }
            return entries.count
        }

        /// Every exercise currently stored on an H10.
        func listStoredExercises(api: any StrapRadio, deviceId: String) async throws -> [PolarExerciseEntry] {
            var entries: [PolarExerciseEntry] = []
            for try await entry in api.listExercises(deviceId) {
                entries.append(entry)
            }
            return entries
        }
    #endif

    /// Check if the connected device has an active recording.
    /// H10: uses requestRecordingStatus. Verity Sense: uses getOfflineRecordingStatus.
    /// Called only after the relevant BLE feature is ready (no polling needed).
    /// - Parameter deviceId: Optional device ID to use. If nil, uses linkState.connectedDeviceId.
    func checkRecordingStatus(deviceId: String? = nil) async throws -> Bool {
        #if canImport(PolarBleSdk)
            guard let api = strapAPI, let deviceId = deviceId ?? linkState.connectedDeviceId else {
                throw PolarManager.PolarError.notConnected
            }
            if linkState.connectedDeviceType == .veritySense {
                return try await veritySenseRecordingStatus(api: api, deviceId: deviceId)
            }
            let status = try await h10RecordingStatus(api: api, deviceId: deviceId)
            applyStatus(ongoing: status.ongoing)
            debugLog("[PolarManager] H10 recording status: ongoing=\(status.ongoing)")
            return status.ongoing
        #else
            throw PolarManager.PolarError.sdkNotAvailable
        #endif
    }

    #if canImport(PolarBleSdk)
        func veritySenseRecordingStatus(api: any StrapRadio, deviceId: String) async throws -> Bool {
            try link.requireUsable(.offlineRecording)
            // 8.2.0 returns the dictionary directly; the Rx `Single` and its
            // continuation wrapper are gone.
            let status: [PolarDeviceDataType: Bool] = try await api.getOfflineRecordingStatus(deviceId)
            let ppiRecording = status[.ppi] ?? false
            applyStatus(ongoing: ppiRecording)
            debugLog("[PolarManager] Verity Sense offline recording status: PPI=\(ppiRecording)")
            return ppiRecording
        }
    #endif

    /// What the strap said about its own recording, applied to the app's
    /// state through `StrapRecordingPolicy.statusOutcome`.
    func applyStatus(ongoing: Bool) {
        let outcome = StrapRecordingPolicy.statusOutcome(ongoing: ongoing, current: device.recordingState)
        device.isRecordingOnDevice = outcome.isRecordingOnDevice
        if let state = outcome.recordingState { device.recordingState = state }
    }

    /// Check if H10 has stored exercise data that can be recovered.
    /// Called only after the relevant BLE feature is ready (no polling needed).
    /// - Parameter deviceId: Optional device ID to use. If nil, uses linkState.connectedDeviceId.
    func checkForStoredExercises(deviceId: String? = nil) async {
        #if canImport(PolarBleSdk)
            guard let api = strapAPI, let deviceId = deviceId ?? linkState.connectedDeviceId else {
                debugLog("[PolarManager] checkForStoredExercises: No device ID available")
                return
            }
            if linkState.connectedDeviceType == .veritySense {
                await checkStoredOfflineRecordings(api: api, deviceId: deviceId)
            } else {
                await checkStoredH10Exercises(api: api, deviceId: deviceId)
            }
        #endif
    }

    #if canImport(PolarBleSdk)
        private func checkStoredOfflineRecordings(api: any StrapRadio, deviceId: String) async {
            guard link.isUsable(.offlineRecording) else {
                debugLog("[PolarManager] Offline recording feature not ready — cannot check for stored recordings")
                return
            }
            do {
                let ppiRecordings = try await Self.listPpiEntries(api: api, deviceId: deviceId)
                let recordingDate = ppiRecordings.map(\.date).min()
                debugLog("[PolarManager] Found \(ppiRecordings.count) offline PPI recording(s) on Verity Sense, date: \(recordingDate?.description ?? "none")")
                device.hasStoredExercise = !ppiRecordings.isEmpty
                device.storedExerciseDate = recordingDate
            } catch {
                // An error says nothing about what the sensor holds, so the
                // last answer stands; reading it as "empty" hid the Recover card.
                debugLog("[PolarManager] Error checking Verity Sense offline recordings — keeping the last known state: \(error)")
            }
        }

        private func checkStoredH10Exercises(api: any StrapRadio, deviceId: String) async {
            do {
                let entries = try await listStoredExercises(api: api, deviceId: deviceId)
                // The SDK dates an H10 entry when it is listed; the start time
                // lives in the id this app filed it under.
                let newest = StrapExerciseDecoder.newestRecording(entries, exerciseId: \.entryId, notBefore: nil)
                let exerciseDate = newest.flatMap { StrapExerciseDecoder.recordingStart(fromExerciseId: $0.entryId) }
                debugLog("[PolarManager] Found \(entries.count) stored exercise(s) on H10, started: \(exerciseDate?.description ?? "unknown")")
                device.hasStoredExercise = !entries.isEmpty
                device.storedExerciseDate = exerciseDate
            } catch {
                // An error says nothing about what the strap holds, so the
                // last answer stands; reading it as "empty" hid the Recover card.
                debugLog("[PolarManager] Error checking for stored exercises — keeping the last known state: \(error)")
            }
        }
    #endif

    /// Stop an active offline PPI recording on the Verity Sense.
    /// Must be called before fetching data from an active recording —
    /// `listOfflineRecordings` only returns completed recordings.
    func stopOfflinePpiRecording() async throws {
        #if canImport(PolarBleSdk)
            guard let api = strapAPI, let deviceId = linkState.connectedDeviceId else {
                throw PolarManager.PolarError.notConnected
            }
            try link.requireUsable(.offlineRecording)
            debugLog("[PolarManager] Stopping active offline PPI recording on Verity Sense...")
            try await api.stopOfflineRecording(deviceId, feature: .ppi)
            device.isRecordingOnDevice = false
            device.recordingState = .idle
            debugLog("[PolarManager] Stopped offline PPI recording")
        #else
            throw PolarManager.PolarError.sdkNotAvailable
        #endif
    }

    func h10RecordingStatus(api: any StrapRadio, deviceId: String) async throws -> PolarRecordingStatus {
        try await api.requestRecordingStatus(deviceId)
    }

    /// Explicitly discard what the strap holds: a recording still running is
    /// stopped (nothing downloads it), then every stored one is removed.
    /// H10: stored exercises. Verity Sense: offline PPI recordings. The
    /// Record screen's "Discard & Start Fresh".
    func discardStoredExercises() async throws {
        // The unasked download gives way to the user's choice; any other
        // download still taking recordings off the strap would lose the ones
        // it has not saved yet.
        await endUnaskedDownload()
        guard device.transfersInFlight == 0 else { throw PolarManager.PolarError.strapBusyWithTransfer }
        #if canImport(PolarBleSdk)
            guard let api = strapAPI, let deviceId = linkState.connectedDeviceId else {
                throw PolarManager.PolarError.notConnected
            }
            try requireReadyToDiscard()
            let model = linkState.connectedDeviceType?.displayName ?? "device"
            debugLog("[PolarManager] User requested discard of stored data on \(model)...")
            try await stopBeforeDiscarding(api: api, deviceId: deviceId)
            try await clearAnyExistingExercises()
            device.hasStoredExercise = false
            device.storedExerciseDate = nil
        #else
            throw PolarManager.PolarError.sdkNotAvailable
        #endif
    }

    #if canImport(PolarBleSdk)
        /// A strap still setting up cannot be asked; Discard says so at once
        /// rather than waiting on commands it cannot answer yet.
        private func requireReadyToDiscard() throws {
            try link.requireUsable(linkState.connectedDeviceType == .veritySense ? .offlineRecording : .h10Recording)
        }
    #endif

    /// The strap is asked whether it is recording (`deviceIsRecording`): the
    /// app's own flag is false after a relaunch while the strap still records,
    /// and the clear then ran against a recording strap.
    private func stopBeforeDiscarding(api: any StrapRadio, deviceId: String) async throws {
        guard await deviceIsRecording() else { return }
        try await stopWithinBudget(api: api, deviceId: deviceId)
    }

    /// Bounded like every other stop, so a stale link cannot hang Discard or
    /// an arming.
    private func stopWithinBudget(api: any StrapRadio, deviceId: String) async throws {
        let seconds = StrapRecordingPolicy.TransferBudget.attended.stopSeconds
        try await Deadline.race(
            seconds: TimeInterval(seconds), timeout: PolarManager.PolarError.fetchFailed("strap stop timed out after \(seconds)s")
        ) {
            try await self.stopOnStrap(api: api, deviceId: deviceId)
        }
    }

    private func stopOnStrap(api: any StrapRadio, deviceId: String) async throws {
        if linkState.connectedDeviceType == .veritySense {
            try await stopOfflinePpiRecording()
        } else {
            _ = try await stopH10Recording(
                api: api, deviceId: deviceId, awaitFinalize: true, showsProgress: false, transfer: nil,
                streamHoldsIt: false
            )
        }
    }
}
