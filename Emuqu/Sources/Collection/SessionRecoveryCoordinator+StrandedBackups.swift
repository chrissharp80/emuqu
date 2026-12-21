// Lost sessions and stranded backups: backups no archived night holds, and the
// fuller backups and rescued strap recordings merged into the finished nights
// they belong to.

import CoreLocation
import Foundation

extension SessionRecoveryCoordinator {
    /// Without the live recordings: a night still streaming has a backup and no
    /// archive entry yet, so it would look lost, and deleting it there would
    /// tombstone the night the morning archive is about to save. A night being ended
    /// (stopped, paused or discarded) stays live until it is saved or has
    /// failed, although it no longer collects. So is a finished workout whose
    /// save failed and is being retried in memory: recovering it from its
    /// backup as well would save it twice. A recording that died with the
    /// app is not live, and still shows.
    ///
    /// The scan also brings into their nights the backups that hold beats
    /// those nights lack (`mergeStrandedFullerBackups`): the scan's iCloud
    /// pull is what saves a fuller backup of a night here. A rescued strap
    /// recording merged into its night is kept under it
    /// (`SessionArchive.foldedRecordingIds`), and is no longer listed.
    func checkForLostSessions() async -> [(id: UUID, date: Date, beatCount: Int)] {
        let lost = await recoveryService.checkForLostSessions(excludingLive: { liveRecordingIds() })
        await mergeStrandedFullerBackups()
        let keptInNights = archive.foldedRecordingIds
        return lost.filter { !keptInNights.contains($0.id) }
    }

    /// Each backup holding beats its archived night lacks is merged into that
    /// night, analysed and scored as a recovery is: a fuller backup beside an
    /// archived fragment of its night (`SessionRecoveryService.strandedFullerBackupIds`),
    /// and a rescued strap recording that began during a finished night whose
    /// gaps it fills (`SessionRecoveryService.rescuedRecordingPlacements`).
    /// No night that is recording, paused, being ended or under review is
    /// merged into (`nightsNotToMergeInto`).
    func mergeStrandedFullerBackups() async {
        let merged = await mergeStrandedBackups() + mergeRescuedRecordings()
        if merged > 0 { await MainActor.run { archiveSignal.notifyChanged() } }
    }

    /// The fuller backups beside an archived fragment, each merged into its
    /// night; how many were written.
    private func mergeStrandedBackups() async -> Int {
        var merged = 0
        for id in recoveryService.strandedFullerBackupIds(excluding: nightsNotToMergeInto()) {
            let wrote = await recoveryService.mergeStrandedBackup(
                id,
                analyze: { [self] session, window, flags, capacity in await morning.analyze(session, window: window, flags: flags, peakCapacity: capacity) },
                analyzeWithCapacity: { [self] session, capacity in await morning.analyze(session, peakCapacity: capacity) },
                computeRecoveryScore: { [self] session, analysisResult in await enrichedRecoveryScore(session: session, analysisResult: analysisResult) }
            )
            if wrote { merged += 1 }
        }
        return merged
    }

    /// The rescued strap recordings placed in a finished night, each merged
    /// into it; how many were written.
    private func mergeRescuedRecordings() async -> Int {
        var merged = 0
        for placement in recoveryService.rescuedRecordingPlacements(excludingNights: nightsNotToMergeInto()) {
            let wrote = await recoveryService.mergeRescuedRecording(
                placement,
                analyze: { [self] session, window, flags, capacity in await morning.analyze(session, window: window, flags: flags, peakCapacity: capacity) },
                analyzeWithCapacity: { [self] session, capacity in await morning.analyze(session, peakCapacity: capacity) },
                computeRecoveryScore: { [self] session, analysisResult in await enrichedRecoveryScore(session: session, analysisResult: analysisResult) },
                nightStillFree: { [self] in !nightsNotToMergeInto().contains(placement.nightId) }
            )
            if wrote { merged += 1 }
        }
        return merged
    }

    /// Queues `mergeStrandedFullerBackups` behind any merge still queued or
    /// running, so two never analyse one backup at once. Run when a review
    /// ends (`MorningSessionPipeline.onReviewEnded`) and at launch, so a
    /// night's missing beats reach it without a visit to Lost Sessions.
    @discardableResult
    func scheduleStrandedMerge() -> Task<Void, Never> {
        let previous = strandedMerge
        let next = Task { [self] in
            await previous?.value
            await mergeStrandedFullerBackups()
        }
        strandedMerge = next
        return next
    }

    /// The launch's merge, once the archive's boot has adopted orphan files
    /// (`LaunchArchiveBoot`): a night written just before a crash is then in
    /// the index, and its rescued recording finds it.
    func mergeStrandedFullerBackupsOnLaunch() async {
        await LaunchArchiveBoot.start(archive).value
        await scheduleStrandedMerge().value
    }

    /// The nights an automatic merge leaves alone, under their own ids and
    /// the ids the archive keeps them under: the live recordings
    /// (`liveRecordingIds`); the paused night and the recording the store
    /// still marks as running, which a relaunch publishes only after a read;
    /// and the night under review, whose Accept writes the card's copy whole
    /// when the archived beats differ from it.
    func nightsNotToMergeInto() -> Set<UUID> {
        var ids = liveRecordingIds()
        let held = [
            recordingStore.pausedSessionId(), recordingStore.load()?.sessionId,
            sessionState.needsAcceptance ? sessionState.currentSession?.id : nil,
            sessionState.reviewArchivedSessionId, sessionState.reviewFoldedIntoSessionId
        ]
        ids.formUnion(held.compactMap { $0 })
        return ids.union(ids.map { archive.archivedId(of: $0) })
    }

    /// The sessions recording right now, being ended, or finished and waiting
    /// for a save retry, whose backups are not lost.
    func liveRecordingIds() -> Set<UUID> {
        var ids = Set<UUID>()
        if sessionState.isCollecting || streamingLifecycle.isEndingOvernight,
           let id = sessionState.currentSession?.id { ids.insert(id) }
        if let id = streamingLifecycle.pausedSession?.id { ids.insert(id) }
        if let recorder = services.recorderBox.recorder,
           recorder.lifecycle.phase == .recording || recorder.lifecycle.phase == .finalizing,
           let id = recorder.lifecycle.currentSession?.id {
            ids.insert(id)
        }
        if let recorder = services.recorderBox.recorder {
            ids.formUnion(recorder.lifecycle.unsavedSessions.map(\.id))
        }
        return ids
    }
}
