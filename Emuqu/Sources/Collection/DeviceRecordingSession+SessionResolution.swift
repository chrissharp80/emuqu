// Which session a downloaded recording belongs to and when it started: the
// collecting or recoverable archived night, and the Apple Health aligned start.

import Foundation

extension DeviceRecordingSession {
    /// The session the device recording belongs to: the current session, the
    /// persisted recording state, or an archived placeholder. Nil when none
    /// is on record, and the recording is then filed by its own start.
    ///
    /// The current session counts only when it is a device-internal
    /// recording (the one started here, or its failed download Retry is
    /// for). A quick reading or a streamed night left on screen is not the
    /// strap's recording, and filing the beats under its id would merge them
    /// into that session.
    ///
    /// Archive recovery handles the "app was killed overnight" case: the
    /// persisted-state file didn't restore (either lost, corrupted, or never
    /// reached disk), but the archive still holds that night's strap
    /// recording session, unfinished (`isUnfinishedStrapNight`). Without this
    /// step, the strap download would land in a fresh session while the
    /// unfinished one stays in the archive, and the dashboard could pick the
    /// wrong one.
    func resolveBaseSession() -> HRVSession? {
        if let current = sessionState.currentSession, current.deviceProvenance?.recordingMode == .deviceInternal { return current }
        if let persisted = recordingStore.load() {
            debugLog("[RRCollector] Using persisted recording state for session start time: \(persisted.startTime)")
            return Self.collectingSession(from: persisted)
        }
        if let recovered = findRecoverableArchivedSession() {
            debugLog("[RRCollector] Recovered session \(recovered.id.uuidString.prefix(8)) from archive (persisted state was missing — app likely killed overnight)")
            return recovered
        }
        debugLog("[RRCollector] No current session, persisted state, or archive candidate — filing the recording by its own start")
        return nil
    }

    private static func collectingSession(
        from persisted: (sessionId: UUID, startTime: Date, sessionType: SessionType)
    ) -> HRVSession {
        HRVSession(
            id: persisted.sessionId,
            startDate: persisted.startTime,
            endDate: nil,
            state: .collecting,
            sessionType: persisted.sessionType,
            rrSeries: nil,
            analysisResult: nil,
            artifactFlags: nil
        )
    }

    /// Search the archive for a recent strap-recorded overnight session that
    /// never finished. Returns nil if no good candidate found.
    ///
    /// A candidate is an overnight session started within 24h whose own
    /// record says it was recorded to the strap's memory and is still
    /// collecting, analysing or failed. The score is never consulted: a scored
    /// night is finished whatever its score, and a low one is a real night.
    ///
    /// If there are multiple candidates, we can't tell which one the
    /// device was actually recording for. Returning the newest risks
    /// landing the strap's data in the wrong session and silently
    /// corrupting two nights at once. We bail so the recording is filed by
    /// its own start instead.
    private func findRecoverableArchivedSession() -> HRVSession? {
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        let candidates = archive.store.entries
            .filter { $0.sessionType == .overnight && $0.date >= cutoff }
            .sorted { $0.date > $1.date }
            .compactMap { archive.retrieveLightweightOrLog($0.sessionId) }
            .filter(Self.isUnfinishedStrapNight)
        guard let best = candidates.first else { return nil }
        if candidates.count > 1 {
            logAmbiguousRecoveryCandidates(candidates)
            return nil
        }
        do {
            return try archive.retrieve(best.id)
        } catch {
            debugLog("[RRCollector] Archive recovery: failed to retrieve session \(best.id.uuidString.prefix(8)): \(error)")
            return nil
        }
    }

    /// An overnight session recorded to the strap's memory whose recording
    /// was never turned into a finished night.
    static func isUnfinishedStrapNight(_ session: HRVSession) -> Bool {
        guard session.sessionType == .overnight,
              session.deviceProvenance?.recordingMode == .deviceInternal else { return false }
        switch session.state {
        case .collecting, .analyzing, .failed: return true
        case .complete, .paused: return false
        }
    }

    /// When a recording the app cannot otherwise date began: aligned to
    /// HealthKit's sleep start when there is one, else counted back from now
    /// by the recording's own length. Throws when the sleep read failed or
    /// timed out, so the recording is not filed under a start counted back
    /// from now while Health may have its night; the strap keeps its copy for
    /// Retry or Recover.
    func recordingStart(_ recording: StrapRecording) async throws -> Date {
        if let start = recording.startedAt { return start }
        if let aligned = try await healthKitAlignedStart(rrPoints: recording.points) { return aligned }
        debugLog("[RRCollector] Recording carries no start and HealthKit has no sleep — dating it back from now", level: .warning)
        return Date().addingTimeInterval(-StrapExerciseDecoder.durationSeconds(of: recording.points))
    }

    /// Align to HealthKit's sleep start, backing out the sleep onset measured
    /// in the beats themselves. Nil when Health has no sleep start or answers
    /// with none (`TrainingHealthQueries.answersAsNone`); any other read error
    /// is rethrown.
    private func healthKitAlignedStart(rrPoints: [RRPoint]) async throws -> Date? {
        let searchEnd = Date()
        let sleepData: SleepData
        do {
            sleepData = try await sleepQueries.fetchSleepData(
                for: searchEnd.addingTimeInterval(-24 * 60 * 60), recordingEnd: searchEnd, rrPoints: rrPoints
            )
        } catch {
            guard TrainingHealthQueries.answersAsNone(error) else { throw error }
            return nil
        }
        guard let hkSleepStart = sleepData.sleepStart else { return nil }
        let sleepOnsetMs = SleepBoundaryResolver.detectSleepOnset(in: rrPoints) ?? 0
        debugLog("[RRCollector] Aligned to HealthKit sleep start")
        return hkSleepStart.addingTimeInterval(-TimeInterval(sleepOnsetMs) / 1000.0)
    }
}

// MARK: - File-scope helpers
//
// Each names no member of `DeviceRecordingSession` and calls nothing on it, so
// none needs to be inside the type.

@MainActor
private func logAmbiguousRecoveryCandidates(_ candidates: [HRVSession]) {
    debugLog("[RRCollector] Archive recovery: found \(candidates.count) unfinished strap nights within 24h — refusing to guess, filing the recording by its own start", level: .warning)
    for c in candidates.prefix(5) {
        debugLog("[RRCollector]   candidate \(c.id.uuidString.prefix(8)) date=\(c.startDate)")
    }
}
