import Foundation

/// The beats a workout's trim or window cut left out of what it saved.
///
/// A strap recording is marked saved once its workout is saved
/// (`StrapRecordingCoordinator.noteSaved`, `noteDownloadsSaved`), and the
/// next arming then clears it from the strap. Beats the save left out (a
/// trailing rest the recovery trimmed, a tail the user trimmed on the review
/// card, strap beats after a stop dated before the download) would be lost
/// with it, so they are written here first.
extension RawRRBackup {
    /// Where the left-out beats went.
    enum DroppedBeatsBackup: Equatable {
        /// Nothing was left out; nothing was written.
        case noneDropped
        /// Written as the backup with this id.
        case kept(UUID)
        /// The write failed (logged).
        case failed

        /// Every left-out beat is on disk: none was left out, or the backup
        /// was written.
        var isOnDisk: Bool { self != .failed }
    }

    /// Writes `dropped` as a plain Lost Sessions backup under a new id, dated
    /// at the workout's start: the beats keep their workout-relative `t_ms`,
    /// so each sits at its real time. It is not noted as a strap rescue
    /// (`IdLedger.strapRescues`), so it is never folded into a night. It is
    /// marked as left out of `workoutId` (`BackupIndex.leftOutOf`), so it
    /// never stands for another strap recording being saved.
    func keepDroppedBeats(
        _ dropped: [RRPoint], leftOutOf workoutId: UUID, workoutStart: Date, deviceId: String?
    ) -> DroppedBeatsBackup {
        guard !dropped.isEmpty else { return .noneDropped }
        let id = UUID()
        do {
            try backup(points: dropped, sessionId: id, deviceId: deviceId, captureDate: workoutStart, leftOutOf: workoutId)
        } catch {
            debugLog("[Recovery] Could not keep \(dropped.count) beats the workout left out (trim/window): \(error)", level: .error)
            return .failed
        }
        debugLog("[Recovery] Kept \(dropped.count) beats the workout left out (trim/window) as backup \(id.uuidString.prefix(8))", level: .info)
        return .kept(id)
    }
}
