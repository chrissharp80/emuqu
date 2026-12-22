// Stopping a streamed night and scoring it: whether there is enough data, the
// Verity release, analysis and the morning status, the device-only fallback, and
// picking the best data source.

import Foundation
import UIKit

extension OvernightStreamingCoordinator {
    /// Minimum beats for one source to stand on its own as a usable night:
    /// the source selector's own bar.
    private static let minimumUsableBeats = DataSourceSelector.minimumValidBeats

    /// Whether the night has enough data to finalize.
    ///
    /// A resumed CHILD session is held to a lower bar deliberately: its beats
    /// are merged into the parent night rather than standing alone, so "some
    /// data" is enough. A standalone night needs a real sample from at least
    /// one source.
    static func hasSufficientOvernightData(
        streamingCount: Int,
        internalCount: Int,
        isResumedChild: Bool
    ) -> Bool {
        let hasValidStreaming = streamingCount >= minimumUsableBeats
        let hasValidInternal = internalCount >= minimumUsableBeats
        let hasAnyData = streamingCount > 0 || internalCount > 0
        return hasValidStreaming || hasValidInternal || (isResumedChild && hasAnyData)
    }

    /// Stop overnight streaming and produce the recovery score.
    ///
    /// The morning blocks on the strap download for one accurate score: a
    /// quick streaming score that later shifts under a background refinement
    /// is worse than one accurate score. HealthKit sleep is polled IN PARALLEL
    /// so the 1-2 min download time isn't wasted.
    /// An H10 the link dropped overnight is reconnected first, within a
    /// bounded window and not at all when it is still connected (see
    /// `fetchDeviceAndSleepConcurrently`). Insufficient-streaming nights take
    /// the blocking `fallbackToDeviceFetch`.
    ///
    /// The stop claims the night's ending before its first suspension and
    /// holds it until the night is on the review card or has failed, so a
    /// Stop tapped again, or one that lands while a pause or a discard is
    /// ending the night, returns nil and leaves the night to that one. The
    /// brief "complete" status and the baseline update that follow run
    /// without it (`releaseEndingOnceShown`).
    func stopOvernightStreaming() async -> HRVSession? {
        guard let claim = streamingLifecycle.claimOvernightEnding() else { return nil }
        defer { streamingLifecycle.releaseOvernightEnding(claim) }
        // From the tap on, not only once analysis starts: the strap stop,
        // reconnect and download come first, and without an assertion a
        // trip to the home screen suspends the app mid-download. On expiry
        // the work is suspended, not cut short; it resumes on return.
        let bgTask = BackgroundTaskAssertion.forRecordingStop(named: "OvernightStop")
        defer { bgTask.end() }
        await endDeviceRecordingArming()
        let (baseSession, streamingPoints, reconnectCount) = await stopStreamingInfrastructure()
        await backupStreamingData(streamingPoints, sessionId: baseSession.id, startDate: baseSession.startDate)
        let isVeritySense = morning.isVeritySenseDevice(baseSession)
        let finalSession = await scoreStoppedNight(
            baseSession: baseSession, streamingPoints: streamingPoints,
            reconnectCount: reconnectCount, isVeritySense: isVeritySense
        )
        disconnectVeritySenseAfterNight(isVeritySense: isVeritySense)
        return finalSession
    }

    /// The good-streaming morning, or the device-only fallback when the
    /// stream is too short.
    private func scoreStoppedNight(
        baseSession: HRVSession, streamingPoints: [RRPoint], reconnectCount: Int, isVeritySense: Bool
    ) async -> HRVSession? {
        guard Self.hasValidStreaming(streamingPoints, baseSession: baseSession) else {
            debugLog("[RRCollector] Insufficient streaming data (\(streamingPoints.count) beats) — attempting device fetch")
            return await fallbackToDeviceFetch(
                baseSession: baseSession, streamingPoints: streamingPoints,
                reconnectCount: reconnectCount, isVeritySense: isVeritySense
            )
        }
        return await downloadMergeAndScoreNight(
            baseSession: baseSession, streamingPoints: streamingPoints,
            reconnectCount: reconnectCount, isVeritySense: isVeritySense
        )
    }

    /// A resumed child only needs *some* new beats — its parent already holds the
    /// bulk of the night. A fresh night needs enough to analyse on its own.
    private static func hasValidStreaming(_ streamingPoints: [RRPoint], baseSession: HRVSession) -> Bool {
        let isResumedChild = baseSession.linkedSessionIds?.isEmpty == false
        return streamingPoints.count >= minimumUsableBeats || (isResumedChild && !streamingPoints.isEmpty)
    }

    /// A Verity Sense night is scored from the stream alone (the morning never
    /// downloads from it), so nothing is left to pull and the sensor is
    /// released once the night is scored, or has failed for too short a stream.
    /// A night started on it since the stop let go of the ending keeps it,
    /// and so does any other session buffering on it or a transfer using it
    /// (`StrapStreamSession.mayReleaseLink`).
    func disconnectVeritySenseAfterNight(isVeritySense: Bool) {
        guard isVeritySense, !streamingLifecycle.isOvernightStreaming,
              strapStream.mayReleaseLink(after: nil, recording: strapRecorder.device) else { return }
        debugLog("[RRCollector] Auto-disconnecting Verity Sense after overnight session")
        strapDiscovery.disconnect()
    }

    /// The good-streaming morning: pull the strap file (and sleep) concurrently,
    /// pick the winning source, then analyse and archive the night.
    private func downloadMergeAndScoreNight(
        baseSession: HRVSession,
        streamingPoints: [RRPoint],
        reconnectCount: Int,
        isVeritySense: Bool
    ) async -> HRVSession {
        let fetched = await fetchDeviceAndSleepConcurrently(
            baseSession: baseSession, streamingPoints: streamingPoints, isVeritySense: isVeritySense
        )
        let (finalPoints, dataSource, finalDeviceBeats) = selectBestDataSource(
            streamingPoints: streamingPoints, devicePoints: fetched.devicePoints, baseSession: baseSession
        )
        await keepDownloadedNight(fetched.devicePoints, chosen: finalPoints, usedDevice: finalDeviceBeats != nil, baseSession: baseSession)
        return await analyzeAndFinalizeOvernight(
            finalPoints: finalPoints, baseSession: baseSession,
            streamingBeats: streamingPoints.count, deviceBeats: finalDeviceBeats,
            dataSource: dataSource, reconnectCount: reconnectCount,
            prefetchedSleepData: fetched.sleep
        )
    }

    /// Stops timers, background services, and streaming; returns base session data.
    ///
    /// Do NOT stop any keep-alive here. Morning
    /// processing (sleep poll, device fetch, window selection,
    /// analysis) must survive
    /// iOS's ~30s background-task budget; stopping a keep-alive here would
    /// let the 30s+ of processing that follows exhaust the budget and get the
    /// night SIGKILL'd.
    ///
    /// No location stop either; overnight never
    /// starts a location session (App Store 2.5.4, see
    /// `startOvernightStreaming`).
    ///
    /// `streamingLifecycle.isStreamingMode` is cleared BEFORE stopping the strap stream.
    /// `StrapStreamSession.stopStreaming()` triggers Combine publishers that are
    /// delivered on the next main queue drain via `.receive(on: .main)`.
    /// If `streamingLifecycle.isStreamingMode` is still true when that sink fires, it
    /// re-sets `isStreaming = true`, causing LiveDataPanel to flash on
    /// for one frame and permanently corrupt the parent ScrollView layout.
    /// The morning stop and the pause's gather both stop through here.
    func stopStreamingInfrastructure() async -> (HRVSession, [RRPoint], Int) {
        streamingLifecycle.stopStreamingTimer()
        services.systemDiagnosticsManager.stopSamplingAfterRecording(for: .recordScreen)
        streamingLifecycle.isStreamingMode = false
        let baseSession = sessionState.currentSession ?? HRVSession()
        let reconnectCount = strapStream.streamingReconnectCount
        // Charge the strap's battery-usage counter with the recorded hours.
        // Captured BEFORE the publish helper zeroes the elapsed counter.
        let elapsedHoursForBattery = streamingLifecycle.streamingHoursForBattery
        let streamingPoints = strapStream.stopStreaming()
        await morning.publishGatherSavingState(streamingPoints: streamingPoints, elapsedHours: elapsedHoursForBattery)
        return (baseSession, streamingPoints, reconnectCount)
    }

    /// Backs up streaming data for crash safety. Runs off the main thread so
    /// the JSON encode + SHA256 + file write doesn't stall the UI for large
    /// sessions (overnight = ~1.5MB JSON). Dated by `startDate`, the start
    /// the points' `t_ms` count from.
    func backupStreamingData(_ points: [RRPoint], sessionId: UUID, startDate: Date) async {
        guard !points.isEmpty else { return }
        let backup = rawBackup
        let did = strapLinkControl.state.connectedDeviceId
        await Task.detached(priority: .utility) {
            do {
                try backup.backup(points: points, sessionId: sessionId, deviceId: did, captureDate: startDate)
                debugLog("[RRCollector] Streaming data backed up (\(points.count) beats)")
            } catch {
                debugLog("[RRCollector] Failed to backup streaming data: \(error)", level: .error)
            }
        }.value
    }

    // There is deliberately no background device refinement after the morning
    // score: a beat-count skip plus a silent return-on-fetch-failure with NO
    // reconnect would score a "both" night streaming-only and discard the strap
    // file, which the H10 "both" redundancy forbids. The single finalize path
    // is the blocking morning in `stopOvernightStreaming` (a score that shifts
    // under a background refinement is worse than one accurate score).

    /// Merges, analyzes, and finalizes overnight session data.
    ///
    /// Overnight holds no audio session (App
    /// Store 2.5.4). Do not stop audio here to guard against a SIGKILL
    /// (budget reclaimed mid-morning-pipeline): that is handled by the
    /// background-task assertion in MorningProcessingService, and a
    /// kill past that budget recovers via SessionRecoveryService.
    /// Stopping audio here would also kill a concurrently
    /// recording workout's coach audio.
    private func analyzeAndFinalizeOvernight(
        finalPoints: [RRPoint], baseSession: HRVSession,
        streamingBeats: Int, deviceBeats: Int?,
        dataSource: String, reconnectCount: Int,
        prefetchedSleepData: SleepData? = nil
    ) async -> HRVSession {
        let merged = mergeParentSessionData(data: OvernightDataResult(
            points: finalPoints, baseSession: baseSession, streamingBeats: streamingBeats,
            deviceBeats: deviceBeats, dataSource: dataSource, reconnectCount: reconnectCount
        ))
        let totalBeats = merged.points.count
        await MainActor.run { morningCoordination.morningStatus = .analyzing(beats: totalBeats, streamedBeats: streamingBeats, deviceBeats: deviceBeats, source: dataSource) }
        let finalSession = await morning.processOvernightData(
            points: merged.points, baseSession: merged.baseSession,
            dataSource: dataSource, reconnectCount: reconnectCount,
            streamingBeats: streamingBeats, deviceBeats: deviceBeats, sleepReadPolicy: .waitForWatchSync,
            prefetchedSleepData: prefetchedSleepData
        )
        clearPersistedStateIfSaved(finalSession)
        releaseEndingOnceShown()
        await settleMorningStatus(
            complete: .complete(beats: totalBeats, streamedBeats: streamingBeats, deviceBeats: deviceBeats, source: dataSource),
            finalSession: finalSession
        )
        debugLog("[RRCollector] Final score shown (recovery: \(String(format: "%.1f", (finalSession.recoveryScore ?? 0) * 10)), source: \(dataSource))")
        return finalSession
    }

    /// The recording marker goes once the night is saved: under its own id,
    /// or folded into a night the archive already held (`holdsNight`). A
    /// scored night whose pre-archive failed keeps it until Accept saves the
    /// night, so a crash on the review card still offers the night at launch.
    private func clearPersistedStateIfSaved(_ finalSession: HRVSession) {
        guard finalSession.state != .complete || archive.holdsNight(finalSession.id) else {
            debugLog("[RRCollector] Night \(finalSession.id.uuidString.prefix(8)) is not in the archive — keeping its recording marker until Accept", level: .warning)
            return
        }
        recordingStore.clear()
    }

    /// The stopped night is on the review card (or shown as failed): the
    /// stop's claim on the ending goes now rather than after the baseline
    /// update, so a night started meanwhile can be stopped.
    /// Only the stop reaches here, and it still holds the claim, so the claim
    /// held is its own; its own release on return is then a no-op.
    private func releaseEndingOnceShown() {
        guard let claim = streamingLifecycle.overnightEndingClaim else { return }
        streamingLifecycle.releaseOvernightEnding(claim)
    }

    /// Fold the night into the rolling baselines, then show the finished
    /// status, which clears itself after a beat
    /// (`MorningCoordination.showCompleteBriefly`); the stop returns without
    /// waiting on that display. The baseline is updated first, as every other
    /// baseline writer does it, so nothing reads it while the status shows
    /// without the night. A recording the archive folded into a night it
    /// already held goes in as that night (`SessionArchive.archivedId(of:)`):
    /// the recording's own reading, under an id the archive does not hold,
    /// would stand in the baseline for the merged night.
    private func settleMorningStatus(complete: RRCollector.MorningProcessingStatus, finalSession: HRVSession) async {
        baselineTracker.update(with: archive.night(holding: finalSession), sleepSchedule: settingsManager.settings.sleepSchedule)
        await MainActor.run { morningCoordination.showCompleteBriefly(complete) }
    }

    /// Fallback when streaming data is insufficient: wait for device internal recording.
    /// Used only when streaming fails to capture enough beats.
    ///
    /// Goes through the same `fetchNightFromStrap` gate as the normal
    /// morning, so a strap the link dropped overnight is reconnected first,
    /// and the user's capture choice still holds: a streaming-only night, a
    /// Verity Sense or a tapped Skip fails on its stream rather than pulling
    /// a file the user did not ask for. A strap file that does exist stays on
    /// the strap, recoverable from the Record screen.
    ///
    /// A night that fails here has been shown as failed, so its recording
    /// marker goes, as it does for a night the analysis failed
    /// (`clearPersistedStateIfSaved`): the next launch must not offer it again
    /// as interrupted. Its streamed beats stay in their backup.
    private func fallbackToDeviceFetch(
        baseSession: HRVSession,
        streamingPoints: [RRPoint],
        reconnectCount: Int,
        isVeritySense: Bool
    ) async -> HRVSession? {
        debugLog("[RRCollector] Fallback: fetching device internal recording...")
        guard let devicePoints = await fetchNightFromStrap(
            baseSession: baseSession, streamingPoints: streamingPoints, isVeritySense: isVeritySense
        ), devicePoints.count >= Self.minimumUsableBeats else {
            debugLog("[RRCollector] Fallback: no usable device recording — recording failed")
            let failed = await morning.failSession(from: baseSession)
            recordingStore.clear()
            return failed
        }
        // Device data is primary on this path (it holds a usable night); the
        // selector only decides whether streaming can fill gaps in it.
        let (points, source, _) = selectBestDataSource(
            streamingPoints: streamingPoints, devicePoints: devicePoints, baseSession: baseSession
        )
        await keepDownloadedNight(devicePoints, chosen: points, usedDevice: true, baseSession: baseSession)
        return await finalizeFallbackSession(data: OvernightDataResult(
            points: points, baseSession: baseSession,
            streamingBeats: streamingPoints.count, deviceBeats: devicePoints.count,
            dataSource: source, reconnectCount: reconnectCount
        ), reconnectCount: reconnectCount)
    }

    /// Merge into the parent session (resumed nights), analyse, archive, and walk
    /// `morningCoordination.morningStatus` through analyzing → complete → nil.
    private func finalizeFallbackSession(data: OvernightDataResult, reconnectCount: Int) async -> HRVSession? {
        let merged = mergeParentSessionData(data: data)
        let totalBeats = merged.points.count
        let dataSource = data.dataSource
        await MainActor.run {
            morningCoordination.morningStatus = .analyzing(beats: totalBeats, streamedBeats: data.streamingBeats, deviceBeats: data.deviceBeats, source: dataSource)
        }
        let finalSession = await morning.processOvernightData(
            points: merged.points, baseSession: merged.baseSession,
            dataSource: dataSource, reconnectCount: reconnectCount,
            streamingBeats: data.streamingBeats, deviceBeats: data.deviceBeats,
            sleepReadPolicy: .waitForWatchSync
        )
        clearPersistedStateIfSaved(finalSession)
        await MainActor.run { sessionState.currentSession = finalSession }
        releaseEndingOnceShown()
        await settleMorningStatus(
            complete: .complete(beats: totalBeats, streamedBeats: data.streamingBeats, deviceBeats: data.deviceBeats, source: dataSource),
            finalSession: finalSession
        )
        return finalSession
    }
}

// MARK: - File-scope helpers
//
// Each names no member of `OvernightStreamingCoordinator` and calls nothing on
// it, so none needs to be inside the type.

@MainActor
/// Selects the best data source from streaming and device points. A device
/// recording below the selector's bar is not a source; one at or above it
/// always yields a selection.
private func selectBestDataSource(
    streamingPoints: [RRPoint],
    devicePoints: [RRPoint]?,
    baseSession: HRVSession
) -> ([RRPoint], String, Int?) {
    guard let dp = devicePoints, dp.count >= DataSourceSelector.minimumValidBeats,
          let selection = DataSourceSelector.selectBestSource(
              streamingPoints: streamingPoints,
              internalPoints: dp,
              sessionId: baseSession.id,
              sessionStart: baseSession.startDate
          ) else {
        return (streamingPoints, DataSource.streaming.rawValue, nil)
    }
    debugLog("[RRCollector] Final data source: \(selection.source.rawValue), \(selection.points.count) beats (streaming: \(streamingPoints.count), device: \(dp.count))")
    return (selection.points, selection.source.rawValue, dp.count)
}
