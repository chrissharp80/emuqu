// Downloading the strap's own copy of the night: reading sleep beside it, the
// one fetch gate and its Skip, the transfer, and reporting a fetch that missed.

import Foundation
import UIKit

extension OvernightStreamingCoordinator {
    /// ALWAYS pull and merge the strap's internal recording on an H10 "both"
    /// night — no density-based skip. The strap file is REDUNDANCY and the
    /// source of truth, so a dropped connection can never lose a night;
    /// skipping the download when streaming looks nearly complete would trade
    /// that guarantee for a faster morning.
    /// `fetchNightFromStrap` decides whether this night downloads at all and
    /// reconnects a strap the link dropped overnight; its phases are
    /// hard-timeout-guarded, so an unresponsive strap still falls back to the
    /// streamed night.
    ///
    /// The sleep read is a fast path for sleep that already synced by wake,
    /// and runs concurrently with the download. Sleep that lands later
    /// reaches the night through the HealthKit sleep observer
    /// (`SessionReanalysisCoordinator.observeHealthKitSleep`), which rescores it.
    func fetchDeviceAndSleepConcurrently(
        baseSession: HRVSession,
        streamingPoints: [RRPoint],
        isVeritySense: Bool
    ) async -> (devicePoints: [RRPoint]?, sleep: SleepData?) {
        async let earlySleepData = readSleepDuringDeviceFetch(sessionStart: baseSession.startDate)
        let devicePoints = await fetchNightFromStrap(
            baseSession: baseSession, streamingPoints: streamingPoints, isVeritySense: isVeritySense
        )
        return (devicePoints, await earlySleepData)
    }

    /// The cache answers within a day either side of the recording, so when
    /// tonight's entry is missing it can hand back the previous night. The
    /// entry is used only when it overlaps this recording, the check every
    /// other cache reader makes; otherwise Health is read.
    private static func warmSleepCacheHit(sessionStart: Date) -> SleepData? {
        guard let cached = SleepDataCache.read(coveringRecordingStart: sessionStart),
              cached.nightSleepMinutes > 0,
              cached.plausiblyBelongsToRecording(start: sessionStart, end: Date())
        else { return nil }
        debugLog("[RRCollector] Morning sleep read: cache hit \(cached.nightSleepMinutes) min", level: .info)
        return cached
    }

    /// Last night's sleep, read once beside the device fetch: the cache the
    /// sleep observer warms as the Watch syncs, else one Health read. Nil when
    /// Health has no sleep yet, answers with none, or leaves the read
    /// unanswered (a locked store, a timeout); each is logged. Apple Watch
    /// sleep syncs on the system's own schedule, so sleep that lands later
    /// reaches the night through the sleep observer and the unlock re-read
    /// (`SessionReanalysisCoordinator.autoRefreshTodaysSleepIfImproved`).
    private func readSleepDuringDeviceFetch(sessionStart: Date) async -> SleepData? {
        if let cached = Self.warmSleepCacheHit(sessionStart: sessionStart) { return cached }
        do {
            let sleepData = try await sleepQueries.fetchSleepData(for: sessionStart, recordingEnd: Date())
            guard sleepData.nightSleepMinutes > 0 else {
                debugLog("[RRCollector] Morning sleep read: no sleep in Health yet")
                return nil
            }
            debugLog("[RRCollector] Morning sleep read: found \(sleepData.nightSleepMinutes) min", level: .info)
            return sleepData
        } catch {
            let answered = TrainingHealthQueries.answersAsNone(error)
            debugLog("[RRCollector] Morning sleep read \(answered ? "answered with none" : "unanswered"): \(error)", level: answered ? .info : .warning)
            return nil
        }
    }

    /// The strap's copy of the night, for the morning, its streaming-short
    /// fallback and a pause alike. H10 only (a Verity Sense night is scored
    /// from the stream), only when this night armed the strap, and never
    /// after the user tapped Skip — checked before the download and again
    /// after it, since Skip can land while it runs. A link that dropped
    /// overnight is brought back first (bounded; Skip ends the wait). Only a
    /// recording that started since the night began is taken, and its beats
    /// are placed on the night's clock.
    ///
    /// The Skip is this night's alone: it is cleared when the gate finishes
    /// and again when the next night starts. So is the night's arming
    /// (`overnightDeviceBackupActive`), which the gate reads and then clears.
    func fetchNightFromStrap(baseSession: HRVSession, streamingPoints: [RRPoint], isVeritySense: Bool) async -> [RRPoint]? {
        let transfer = beginNightTransfer()
        defer { endNightTransfer(transfer) }
        defer { closeNightGate() }
        guard nightFetchAllowed(isVeritySense: isVeritySense) else {
            await strapRecorder.stopDeviceRecordingIfNeeded(streamHoldsIt: false)
            return nil
        }
        morningCoordination.morningStatus = .fetchingDevice(streamingBeats: streamingPoints.count)
        let recording = await downloadNight(since: baseSession.startDate, streamingCount: streamingPoints.count, transfer: transfer)
        guard overnightRun.deviceFetchPolicy != .skipByUser else {
            await keepDownloadSkipped(recording, baseSession: baseSession)
            return nil
        }
        guard let recording else {
            reportDeviceFetchMiss(streamingPoints: streamingPoints)
            return nil
        }
        return recording.points(onClockOf: baseSession.startDate)
    }

    /// The morning download's transfer, kept on the night's state so the
    /// Skip ends it and no other flow's (`OvernightRunState.skipNightFetch`).
    private func beginNightTransfer() -> StrapTransfer {
        let transfer = strapRecorder.beginTransfer()
        overnightRun.nightFetchTransfer = transfer
        return transfer
    }

    private func endNightTransfer(_ transfer: StrapTransfer) {
        overnightRun.nightFetchTransfer = nil
        strapRecorder.endTransfer(transfer)
    }

    /// A Skip that lands as the download finishes still has the beats, and
    /// the download is already on record: they are kept, or the next arming
    /// would clear the strap's only copy. The night uses the stream.
    private func keepDownloadSkipped(_ recording: StrapRecording?, baseSession: HRVSession) async {
        debugLog("[RRCollector] Device fetch skipped by user during the download — using streaming data")
        guard let recording else { return await strapRecorder.stopDeviceRecordingIfNeeded(streamHoldsIt: false) }
        let beats = recording.points(onClockOf: baseSession.startDate)
        if morning.rescueDownloadedBeats(beats, baseSession: baseSession) {
            strapRecorder.device.noteSaved(recording, beatsWritten: beats.count)
        }
        await strapRecorder.stopDeviceRecordingIfNeeded(streamHoldsIt: false)
    }

    /// Backs up the strap beats the night downloaded
    /// (`MorningSessionPipeline.backUpDownloadedNight`) and, only once they
    /// are on disk, puts the night's recording on the saved record. An app
    /// that dies before, or a backup that fails, leaves the strap's copy
    /// recoverable, never cleared by the next arming.
    func keepDownloadedNight(_ devicePoints: [RRPoint]?, chosen: [RRPoint], usedDevice: Bool, baseSession: HRVSession) async {
        guard await morning.backUpDownloadedNight(devicePoints, chosen: chosen, usedDevice: usedDevice, baseSession: baseSession) else { return }
        strapRecorder.device.noteDownloadsSaved(recordedSince: baseSession.startDate)
    }

    /// The night's Skip and its arming are read once, by the gate: both are
    /// reset when it finishes.
    private func closeNightGate() {
        overnightRun.deviceFetchPolicy = .automatic
        overnightRun.deviceBackupActive = false
    }

    /// The user's capture choice and the strap decide whether the night is
    /// downloaded at all.
    ///
    /// A night that never armed the strap holds no recording of its own
    /// there, so it is not downloaded, and the strap is not reconnected for
    /// it, unless the strap reports a recording running (the arming's answer
    /// was lost, but the strap did start). Downloading anyway would stop a
    /// recording that is not this night's and then report a strap copy of
    /// the night that does not exist. A recording the strap does hold stays
    /// on it, recoverable from the Record screen.
    private func nightFetchAllowed(isVeritySense: Bool) -> Bool {
        if overnightRun.deviceFetchPolicy == .skipByUser {
            debugLog("[RRCollector] Device fetch skipped by user")
        } else if !overnightRun.usesDeviceBackup {
            debugLog("[RRCollector] Skipping device fetch (capture mode: streaming only)")
        } else if isVeritySense {
            debugLog("[RRCollector] Skipping device fetch (Verity Sense uses streaming only)")
        } else if !overnightRun.deviceBackupActive, !strapRecorder.device.isRecordingOnDevice {
            debugLog("[RRCollector] Skipping device fetch (the strap was never armed for this night)", level: .warning)
        } else {
            return true
        }
        return false
    }

    /// Reconnect when the link dropped overnight (a radio reset or an
    /// out-of-range trip leaves the strap disconnected at wake), then
    /// download. The time it takes is logged against the morning's other
    /// steps.
    private func downloadNight(since start: Date, streamingCount: Int, transfer: StrapTransfer) async -> StrapRecording? {
        guard await strapRecorder.reconnectForTransfer(transfer) else {
            debugLog("[RRCollector] Strap did not reconnect within \(Int(StrapRecordingPolicy.reconnectWindowSeconds))s — the strap's file is still on the H10")
            return nil
        }
        let started = Date()
        let recording = await strapRecorder.fetchRecordingIfAvailable(recordedSince: start, transfer: transfer)
        debugLog("[MorningTiming] device fetch: \(Int(Date().timeIntervalSince(started) * 1000))ms (beats=\(recording?.points.count ?? -1), streamed=\(streamingCount))")
        return recording
    }

    /// The strap's copy exists precisely for the nights the live stream has a
    /// hole in it, so "we couldn't read it" must never be reported as "nothing
    /// was lost".
    ///
    /// The link can drop for hours while the H10 records the whole time; if the
    /// fetch then fails, a night scored and archived from the partial stream
    /// would never mention the strap's copy. A material gap is therefore surfaced to the user as an
    /// error telling them to recover the strap's copy before the next
    /// recording clears it; a covered session is only logged.
    ///
    /// The gap is measurable here rather than assumed: a session whose beats
    /// span materially less than its wall clock lost time, whatever the fetch
    /// said.
    private func reportDeviceFetchMiss(streamingPoints: [RRPoint]) {
        let gapMinutes = Self.streamGapMinutes(streamingPoints)
        guard gapMinutes >= Self.reportableGapMinutes else {
            debugLogExternal(
                "Couldn't read the strap's internal recording — scoring the live stream, which covers the session.",
                cause: .strap
            )
            return
        }
        debugLogExternal(
            "Couldn't read the strap's internal recording, and the live stream is missing about \(gapMinutes) minutes of this session. The H10 still holds its own copy — recover it from the Record screen before starting anything new, which clears it.",
            cause: .strap
        )
        sessionState.lastError = RRCollector.CollectorError.strapStillHoldsNight(missingMinutes: gapMinutes)
    }

    /// Minutes of real time the streamed beats do not account for.
    ///
    /// `wallClockMs` exists on a streamed beat for exactly this ("for gap
    /// detection" — `RRPoint`): `t_ms` accumulates RR intervals, so it only
    /// advances while beats are arriving, while `wallClockMs` keeps running
    /// through a dropout. The time the stream was not receiving is read on
    /// the real clock (`BeatTimeline.unreceivedMs`), which leaves out the
    /// intervals a Verity Sense received and rejected: those are in its wall
    /// clock and not in its beat clock too, but no copy on the strap holds
    /// more of them. Zero for anything not streamed, which has no wall clock
    /// to compare against.
    static func streamGapMinutes(_ points: [RRPoint]) -> Int {
        guard points.first?.wallClockMs != nil, points.last?.wallClockMs != nil else { return 0 }
        return Int(BeatTimeline.unreceivedMs(points) / 60_000)
    }

    /// Below this a gap is ordinary settling at either end of the night, not a
    /// dropout worth telling the user about.
    private static let reportableGapMinutes = 10
}
