import Foundation
#if canImport(PolarBleSdk)
    import PolarBleSdk
#endif

// Verity Sense offline-PPI recording. The H10 and the Verity Sense
// have genuinely different offline models — the H10 records RR to internal
// memory while streaming, the Verity cannot do both — so the two paths share
// no logic.

extension StrapRecordingCoordinator {
    // MARK: - Verity Sense Offline PPI Recording (Backup for overnight)

    /// Start offline PPI recording on Verity Sense device memory
    /// Analogous to H10's startRecording() - survives BLE disconnects
    func startOfflinePpiRecording() async throws {
        #if canImport(PolarBleSdk)
            guard let api = strapAPI, let deviceId = linkState.connectedDeviceId, linkState.connectionState == .connected else {
                throw PolarManager.PolarError.notConnected
            }
            try link.requireUsable(.offlineRecording)
            try await armOfflinePpiRecording(api: api, deviceId: deviceId)
        #else
            throw PolarManager.PolarError.sdkNotAvailable
        #endif
    }

    #if canImport(PolarBleSdk)
        private func armOfflinePpiRecording(api: any StrapRadio, deviceId: String) async throws {
            device.recordingState = .starting
            do {
                try await api.startOfflineRecording(deviceId, feature: .ppi, settings: nil, secret: nil)
            } catch {
                // The same humanising and low-battery mapping as the H10 start.
                throw surfaceStartFailure(error)
            }
            device.recordingState = .recording
            device.isRecordingOnDevice = true
            debugLog("[PolarManager] Started Verity Sense offline PPI recording")
        }
    #endif

    /// Whether the connected strap says it records offline PPI, by its own
    /// feature list (`getAvailableOfflineRecordingDataTypes`), within one
    /// strap command's time (`StrapRecordingPolicy.strapCommandSeconds`). Nil
    /// when the strap could not be asked or did not answer, which says
    /// nothing either way.
    func offersOfflinePpi() async -> Bool? {
        #if canImport(PolarBleSdk)
            guard let api = strapAPI, let deviceId = linkState.connectedDeviceId else { return nil }
            return await runWithTimeout(seconds: TimeInterval(StrapRecordingPolicy.strapCommandSeconds)) {
                try await api.getAvailableOfflineRecordingDataTypes(deviceId).contains(.ppi)
            }
        #else
            return nil
        #endif
    }

    /// Read the Verity Sense's completed offline PPI recordings without
    /// stopping or deleting anything; the sensor keeps them until the next
    /// recording clears them. `requireEveryEntry` throws when any recording
    /// failed to download, instead of returning the ones that did.
    /// `recordedSince` limits the read to recordings that started at or after
    /// it; nil reads them all. `excludingKeys` leaves out the recordings with
    /// those keys (`StrapOfflineRecordingEntries.recordingKey`).
    func fetchOfflinePpiRecording(
        requireEveryEntry: Bool = false, recordedSince: Date? = nil, excludingKeys: Set<String> = []
    ) async throws -> StrapRecording {
        #if canImport(PolarBleSdk)
            guard let api = strapAPI, let deviceId = linkState.connectedDeviceId else { throw PolarManager.PolarError.notConnected }
            let read = try await Self.readAllOfflinePpi(api: api, deviceId: deviceId, since: recordedSince, excludingKeys: excludingKeys)
            return try Self.offlinePpiRecording(from: read, requireEveryEntry: requireEveryEntry)
        #else
            throw PolarManager.PolarError.sdkNotAvailable
        #endif
    }

    /// The rescue's read before a start clears the sensor: every stored
    /// recording the app does not hold on disk at the bytes the sensor lists
    /// (`VerityRecordingLedger.isOnDisk`), each of which must download. The
    /// sensor keeps a recording after its download, so reading them all
    /// re-filed an already-saved night on every arming. A recording the older
    /// record by start time calls saved, and this one has no entry for, is
    /// held (`noteSavedByStartTime`): not read, so it is not filed twice, and
    /// never cleared. Throws `noRecordingFound` when there is nothing to read.
    func fetchUnsavedOfflinePpiRecordings() async throws -> StrapRecording {
        #if canImport(PolarBleSdk)
            guard let api = strapAPI, let deviceId = linkState.connectedDeviceId else { throw PolarManager.PolarError.notConnected }
            let listing = try await Self.listPpiSummary(api: api, deviceId: deviceId)
            noteSavedByStartTime(listing, deviceId: deviceId)
            let onDisk = Set(listing.bytes.filter { device.verityLedger.isOnDisk(deviceId: deviceId, key: $0.key, listedBytes: $0.value) }.keys)
            let read = try await Self.readAllOfflinePpi(api: api, deviceId: deviceId, excludingKeys: onDisk)
            return try Self.offlinePpiRecording(from: read, requireEveryEntry: true)
        #else
            throw PolarManager.PolarError.sdkNotAvailable
        #endif
    }

    /// Holds the recordings the older record by start time calls saved and
    /// this record has no entry for: the archive has them, but which beats
    /// came from which recording key was never stored, so they stay on the
    /// sensor rather than being filed again or cleared.
    private func noteSavedByStartTime(_ listing: VerityListingSummary, deviceId: String) {
        let ledger = device.verityLedger
        let legacy = listing.starts.filter { key, start in
            let listed = listing.bytes[key] ?? 0
            return !ledger.isOnDisk(deviceId: deviceId, key: key, listedBytes: listed)
                && ledger.saved(deviceId: deviceId)[key] == nil && device.isRecordingSaved(startedAt: start)
        }
        guard !legacy.isEmpty else { return }
        debugLog("[PolarManager] \(legacy.count) Verity Sense recording(s) saved under the record by start time are kept on the sensor, not read again or cleared")
        for key in legacy.keys {
            ledger.markHeld(deviceId: deviceId, key: key, listedBytes: listing.bytes[key] ?? 0)
        }
    }

    /// What a read hands back. None listed throws `noRecordingFound`; a read
    /// with failures throws when every recording was required or none
    /// downloaded, and otherwise returns the ones that did with the shortfall
    /// logged as a warning, so it reaches Recent Problems rather than only
    /// the debug log.
    private static func offlinePpiRecording(from read: OfflinePpiRead, requireEveryEntry: Bool) throws -> StrapRecording {
        debugLog("[PolarManager] Found \(read.count) PPI recordings on device (\(read.failed) failed to download)")
        guard read.count > 0 else { throw PolarManager.PolarError.noRecordingFound }
        if read.failed > 0, requireEveryEntry || read.points.isEmpty {
            throw PolarManager.PolarError.fetchFailed("\(read.failed) of \(read.count) recordings did not download")
        }
        if read.failed > 0 {
            debugLog("[PolarManager] Verity Sense download is incomplete: \(read.failed) of \(read.count) recordings did not download", level: .warning)
        }
        debugLog("[PolarManager] Total offline PPI points after quality filtering: \(read.points.count)")
        return StrapRecording(points: read.points, startedAt: read.start, files: read.files)
    }

    #if canImport(PolarBleSdk)
        /// Lists the offline PPI recordings (those started at or after `since`
        /// when given, and none whose key is in `excludingKeys`) and reads each
        /// one (read-only — no stop, no delete), oldest first, all off the main
        /// actor so the SDK's entry values never cross isolation. A failure on
        /// a single entry is counted in `failed` and skipped, so one bad file
        /// can't lose the rest of the night; it is in no file record, so
        /// nothing clears it. `start` is when the earliest recording that
        /// downloaded began, so it never predates the first beat.
        nonisolated static func readAllOfflinePpi(
            api: any StrapRadio, deviceId: String, since: Date? = nil, excludingKeys: Set<String> = []
        ) async throws -> OfflinePpiRead {
            let listing = try await listPpiRecordings(api: api, deviceId: deviceId)
            let entries = listing.entries
                .filter { entry in since.map { entry.date >= $0 } ?? true }
                .filter { !excludingKeys.contains(StrapOfflineRecordingEntries.recordingKey(forPath: $0.path)) }
                .sorted { $0.date < $1.date }
            var read = OfflinePpiRead(count: entries.count, points: [], failed: 0, start: nil, files: [])
            for entry in entries {
                let entryRead = await readOfflinePpiEntry(api: api, deviceId: deviceId, entry: entry)
                read = adding(entryRead, of: entry, listing: listing, deviceId: deviceId, to: read)
            }
            return read
        }

        /// `read` with one entry's read added: its beats on the first
        /// recording's clock and its file, or one more failure.
        nonisolated private static func adding(
            _ entryRead: OfflinePpiEntryRead?, of entry: PolarOfflineRecordingEntry,
            listing: VerityListing, deviceId: String, to read: OfflinePpiRead
        ) -> OfflinePpiRead {
            var next = read
            guard let entryRead else {
                next.failed += 1
                return next
            }
            let firstStart = read.start ?? entry.date
            next.start = firstStart
            next.points += continuing(entryRead.points, startedAt: entry.date, after: read.points, firstStart: firstStart)
            let key = StrapOfflineRecordingEntries.recordingKey(forPath: entry.path)
            let file = StrapRecordingFile.read(
                deviceId: deviceId, key: key, listedBytes: listing.bytes[key],
                parsedSamples: entryRead.parsedSamples, beatCount: entryRead.points.count
            )
            logFileRead(file, key: key)
            if let file { next.files.append(file) }
            return next
        }

        nonisolated private static func logFileRead(_ file: StrapRecordingFile?, key: String) {
            guard let file else {
                return debugLog("[PolarManager] Verity recording \(key): the listing gave no size, so it stays on the sensor", level: .warning)
            }
            debugLog("[PolarManager] Verity recording \(key): \(file.listedBytes) listed bytes, \(file.parsedSamples) samples parsed, \(file.beatCount) beats kept")
        }

        /// Each recording's beats start at `t_ms` 0, its wall clock at its own
        /// start. Joined as they come, a second recording would send the
        /// timeline back to 0 mid-series and windowed analysis would read
        /// overlapping windows; joined end to end, it would sit the gap
        /// between the two recordings too early in the night. So each is
        /// placed on the first recording's clock by the real time between
        /// their starts (`continuedOffsetMs`).
        nonisolated private static func continuing(
            _ points: [RRPoint], startedAt entryStart: Date, after earlier: [RRPoint], firstStart: Date
        ) -> [RRPoint] {
            let offset = continuedOffsetMs(points, startedAt: entryStart, after: earlier, firstStart: firstStart)
            return offset == 0 ? points : points.map { $0.shifted(by: offset) }
        }
    #endif

    /// How far a later offline recording's beats move to sit on the first
    /// recording's clock: the time between the two starts, and never less
    /// than it takes to start after the earlier beats end on either clock
    /// (`t_ms` and `wallClockMs`), so neither runs back when the strap's
    /// stamp reads a start too early. Zero for the first recording.
    nonisolated static func continuedOffsetMs(
        _ points: [RRPoint], startedAt entryStart: Date, after earlier: [RRPoint], firstStart: Date
    ) -> Int64 {
        guard let last = earlier.last, let first = points.first else { return 0 }
        let sinceFirst = MillisecondOffset.between(entryStart, and: firstStart, fallback: 0)
        let afterEarlier = max(last.endMs - first.t_ms, last.exportTimeMs + Int64(last.rr_ms) - first.exportTimeMs)
        return max(sinceFirst, afterEarlier)
    }

    #if canImport(PolarBleSdk)
        nonisolated private static func readOfflinePpiEntry(
            api: any StrapRadio,
            deviceId: String,
            entry: PolarOfflineRecordingEntry
        ) async -> OfflinePpiEntryRead? {
            do {
                let data = try await fetchOfflineRecord(api: api, deviceId: deviceId, entry: entry)
                let points = convertOfflinePpiToRRPoints(data)
                debugLog("[PolarManager] Fetched offline PPI recording: \(points.count) quality-filtered points")
                return OfflinePpiEntryRead(points: points, parsedSamples: parsedSampleCount(data))
            } catch {
                debugLog("[PolarManager] Error fetching offline recording: \(error)")
                return nil
            }
        }

        /// The recording as the SDK parsed it. Its progress reports count
        /// transfer traffic, not the recording, so they are not read.
        nonisolated private static func fetchOfflineRecord(
            api: any StrapRadio,
            deviceId: String,
            entry: PolarOfflineRecordingEntry
        ) async throws -> PolarOfflineRecordingData {
            for try await result in api.getOfflineRecordWithProgress(deviceId, entry: entry, secret: nil) {
                if case let .complete(data) = result { return data }
            }
            throw PolarManager.PolarError.fetchFailed("the recording's read ended without the recording")
        }

        /// Samples in the SDK's parsed PPI recording; 0 for any other type.
        nonisolated static func parsedSampleCount(_ data: PolarOfflineRecordingData) -> Int {
            guard case let .ppiOfflineRecordingData(ppiData, _) = data else { return 0 }
            return ppiData.samples.count
        }
    #endif

    #if canImport(PolarBleSdk)
        /// Convert offline PPI recording data to RRPoints with quality filtering.
        ///
        /// Same quality gates as streaming. RR-interval bounds come from
        /// `HRVThresholds` so this filter doesn't drift out of agreement with
        /// `Verification.checkOutOfBounds`.
        nonisolated static func convertOfflinePpiToRRPoints(_ data: PolarOfflineRecordingData) -> [RRPoint] {
            // PolarOfflineRecordingData is an enum — extract PPI data from the correct case
            guard case let .ppiOfflineRecordingData(ppiData, _) = data else {
                debugLog("[PolarManager] Offline recording data is not PPI type")
                return []
            }
            // Map the SDK's samples onto the app's own boundary type, then let
            // the shared filter decide, rather than restating the
            // three quality gates here with a range read from a different
            // constant than the live stream uses.
            return StrapPPIFilter.rrPoints(from: ppiData.samples.map {
                StrapPPISample(
                    ppInMs: Int($0.ppInMs),
                    ppErrorEstimate: Int($0.ppErrorEstimate),
                    blockerBit: $0.blockerBit
                )
            })
        }

        /// The recording keys a Verity Sense lists now; none (logged) when the
        /// listing cannot be read, so every recording listed after a stop
        /// counts as new.
        func verityListedKeys(api: any StrapRadio, deviceId: String) async -> Set<String> {
            do {
                return Set(try await Self.listPpiSummary(api: api, deviceId: deviceId).bytes.keys)
            } catch {
                debugLog("[PolarManager] Verity Sense listing failed: \(error)")
                return []
            }
        }

        /// After a stop, waits for the sensor to list the recording it just
        /// closed: a key `before` did not have. Polls the listing
        /// (`StrapRecordingPolicy.verityListingPolls` times,
        /// `verityListingPollNanoseconds` apart) and returns early on a
        /// Cancel; a recording that never appears falls through to the read,
        /// which reports what it finds.
        func awaitVerityListing(api: any StrapRadio, deviceId: String, before: Set<String>, transfer: StrapTransfer?) async {
            let started = Date()
            for poll in 1 ... StrapRecordingPolicy.verityListingPolls {
                if transfer?.isCancelled == true || Task.isCancelled { return }
                if await !verityListedKeys(api: api, deviceId: deviceId).subtracting(before).isEmpty {
                    debugLog("[MorningTiming] Verity Sense listed the stopped recording after \(Int(Date().timeIntervalSince(started) * 1000))ms (\(poll) polls)")
                    return
                }
                await sleepQuietly(StrapRecordingPolicy.verityListingPollNanoseconds, context: "awaitVerityListing")
            }
            debugLog("[MorningTiming] Verity Sense: no new listed recording after the listing wait — reading what is listed")
        }
    #endif
}

/// The Verity Sense's offline recordings as read: how many were listed, the
/// beats of those that downloaded, how many failed, when the earliest one
/// that downloaded began, and the file of each that downloaded.
struct OfflinePpiRead: Sendable {
    let count: Int
    var points: [RRPoint]
    var failed: Int
    var start: Date?
    var files: [StrapRecordingFile]
}

/// One recording's read: its beats and the samples the SDK's parse gave.
struct OfflinePpiEntryRead: Sendable {
    let points: [RRPoint]
    let parsedSamples: Int
}

#if canImport(PolarBleSdk)
    /// The sensor's PPI recordings as listed: one entry per recording, and
    /// each recording's listed bytes by its key
    /// (`StrapOfflineRecordingEntries.listedBytes`).
    struct VerityListing {
        let entries: [PolarOfflineRecordingEntry]
        let bytes: [String: UInt]
    }
#endif

/// The sensor's PPI recordings as listed, in values that cross isolation:
/// each recording's listed bytes and start, by its key.
struct VerityListingSummary: Sendable {
    let bytes: [String: UInt]
    let starts: [String: Date]
}
