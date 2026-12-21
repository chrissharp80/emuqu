// Sleep boundaries for a downloaded night: the user's own sleep times, or Apple
// Health's sleep start, wake and segments relative to the recording.

import Foundation

extension DeviceRecordingSession {
    /// Context about sleep boundaries from HealthKit
    struct SleepBoundaryContext {
        var sleepStartMs: Int64?
        var wakeTimeMs: Int64?
        var sleepSegments: [HRVSession.SleepSegmentMs]?
    }

    /// The sleep window the recording is analysed in. An archived night whose
    /// sleep the user set by hand keeps that sleep through the swap
    /// (`carryForwardExistingMetadata`), so its window is chosen inside the
    /// user's sleep window, re-counted from this recording's start: Health's
    /// window would leave the stored boundaries and the analysis describing
    /// another sleep than the one kept and shown.
    /// Throws when Health left the sleep read unanswered (`fetchSleepContext`).
    func sleepContext(for placement: DownloadPlacement, series: RRSeries, recordingEnd: Date) async throws -> SleepBoundaryContext {
        if let existing = placement.existing, existing.sleepUserAdjusted == true,
           let kept = Self.userSleepContext(of: existing, onto: series.startDate) {
            return kept
        }
        return try await fetchSleepContext(sessionStart: series.startDate, recordingEnd: recordingEnd)
    }

    /// `sleepContext`, or no sleep bounds (logged) when Health left the read
    /// unanswered. The beats are already on disk, so the night is analysed
    /// and kept; its bounds stay unknown. For a night that ended within the
    /// sleep refresh's reach (`DeterministicIntent.todaysOvernightEntry`), the refresh fills them
    /// and rescores when Health answers
    /// (`SleepRefreshPolicy.fillsUnknownSleepBounds`); an older night keeps
    /// them unknown.
    func sleepContextOrUnknown(
        for placement: DownloadPlacement, series: RRSeries, recordingEnd: Date
    ) async -> SleepBoundaryContext {
        do {
            return try await sleepContext(for: placement, series: series, recordingEnd: recordingEnd)
        } catch {
            debugLog("[RRCollector] HealthKit sleep read unanswered for window selection; bounds left unknown: \(error)", level: .warning)
            return SleepBoundaryContext()
        }
    }

    /// `existing`'s own sleep window counted from `start`; nil when it has none.
    static func userSleepContext(of existing: HRVSession, onto start: Date) -> SleepBoundaryContext? {
        guard existing.sleepStartMs != nil || existing.sleepEndMs != nil else { return nil }
        let offset = MillisecondOffset.between(existing.startDate, and: start, fallback: 0)
        var context = SleepBoundaryContext()
        context.sleepStartMs = existing.sleepStartMs.map { $0 + offset }
        context.wakeTimeMs = existing.sleepEndMs.map { $0 + offset }
        context.sleepSegments = existing.sleepSegments?.map {
            HRVSession.SleepSegmentMs(startMs: $0.startMs + offset, endMs: $0.endMs + offset)
        }
        return context
    }

    /// Sleep boundaries from HealthKit for window selection, over the
    /// recording's own span. No bounds when Health answers with none
    /// (`TrainingHealthQueries.answersAsNone`); any other read error, a
    /// timeout or a locked store, is rethrown, so an unanswered read is never
    /// kept as a night with no sleep.
    func fetchSleepContext(sessionStart: Date, recordingEnd: Date) async throws -> SleepBoundaryContext {
        var context = SleepBoundaryContext()
        let sleepData: SleepData
        do {
            sleepData = try await sleepQueries.fetchSleepData(for: sessionStart, recordingEnd: recordingEnd)
        } catch {
            guard TrainingHealthQueries.answersAsNone(error) else { throw error }
            debugLog("[RRCollector] HealthKit answered with no sleep for window selection")
            return context
        }
        context.sleepStartMs = sleepData.sleepStart.map { MillisecondOffset.between($0, and: sessionStart, fallback: 0) }
        context.wakeTimeMs = sleepData.sleepEnd.map { MillisecondOffset.between($0, and: sessionStart, fallback: 0) }
        if sleepData.segments.count > 1 {
            context.sleepSegments = Self.segmentsRelative(to: sessionStart, sleepData: sleepData)
            debugLog("[RRCollector] Split night: \(sleepData.segments.count) segments detected")
        }
        return context
    }

    /// A split night's segments, re-expressed as session-relative milliseconds.
    private static func segmentsRelative(
        to sessionStart: Date,
        sleepData: SleepData
    ) -> [HRVSession.SleepSegmentMs] {
        sleepData.segments.map { seg in
            HRVSession.SleepSegmentMs(
                startMs: MillisecondOffset.between(seg.sleepStart, and: sessionStart, fallback: 0),
                endMs: MillisecondOffset.between(seg.sleepEnd, and: sessionStart, fallback: 0)
            )
        }
    }
}
