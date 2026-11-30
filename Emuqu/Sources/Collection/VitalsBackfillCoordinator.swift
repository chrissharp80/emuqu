import Foundation
import UIKit

/// Fills a saved night's vitals snapshot with what Apple Health holds for
/// that night and the snapshot lacks. Apple writes overnight respiratory
/// rate, SpO₂ and wrist temperature minutes to hours after sleep ends, often
/// after the night was accepted, so the snapshot frozen at acceptance can be
/// missing fields that Health has.
///
/// Only missing fields are filled (`RecoveryVitalsBackfill.merge`): a stored
/// value is never replaced, and the recovery score, its breakdown, the frozen
/// readiness and the scoring version are never touched. Nothing is rescored.
///
/// Runs without any screen open:
/// - each time Apple Health delivers vitals (`HealthObservation.vitalsDataVersion`),
/// - each time the app becomes active, which also catches samples that
///   arrived while it was not running,
/// - `acceptedNightDelay` after a night is accepted or re-scored on
///   dismissal (`.vitalsBackfillNeeded`), when Health is likely to hold the
///   night's vitals.
/// The first two cover the overnight sessions that ended within `recentSpan`.
/// The Recovery detail screen (`RecoveryScoreDetailView`) stores the vitals
/// it fetches through `store(_:for:)`, for any night it shows.
///
/// The composition root builds the one instance inside
/// `SessionReanalysisCoordinator` (`AppDependencies.collection.vitalsBackfill`).
@MainActor
final class VitalsBackfillCoordinator {
    /// How far back the automatic passes look, by the night's end. A Watch
    /// writes a night's vitals within hours, or at its next sync with the
    /// phone; a week also covers a Watch left off the phone for days. An
    /// older night is filled when its Recovery detail screen is opened.
    static let recentSpan: TimeInterval = 7 * 24 * 3600
    /// The most nights one pass reads, newest first.
    static let maxNightsPerPass = 10

    let archive: SessionArchive
    let healthKit: any HealthKitServiceProtocol
    private let healthObservation: HealthObservation
    /// Whether a night is on the review card, not yet accepted. Acceptance
    /// writes that night's snapshot itself, so a pass leaves it alone.
    private let isAwaitingReview: @MainActor (UUID) -> Bool
    /// How long after acceptance the accepted night is filled.
    let acceptedNightDelay: Duration

    /// Tokens for the block observers `startListening` registers, removed in
    /// `deinit`.
    private let notificationObservers = NotificationTokens()
    /// One recent-nights pass at a time: Health delivers each vitals type
    /// separately, so several bumps arrive together. A bump during a pass
    /// asks for exactly one trailing pass.
    private var isFillingRecent = false
    private var fillRecentPending = false

    init(
        archive: SessionArchive,
        healthKit: any HealthKitServiceProtocol,
        healthObservation: HealthObservation,
        isAwaitingReview: @escaping @MainActor (UUID) -> Bool = { _ in false },
        acceptedNightDelay: Duration = .seconds(10 * 60)
    ) {
        self.archive = archive
        self.healthKit = healthKit
        self.healthObservation = healthObservation
        self.isAwaitingReview = isAwaitingReview
        self.acceptedNightDelay = acceptedNightDelay
    }

    deinit {
        notificationObservers.removeAll()
    }

    /// Watch Health's vitals deliveries, the app becoming active and
    /// accepted nights. The composition root calls it once, on the instance
    /// it builds at launch.
    func startListening() {
        ObservationLoop.observe(self, read: { $0.healthObservation.vitalsDataVersion }, onChange: { coordinator, _ in
            Task { @MainActor in await coordinator.fillRecentNights() }
        })
        let center = NotificationCenter.default
        notificationObservers.add(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.fillRecentNights() }
        })
        notificationObservers.add(center.addObserver(
            forName: .vitalsBackfillNeeded, object: nil, queue: .main
        ) { [weak self] notification in
            guard let id = notification.object as? UUID else { return }
            Task { @MainActor [weak self] in await self?.fillAcceptedNight(id) }
        })
    }

    // MARK: - Passes

    /// Fill the accepted night `id` once `acceptedNightDelay` has passed.
    func fillAcceptedNight(_ id: UUID) async {
        do {
            try await Task.sleep(for: acceptedNightDelay)
        } catch {
            return
        }
        _ = await fill(archive.archivedId(of: id))
    }

    /// Fill every overnight session that ended within `recentSpan` of `now`
    /// and still lacks a field Health could supply. Serialised, with one
    /// trailing pass for requests that arrive while it runs. Returns how many
    /// nights were written by the passes this call ran.
    @discardableResult
    func fillRecentNights(now: Date = Date()) async -> Int {
        if isFillingRecent {
            fillRecentPending = true
            return 0
        }
        isFillingRecent = true
        defer { isFillingRecent = false }
        var written = 0
        repeat {
            fillRecentPending = false
            for id in recentNightIds(now: now) {
                written += await fill(id) ? 1 : 0
            }
        } while fillRecentPending
        return written
    }

    /// Fill the archived night `id` from a fresh Health read, with this
    /// night's sleep HR in place (`HRVSession.withSleepHeartRate`). Returns
    /// whether the archive was written. A night on the review card, or one
    /// with nothing left to fill, reads nothing from Health.
    @discardableResult
    func fill(_ id: UUID) async -> Bool {
        guard !isAwaitingReview(id), let session = await lightweightNight(id),
              RecoveryVitalsBackfill.lacksFillableField(session) else { return false }
        let fresh = await healthKit.fetchRecoveryVitals(relativeTo: session.endDate ?? session.startDate)
        guard !fresh.isEmpty else { return false }
        return await store(session.withSleepHeartRate(fresh), for: session)
    }

    /// Store `fresh` on the archived copy of `session`: only fields its
    /// stored snapshot lacks are filled, under the archive's lock, so a
    /// snapshot changed since `session` was read is filled, not overwritten.
    /// `fresh` carries this night's sleep HR already. Returns whether the
    /// archive was written; nothing is written when the merge adds nothing.
    @discardableResult
    func store(_ fresh: RecoveryVitals, for session: HRVSession) async -> Bool {
        let merged = RecoveryVitalsBackfill.merge(fresh: fresh, into: session)
        guard RecoveryVitalsBackfill.fieldCount(merged) > RecoveryVitalsBackfill.fieldCount(session.vitalsSnapshot) else { return false }
        let (archive, id) = (archive, session.id)
        return await Task.detached(priority: .utility) {
            RecoveryVitalsBackfill.store(fresh, id: id, archive: archive)
        }.value
    }

    /// The overnight sessions that ended within `recentSpan` of `now`, newest
    /// first, at most `maxNightsPerPass`.
    private func recentNightIds(now: Date) -> [UUID] {
        archive.store.entries
            .filter { $0.sessionType == .overnight && now.timeIntervalSince($0.endDate ?? $0.date) < Self.recentSpan }
            .sorted { ($0.endDate ?? $0.date) > ($1.endDate ?? $1.date) }
            .prefix(Self.maxNightsPerPass)
            .map(\.sessionId)
    }

    /// The night read without its beats, off the main actor: each read
    /// decrypts and decodes a session.
    private func lightweightNight(_ id: UUID) async -> HRVSession? {
        let archive = archive
        return await Task.detached(priority: .utility) {
            archive.retrieveLightweightOrLog(id, caller: "VitalsBackfill")
        }.value
    }
}

extension Notification.Name {
    /// Posted with a night's id as the object when that night was accepted
    /// or re-scored on dismissal; `VitalsBackfillCoordinator` fills its
    /// vitals once Health is likely to hold them.
    static let vitalsBackfillNeeded = Notification.Name("VitalsBackfill.needed")
}

/// The one rule for filling a saved night's vitals snapshot: fresh Health
/// vitals fill only the fields the stored snapshot lacks, and the archived
/// copy is written only when that adds a field.
enum RecoveryVitalsBackfill {
    /// Fills `fresh` into the archived night `id` names. No re-upload
    /// request: iCloud payloads leave `vitalsSnapshot` out, so a re-upload
    /// would carry none of this change. A night folded into one already
    /// archived is filled there (`SessionArchive.archivedId(of:)`). Returns
    /// whether the archive was written.
    @discardableResult
    static func store(_ fresh: RecoveryVitals, id: UUID, archive: SessionArchive) -> Bool {
        do {
            return try archive.updateIfChanged(archive.archivedId(of: id), requestingReupload: false) { fill(fresh, in: &$0) }
        } catch {
            debugLog("[VitalsBackfill] Merged vitals not persisted for \(id.uuidString.prefix(8)): \(error.localizedDescription)", level: .warning)
            return false
        }
    }

    /// The merge, redone on the archived copy; true when it added a field.
    private static func fill(_ fresh: RecoveryVitals, in stored: inout HRVSession) -> Bool {
        let merged = merge(fresh: fresh, into: stored)
        guard fieldCount(merged) > fieldCount(stored.vitalsSnapshot) else { return false }
        stored.vitalsSnapshot = merged
        return true
    }

    /// Fills only the fields the session's stored snapshot lacks. A stored
    /// value is what the score was frozen with at acceptance and is never
    /// replaced. SpO₂ is not filled under a frozen score with no stored
    /// breakdown: that snapshot is the only record of whether the score took
    /// the SpO₂ penalty (`RecoveryScoreDetailView.spo2Penalty`).
    static func merge(fresh: RecoveryVitals, into session: HRVSession) -> RecoveryVitals {
        let stored = session.vitalsSnapshot
        let fillsSpO2 = fillsSpO2(session)
        return RecoveryVitals(
            respiratoryRate: stored?.respiratoryRate ?? fresh.respiratoryRate,
            respiratoryRateBaseline: stored?.respiratoryRateBaseline ?? fresh.respiratoryRateBaseline,
            oxygenSaturation: stored?.oxygenSaturation ?? (fillsSpO2 ? fresh.oxygenSaturation : nil),
            oxygenSaturationMin: stored?.oxygenSaturationMin ?? (fillsSpO2 ? fresh.oxygenSaturationMin : nil),
            wristTemperature: stored?.wristTemperature ?? fresh.wristTemperature,
            wristTemperatureBaseline: stored?.wristTemperatureBaseline ?? fresh.wristTemperatureBaseline,
            restingHeartRate: stored?.restingHeartRate ?? fresh.restingHeartRate
        )
    }

    /// The stored snapshot completed from `fresh` for reading
    /// (`merge`), with this night's sleep HR in `fresh`; nil when neither
    /// holds a field. Readers that report a night's vitals use it, so a
    /// partial snapshot reads the same everywhere.
    static func completed(_ session: HRVSession, fresh: RecoveryVitals) -> RecoveryVitals? {
        let merged = merge(fresh: session.withSleepHeartRate(fresh), into: session)
        return merged.isEmpty ? nil : merged
    }

    /// Whether the stored snapshot lacks a field `merge` could fill: a merge
    /// of a reading with every field present would add one.
    static func lacksFillableField(_ session: HRVSession) -> Bool {
        let everyField = RecoveryVitals(
            respiratoryRate: 0, respiratoryRateBaseline: 0, oxygenSaturation: 0, oxygenSaturationMin: 0,
            wristTemperature: 0, wristTemperatureBaseline: 0, restingHeartRate: 0
        )
        return fieldCount(merge(fresh: everyField, into: session)) > fieldCount(session.vitalsSnapshot)
    }

    /// Every field a merge can fill counts, baselines and the SpO₂ minimum
    /// included, so a merge that adds only those is persisted too.
    static func fieldCount(_ v: RecoveryVitals?) -> Int {
        guard let v else { return 0 }
        let fields: [Double?] = [
            v.respiratoryRate, v.respiratoryRateBaseline, v.oxygenSaturation, v.oxygenSaturationMin,
            v.wristTemperature, v.wristTemperatureBaseline, v.restingHeartRate
        ]
        return fields.count { $0 != nil }
    }

    private static func fillsSpO2(_ session: HRVSession) -> Bool {
        session.recoveryScore == nil || session.scoreBreakdown != nil
    }
}
