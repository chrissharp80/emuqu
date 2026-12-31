// The recovered-workout review card: trimming the workout at a chosen end,
// discarding it, marking it reviewed, and surfacing one still unreviewed.

import CoreLocation
import Foundation

extension SessionRecoveryCoordinator {
    /// Re-finalize a workout at a user-chosen end (seconds from start on the
    /// wall clock) — the review/trim card's Save. Its archived beats are
    /// clipped there, and WorkoutRecoveryService cuts its track, samples and
    /// pauses there too and recomputes every figure from what is kept, so a
    /// workout with no heart rate is trimmed like any other; no strap re-pull
    /// is needed (the merged data is in the archived session).
    ///
    /// A session no longer in the archive has nothing to trim: the card
    /// closes and it is marked reviewed, so it does not come back. An archived
    /// session that cannot be read, or a rebuild that fails, keeps nothing or
    /// is not archived, leaves the card up and the session unreviewed, so the
    /// trim can be saved again instead of being dropped.
    ///
    /// True when the card closed; false when it stays up because nothing was
    /// saved, so the card can say so.
    ///
    /// When a strap recording made during the workout is marked saved
    /// (`StrapDownloadLedger.savedRecordingStarted`), the beats the trim cuts
    /// are written first as a backup (`RawRRBackup.keepDroppedBeats`): the
    /// next arming may clear the strap's copy of them. A trim whose backup
    /// fails is not made. With no such recording the cut is the user's own
    /// choice and nothing is written. A rebuild that
    /// then fails discards that backup, since the archive still holds those
    /// beats, so a retry does not leave a second copy.
    @discardableResult
    func retrimRecoveredWorkout(sessionId: UUID, endSec: Double) async -> Bool {
        guard archive.store.exists(sessionId) else {
            closeRecoveredWorkoutReview(sessionId)
            return true
        }
        guard let cut = archivedBeats(of: sessionId, upTo: endSec) else { return false }
        let tail = keepStrapBeatsTheTrimCuts(cut, of: sessionId)
        guard tail.isOnDisk else { return false }
        guard await rebuildTrimmed(sessionId, keeping: cut.kept, endSec: endSec) else {
            discardTrimTail(tail)
            return false
        }
        archiveSignal.notifyChanged()
        closeRecoveredWorkoutReview(sessionId)
        return true
    }

    /// The trim's rebuild; true once it is archived.
    private func rebuildTrimmed(_ sessionId: UUID, keeping kept: [RRPoint], endSec: Double) async -> Bool {
        let outcome = await WorkoutRecoveryService.recover(
            sessionId: sessionId, reason: .appCrashed,
            archive: archive, rawBackup: rawBackup, cloudSyncManager: cloudSyncManager,
            workoutTrackBackup: services.workoutTrackBackup, savedRouteStore: services.savedRouteStore, settingsManager: settingsManager,
            overrideRRPoints: kept,
            discardBackupsOnAccept: true, // user confirmed — safe to clean up
            overrideEndSec: endSec
        )
        guard let outcome, outcome.wasArchived else {
            debugLog("[Recovery] Trim of recovered workout \(sessionId.uuidString.prefix(8)) failed — keeping the review card", level: .error)
            return false
        }
        return true
    }

    /// The trim's cut, kept as a backup only when the strap's copy of it may
    /// be cleared: a recording begun during the workout is marked saved.
    private func keepStrapBeatsTheTrimCuts(_ cut: TrimCut, of workoutId: UUID) -> RawRRBackup.DroppedBeatsBackup {
        let ledger = strapRecorder.device.downloadLedger
        guard ledger.savedRecordingStarted(from: cut.workoutStart, through: cut.workoutEnd) else { return .noneDropped }
        return rawBackup.keepDroppedBeats(cut.dropped, leftOutOf: workoutId, workoutStart: cut.workoutStart, deviceId: nil)
    }

    /// Removes the tail backup of a trim whose rebuild failed. A discard that
    /// fails is logged: it leaves one duplicate row in Lost Sessions, no
    /// lost beats.
    private func discardTrimTail(_ tail: RawRRBackup.DroppedBeatsBackup) {
        guard case let .kept(id) = tail else { return }
        do {
            try rawBackup.discardBackup(id)
        } catch {
            debugLog("[Recovery] Could not discard the trim's tail backup \(id.uuidString.prefix(8)) after the rebuild failed: \(error)", level: .warning)
        }
    }

    /// The beats a trim at `endSec` keeps, and exactly the ones it cuts.
    struct TrimCut {
        let kept: [RRPoint]
        let dropped: [RRPoint]
        /// The workout's start, which `t_ms` counts from.
        let workoutStart: Date
        /// The archived workout's end, before the trim.
        let workoutEnd: Date
    }

    /// `endSec` is on the wall clock, as the trim card shows the workout, so
    /// the beats are cut on it too, by the test
    /// `WorkoutAnalyzer.rrPoints(_:endingAt:sessionStart:)` makes: their own
    /// clock stands still through a strap dropout. Each beat lands on one
    /// side, so none is split or kept twice.
    static func trimCut(_ points: [RRPoint], atSec endSec: Double, sessionStart: Date, sessionEnd: Date) -> TrimCut {
        let endMs = Int64((sessionStart.addingTimeInterval(endSec).timeIntervalSince(sessionStart) * 1000).rounded())
        let timed = Array(zip(points, WorkoutAnalyzer.gapCorrectedOffsetsMs(points)))
        return TrimCut(
            kept: timed.filter { $0.1 <= endMs }.map(\.0),
            dropped: timed.filter { $0.1 > endMs }.map(\.0),
            workoutStart: sessionStart, workoutEnd: sessionEnd
        )
    }

    /// The archived workout's beats cut at `endSec` (`trimCut`); none kept or
    /// cut for a workout with no beats. Nil (logged) when the archive could
    /// not read it or no longer holds it, so the card stays up.
    private func archivedBeats(of sessionId: UUID, upTo endSec: Double) -> TrimCut? {
        do {
            guard let session = try archive.retrieve(sessionId) else {
                debugLog("[Recovery] Recovered workout \(sessionId.uuidString.prefix(8)) left the archive while being trimmed — keeping the review card", level: .warning)
                return nil
            }
            return Self.trimCut(
                session.rrSeries?.points ?? [], atSec: endSec, sessionStart: session.startDate, sessionEnd: session.endDate ?? session.startDate
            )
        } catch {
            debugLog("[Recovery] Could not read recovered workout \(sessionId.uuidString.prefix(8)) to trim it — keeping the review card: \(error)", level: .error)
            return nil
        }
    }

    /// The session is marked reviewed, so its card does not come back, and
    /// the card closes.
    private func closeRecoveredWorkoutReview(_ sessionId: UUID) {
        Self.markRecoveredWorkoutReviewed(sessionId)
        morningCoordination.recoveredWorkoutReview = nil
    }

    /// Discard a recovered workout the user rejected from the review card.
    /// Deletes the archived session; the on-disk RR backup survives (marked
    /// archived), so it can still be re-recovered from Lost Sessions if the
    /// user changes their mind. True when it was deleted and the card closed.
    @discardableResult
    func discardRecoveredWorkout(sessionId: UUID) -> Bool {
        // A failed delete keeps the card up and the session unreviewed, so
        // the rejected workout is not left in the archive looking accepted
        // and Discard can be tapped again. The RR backup is kept either way.
        guard attempt("recoveredWorkout.discard", { try archive.delete(sessionId) }) != nil else { return false }
        archiveSignal.notifyChanged()
        closeRecoveredWorkoutReview(sessionId)
        return true
    }

    private static let reviewedRecoveredKey = "reviewedRecoveredWorkoutIds"

    static func markRecoveredWorkoutReviewed(_ sessionId: UUID) {
        var reviewed = UserDefaults.standard.stringArray(forKey: reviewedRecoveredKey) ?? []
        guard !reviewed.contains(sessionId.uuidString) else { return }
        reviewed.append(sessionId.uuidString)
        if reviewed.count > 50 { reviewed = Array(reviewed.suffix(50)) }
        UserDefaults.standard.set(reviewed, forKey: reviewedRecoveredKey)
    }

    /// Surface the review/trim card for an ALREADY-archived recovered workout
    /// the user hasn't confirmed yet (e.g. a session a prior recovery archived
    /// silently with a wrong, over-long duration). Targets recovered sessions
    /// (those carry `partialDataReason`) from the last 48h. Lets the user trim
    /// an existing bad session — they don't have to hunt for a control.
    func surfaceExistingRecoveredWorkoutForReview() {
        guard morningCoordination.recoveredWorkoutReview == nil else { return }
        let reviewed = Set(UserDefaults.standard.stringArray(forKey: Self.reviewedRecoveredKey) ?? [])
        let cutoff = Date().addingTimeInterval(-48 * 60 * 60)
        let candidates = archive.store.entries
            .filter { $0.sessionType == .workout && $0.date >= cutoff }
            .sorted { $0.date > $1.date }
        for entry in candidates {
            if reviewed.contains(entry.sessionId.uuidString) { continue }
            guard let session = archive.retrieveOrLog(entry.sessionId),
                  session.workoutMetadata?.partialDataReason != nil else { continue }
            morningCoordination.recoveredWorkoutReview = SessionRecoveryMath.makeRecoveredWorkoutReview(from: session)
            break
        }
    }
}
