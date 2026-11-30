import Foundation

// A strap recording rescued under an id of its own (`StrapRescueLedger`),
// merged into the finished night it began during. The strap keeps recording
// through an app crash; when the night resumes, arming the strap again
// downloads that recording to a rescue backup first, so the night's own copy
// lacks the stretch between the crash and the resume (or, for a night saved
// at the crash, everything after it), and the rescue holds it.

extension SessionRecoveryService {
    /// A rescued recording and the archived night whose gaps it fills.
    struct RescuePlacement {
        let rescueId: UUID
        let nightId: UUID
    }

    /// The rescued strap recordings (`StrapRescueLedger`) that began during a
    /// finished overnight the archive keeps and hold beats that night lacks
    /// (`rescueFill`, up to the night's overnight window end), each with
    /// that night. A rescue that is no longer an
    /// unarchived backup, or began more than `rescueMergeWindow` ago, leaves
    /// the ledger here.
    ///
    /// The night is the one Recover from strap merges into
    /// (`ArchiveStore.lockedMergeTarget`: an overnight of the same night of
    /// the sleep schedule, not a segment another entry holds), taken only as a
    /// copy of the same recording, never as another segment of the sleep
    /// within the merge gap: this merge is not reviewed. The recording must
    /// have started during that night (`StrapRecordingPolicy.recording(startedAt:belongsToSessionStartedAt:)`,
    /// and before the night ended). Never a night in `excluded` (live,
    /// paused, under review), one not finished, a deleted one or a workout,
    /// and never a rescue the user deleted from Lost Sessions. Nothing is
    /// placed or pruned while the backup index could not be read (before
    /// the first unlock): every backup would look gone.
    func rescuedRecordingPlacements(excludingNights excluded: Set<UUID>) -> [RescuePlacement] {
        guard !rawBackup.indexLock.withLock({ rawBackup.indexReadFailed }) else { return [] }
        let recent = Set(rawBackup.sessionIds(indexedSince: Date().addingTimeInterval(-Self.rescueMergeWindow)))
        StrapRescueLedger.prune(keeping: Set(rawBackup.unarchivedSessionIds).intersection(recent))
        let deleted = archive.store.deletedIds.union(ForgottenSessions.ids)
        return StrapRescueLedger.ids().compactMap { id in
            guard !deleted.contains(id), let backup = storedBackup(id), let night = nightRescueBegan(during: backup),
                  !excluded.contains(night.id), !deleted.contains(night.id),
                  Self.rescueFill(backup.points, startedAt: backup.captureDate, into: night, until: rescueBound(of: night)) != nil else { return nil }
            return RescuePlacement(rescueId: id, nightId: night.id)
        }
    }

    /// How long a rescue is looked at, from the recording's start: its night
    /// is finished within days, and each look reads the whole backup. An
    /// older rescue that found no night stays in Lost Sessions.
    static let rescueMergeWindow: TimeInterval = 7 * 86400

    /// The finished overnight the archive keeps that `backup`'s recording
    /// began during; nil when there is none.
    private func nightRescueBegan(during backup: RawRRBackup.BackupEntry) -> HRVSession? {
        let start = backup.captureDate
        var probe = HRVSession(startDate: start, sessionType: .overnight)
        probe.endDate = backup.points.lastBeatEnd(after: start) ?? start
        guard let target = archive.store.lockedMergeTarget(for: probe, sameSleepGap: nil),
              let night = archive.retrieveOrLog(target.sessionId, caller: "SessionRecoveryService.nightRescueBegan"),
              night.state == .complete, night.sessionType == .overnight,
              StrapRecordingPolicy.recording(startedAt: start, belongsToSessionStartedAt: night.startDate),
              start < (night.endDate ?? night.rrSeries?.points.lastBeatEnd(after: night.startDate) ?? night.startDate)
        else { return nil }
        return night
    }

    /// The latest a rescued recording's beat may end to be added to `night`:
    /// the end of that night's overnight window on the sleep schedule the
    /// archive merges by (`SleepSchedule.overnightWindowEnd(relativeTo:)`).
    /// A strap left recording through the morning, or until the next
    /// arming, holds daytime beats past it, which no night takes.
    func rescueBound(of night: HRVSession) -> Date {
        archive.state.mergeSettings.sleepSchedule().overnightWindowEnd(relativeTo: night.startDate)
    }

    /// The night's beats with the rescued recording's beats it lacks, and
    /// how many those are.
    struct RescueFill {
        let points: [RRPoint]
        let added: Int
    }

    /// The night as the base, the rescued recording adding the beats it lacks
    /// (`DataSourceSelector.mergeAddingOnlyUncoveredBeats`), both read on the
    /// real clock: every beat the night holds is kept, a beat the recording
    /// shares with the night is not put in twice, its beats in the night's
    /// gaps fill them, and its beats after the night's last beat extend the
    /// night, as a stranded backup's later beats do (`strandsBeats`): the
    /// strap recorded them in the same recording, begun during the night,
    /// after the copy the night was saved from stopped. Nothing goes before
    /// the night's first beat, and no beat that ends after `bound` (the
    /// night's overnight window end, `rescueBound(of:)`) is added. The
    /// recording's beats count from `rescueStart` and are placed on the
    /// clock of the night's beats first.
    ///
    /// Nil, with the rescue left in Lost Sessions, when the filled night
    /// would not hold every beat of the recording (`holdsRescue`: a beat
    /// before the night's first one, or one ending after `bound`), since the
    /// merge keeps the rescue under the night and marks its backup archived;
    /// when that adds fewer than `minRecoverableBeatCount` beats; or when
    /// the night holds none.
    static func rescueFill(_ rescuePoints: [RRPoint], startedAt rescueStart: Date, into night: HRVSession, until bound: Date) -> RescueFill? {
        let nightPoints = night.rrSeries?.points ?? []
        guard let first = DataSourceSelector.timed(nightPoints).first else { return nil }
        let clock = night.rrSeries?.startDate ?? night.startDate
        let boundMs = Int64((bound.timeIntervalSince(clock) * 1000).rounded(.down))
        let onNightClock = SessionMerger.rebased(rescuePoints, from: rescueStart, onto: clock)
        let afterFirst = DataSourceSelector.timed(onNightClock).filter { $0.timeMs > first.timeMs }
        let fromNightStart = afterFirst.filter { $0.timeMs + Int64($0.point.rr_ms) <= boundMs }.map(\.point)
        let filled = DataSourceSelector.mergeAddingOnlyUncoveredBeats(internal: nightPoints, streaming: fromNightStart)
        let added = filled.count - nightPoints.count
        guard added >= minRecoverableBeatCount, holdsRescue(onNightClock, in: filled) else { return nil }
        return RescueFill(points: filled, added: added)
    }

    /// Merges the rescued recording into its night as the stranded-backup
    /// merge does (`mergeStrandedBackup`): the night with the beats it lacks
    /// (`rescueFill`) is analysed and scored as a recovery is, with the
    /// night's frozen sleep, vitals and training snapshots, and merged into
    /// the night through `SessionMerger.mergeSessionData`, which keeps the
    /// night's own edits and takes the analysis computed on more beats. The
    /// night is then analysed again from what it holds (`writeRescueMerge`).
    /// False, with the rescue left in Lost Sessions, when the filled night
    /// does not analyse, the night changed or went, or it is no longer free
    /// to merge into (`nightStillFree`).
    func mergeRescuedRecording(
        _ placement: RescuePlacement,
        analyze: (_ session: HRVSession, _ window: WindowSelector.RecoveryWindow, _ flags: [ArtifactFlags], _ peakCapacity: PeakCapacity?) async -> HRVAnalysisResult?,
        analyzeWithCapacity: (_ session: HRVSession, _ peakCapacity: PeakCapacity?) async -> HRVAnalysisResult?,
        computeRecoveryScore: (_ session: HRVSession, _ analysisResult: HRVAnalysisResult?) async -> RecoveryScoreOutcome?,
        nightStillFree: () -> Bool
    ) async -> Bool {
        guard let backup = storedBackup(placement.rescueId),
              let night = archive.retrieveOrLog(placement.nightId, caller: "SessionRecoveryService.mergeRescuedRecording"),
              let fill = Self.rescueFill(backup.points, startedAt: backup.captureDate, into: night, until: rescueBound(of: night)) else { return false }
        var imported = Self.filledCopy(of: night, with: fill)
        let series = imported.rrSeries ?? RRSeries(points: fill.points, sessionId: night.id, startDate: night.startDate)
        let flags = await detectedArtifacts(in: series)
        imported.artifactFlags = flags
        await analyzeSession(&imported, series: series, flags: flags, analyze: analyze, analyzeWithCapacity: analyzeWithCapacity)
        guard imported.analysisResult != nil else { return false }
        imported.state = .complete
        await stampFrozenScore(on: &imported, computeRecoveryScore: computeRecoveryScore)
        guard nightStillFree() else { return false }
        return writeRescueMerge(imported, readFrom: night, rescueId: placement.rescueId, rescue: backup, filledCount: fill.points.count)
    }

    /// The night as a separate copy holding `fill`'s beats on the clock of
    /// the night's beats, ending at the later of the night's end and the
    /// fill's last beat, with no user content of its own, the night's
    /// frozen snapshots, and a source summary that counts only the added
    /// beats, as the strap's: the merge adds each side's counts.
    private static func filledCopy(of night: HRVSession, with fill: RescueFill) -> HRVSession {
        let clock = night.rrSeries?.startDate ?? night.startDate
        let end = [night.endDate, fill.points.lastBeatEnd(after: clock)].compactMap { $0 }.max()
        var copy = HRVSession(
            id: night.id, startDate: night.startDate, endDate: end, state: .collecting, sessionType: night.sessionType,
            rrSeries: RRSeries(points: fill.points, sessionId: night.id, startDate: clock),
            analysisResult: nil, artifactFlags: nil
        )
        copy.sleepSnapshot = night.sleepSnapshot
        copy.vitalsSnapshot = night.vitalsSnapshot
        copy.trainingSnapshot = night.trainingSnapshot
        copy.dataSourceSummary = HRVSession.DataSourceSummary(
            selectedSource: "composite", streamingBeats: 0, deviceBeats: fill.added, totalBeats: fill.points.count,
            beatDifferencePercent: nil, reconnectCount: night.dataSourceSummary?.reconnectCount ?? 0,
            deviceModel: night.dataSourceSummary?.deviceModel
        )
        return copy
    }

    /// Merges into the night as stored at the write, so an edit made during
    /// the analysis is kept, with the night's sleep and vitals snapshots as
    /// stored then (`keepingStoredSnapshots`), and only while it holds the
    /// beats the fill was computed from (`SessionAcceptanceService.sameBeats`),
    /// the merge leaves exactly the filled beats, and those hold every beat
    /// of the rescue (`holdsRescue`); otherwise nothing
    /// is written and the rescue stays in Lost Sessions. The rescue is then
    /// kept under the night (`SessionArchive.updateIfChanged(_:keepingRecording:)`),
    /// its backup marked archived, and the night queued to go up again and
    /// analysed again from what it holds (`NightBeatsEdit.requestReanalysis`),
    /// with the score it held before the write.
    private func writeRescueMerge(
        _ imported: HRVSession, readFrom night: HRVSession, rescueId: UUID, rescue: RawRRBackup.BackupEntry, filledCount: Int
    ) -> Bool {
        var scoreBeforeEdit: Double?
        let wrote = attempt("recovery.mergeRescuedRecording") {
            try archive.updateIfChanged(imported.id, keepingRecording: rescueId, requestingReupload: true) { stored in
                let merged = Self.rescueMerged(imported, over: stored, readFrom: night, rescue: rescue, filledCount: filledCount)
                scoreBeforeEdit = merged == nil ? scoreBeforeEdit : stored.recoveryScore
                stored = merged ?? stored
                return merged != nil
            }
        }
        guard wrote == true else { return false }
        rawBackup.markAsArchived(rescueId)
        StrapRescueLedger.clear(rescueId)
        NightBeatsEdit.requestReanalysis(of: imported, detail: "a rescued strap recording's beats were merged in", scoreBeforeEdit: scoreBeforeEdit)
        debugLog("[SessionRecoveryService] Merged the rescued strap recording \(rescueId.uuidString.prefix(8)) into night \(imported.id.uuidString.prefix(8)) (\(filledCount) beats)")
        return true
    }

    /// `stored`, the night as stored at the write, with `imported` merged
    /// in; nil when it no longer holds the beats the fill was computed from
    /// (read from `night`), the merge does not leave exactly `filledCount`
    /// beats, or those do not hold every beat of `rescue`.
    private static func rescueMerged(
        _ imported: HRVSession, over stored: HRVSession, readFrom night: HRVSession, rescue: RawRRBackup.BackupEntry, filledCount: Int
    ) -> HRVSession? {
        guard SessionAcceptanceService.sameBeats(stored, night) else { return nil }
        var merged = stored
        guard SessionMerger.mergeSessionData(from: Self.keepingStoredSnapshots(of: stored, on: imported), into: &merged),
              merged.rrSeries?.points.count == filledCount,
              Self.holdsRescue(rescue, in: merged) else { return nil }
        return merged
    }

    /// Whether `night` holds every beat of the rescued recording, placed on
    /// the clock of the night's beats (`holdsRescue`).
    private static func holdsRescue(_ rescue: RawRRBackup.BackupEntry, in night: HRVSession) -> Bool {
        let onNightClock = SessionMerger.rebased(rescue.points, from: rescue.captureDate, onto: night.rrSeries?.startDate ?? night.startDate)
        return holdsRescue(onNightClock, in: night.rrSeries?.points ?? [])
    }

    /// Whether `held`, a night's beats, holds every beat of the rescued
    /// recording `onNightClock` (on the clock of those beats) on the real
    /// clock (`DataSourceSelector.holdsEveryBeat`). The beats that start
    /// less than `StrapExerciseDecoder.idStampToleranceSeconds` before the
    /// night's first beat are not asked for: the recording's start is known
    /// to whole seconds, so the night's first beats can read back that much
    /// early. A beat that starts earlier than that is one the night does not
    /// hold, so the recording is not held.
    static func holdsRescue(_ onNightClock: [RRPoint], in held: [RRPoint]) -> Bool {
        guard let first = DataSourceSelector.timed(held).first else { return false }
        let slackMs = Int64(StrapExerciseDecoder.idStampToleranceSeconds * 1000)
        let earliestMs = first.timeMs - slackMs
        guard DataSourceSelector.timed(onNightClock).allSatisfy({ $0.timeMs >= earliestMs }) else { return false }
        return DataSourceSelector.holdsEveryBeat(of: onNightClock, in: held, from: first.timeMs)
    }
}
