import Foundation

/// One-shot fill of `WorkoutMetadata.metLoad` on the workouts saved before it
/// was stored: the same METs load the load already read from their rows
/// (`computedMETLoad`), stored once so it reads the same where a row's METs
/// are left out, on another device that pulls the workout and for a
/// provider that may train on its input. Not a rescore: the number is the
/// one this device already counted. Each filled workout is marked for
/// upload, so iCloud carries it.
///
/// Runs only on a copy that holds its rows' readings
/// (`WorkoutMetadata.holdsMETLoadReadings`): a copy pulled from iCloud by a
/// device that never held the workout has the pedometer rows' METs left out,
/// and keeps reading its load as before until the device that recorded it
/// uploads the stored number. A workout that already has one is left alone.
///
/// The scan is stamped done (`doneKey`) only when every workout was read and
/// every fill written; one that could not be for now (the device locked, the
/// disk full: `ArchiveAccessFailure.mayClear`) leaves it for the next launch.
@MainActor
enum WorkoutMETLoadBackfill {
    /// Set once every workout has been checked.
    nonisolated static let doneKey = "FlowRecovery.workoutMETLoadBackfill.v1.done"

    /// What filling one workout did.
    enum Outcome: Equatable, Sendable {
        case filled
        case unchanged
        /// It could not be read or written, for a reason that may clear.
        case failedForNow
        /// It can never be read or written as it is.
        case failedForGood
    }

    /// Fill every workout once; safe to call on every launch.
    static func runIfNeeded(archive: SessionArchive, defaults: UserDefaults = .standard) async {
        guard !defaults.bool(forKey: doneKey) else { return }
        let ids = archive.store.entries.filter { $0.sessionType == .workout }.map(\.sessionId)
        let outcomes = await Task.detached(priority: .utility) { ids.map { fill($0, in: archive) } }.value
        let filled = outcomes.filter { $0 == .filled }.count
        guard !outcomes.contains(.failedForNow) else {
            debugLog("[WorkoutMETLoadBackfill] \(filled) of \(ids.count) workouts filled; some could not be read for now — the next launch tries again", level: .warning)
            return
        }
        defaults.set(true, forKey: doneKey)
        debugLog("[WorkoutMETLoadBackfill] \(filled) of \(ids.count) workouts given their stored METs load")
    }

    /// Stores the METs load on one archived workout, under the archive's
    /// lock, when it has none and holds the readings it is worked out from.
    nonisolated static func fill(_ id: UUID, in archive: SessionArchive) -> Outcome {
        do {
            let wrote = try archive.updateIfChanged(id) { storeMETLoad(on: &$0) }
            return wrote ? .filled : .unchanged
        } catch SessionArchive.ArchiveError.fileNotFound {
            return .unchanged
        } catch {
            debugLog("[WorkoutMETLoadBackfill] \(id.uuidString.prefix(8)) not filled: \(error.localizedDescription)", level: .warning)
            return ArchiveAccessFailure.mayClear(error) ? .failedForNow : .failedForGood
        }
    }

    /// Stores the METs load on `session` when it has none and holds the
    /// readings it is worked out from; false when there is nothing to store.
    nonisolated static func storeMETLoad(on session: inout HRVSession) -> Bool {
        guard var metadata = session.workoutMetadata, metadata.metLoad == nil, metadata.holdsMETLoadReadings,
              metadata.computedMETLoad != nil else { return false }
        metadata.storeMETLoad()
        session.workoutMetadata = metadata
        return true
    }
}
