import Foundation

// Flo's latest-vitals reader: the stored snapshot, completed from Apple
// Health when it lacks a field Health could supply.

extension VitalsNamespace {
    /// The ceiling on the live vitals read, in seconds.
    static let liveVitalsTimeoutSec: Double = 5

    /// An empty and a partial snapshot are read alike: the fields the
    /// snapshot lacks are filled from `fetchLive` (called with the night's
    /// end) by the rule the vitals backfill stores by
    /// (`RecoveryVitalsBackfill.completed`), and stored values are kept. A
    /// snapshot with nothing left to fill reads no HealthKit. A record with
    /// any field from the live read is marked live. With no stored values, a
    /// live read that does not finish within `timeout` is unanswered
    /// (`.notYetComputed`), not "no vitals".
    static func completedVitalsRecord(
        for session: HRVSession?, timeout: Double = liveVitalsTimeoutSec,
        fetchLive: @escaping @Sendable (Date) async -> RecoveryVitals
    ) async -> FactValue {
        guard let session else { return .missing(reason: .notRecorded, detail: "no overnight session matched") }
        guard RecoveryVitalsBackfill.lacksFillableField(session) else { return vitalsRecord(for: session) }
        let ref = session.endDate ?? session.startDate
        let live: LiveVitalsRead? = await FactResolveTimeout.withTimeout(seconds: timeout) {
            LiveVitalsRead(completed: RecoveryVitalsBackfill.completed(session, fresh: await fetchLive(ref)))
        }
        let stored = session.vitalsSnapshot.flatMap { $0.isEmpty ? nil : $0 }
        guard let vitals = live?.completed ?? stored else {
            return live == nil
                ? HealthFactAnswer.unanswered
                : .missing(reason: .notRecorded, detail: "no vitals snapshot and HealthKit returned no vitals for that window")
        }
        return OvernightArchive.labeled(vitalsRecordFromData(vitals, date: session.startDate, live: vitals != stored), session)
    }
}

/// A live vitals read that finished: the completed vitals, nil when the
/// snapshot and the read together hold none. Kept apart from a read that
/// timed out.
private struct LiveVitalsRead {
    let completed: RecoveryVitals?
}
