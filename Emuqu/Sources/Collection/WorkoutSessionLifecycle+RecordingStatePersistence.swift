// Writing the recording state off the main actor, so a relaunch can resume
// the workout.

import CoreMotion
import Foundation
import UIKit

extension WorkoutSessionLifecycle {
    /// start() — off-main PersistedRecordingState save for crash recovery.
    ///
    /// Persist recording state so a crash / force-quit / iOS kill can be
    /// recovered on next launch via SessionRecoveryService. The raw RR
    /// points written by incrementalBackupTick (below) are the actual
    /// recovery source; this record just tells the recovery service
    /// "hey, there's a workout that didn't finish cleanly".
    ///
    /// Runs off-main. `UserDefaults.standard.set` is
    /// documented as fast but in practice IPCs into `cfprefsd` and CAN
    /// stall the calling thread for seconds under daemon contention.
    /// Persistence completes within ~50 ms
    /// of phase=.recording on the background queue, which is fine for
    /// crash recovery (we only need the record on disk before iOS
    /// SIGKILLs, not synchronously in the start path).
    ///
    /// The save and the archive's clear (`retireRedundantBackups`) run in
    /// order on `recordingStateQueue`, so a slow save can never land after
    /// the clear and leave a record for a workout already in history. The
    /// key is shared with RRCollector's overnight and quick recordings, which
    /// a `.watch` or `.none` workout can run beside: their record is left in
    /// place, not overwritten, and this workout's raw backup stays
    /// recoverable without it.
    func persistRecordingStateOffMain(session: HRVSession, startDate: Date, sport: Sport) {
        let state = PersistedRecordingState(
            sessionId: session.id,
            startTime: startDate,
            sessionType: .workout,
            phase: "workout:\(sport.rawValue)",
            useDeviceInternalBackup: nil
        )
        Self.recordingStateQueue.async {
            if let held = PersistedRecordingState.load(), held.sessionType != .workout {
                debugLog("[Recorder.start] PersistedRecordingState holds a \(held.sessionType.rawValue) recording — leaving it in place")
                return
            }
            let t0 = Date()
            PersistedRecordingState.save(state)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            if ms > 50 {
                debugLog("[Recorder.start] PersistedRecordingState.save took \(ms)ms (off-main)")
            }
        }
    }

    /// Serial queue for this recorder's `PersistedRecordingState` save and
    /// clear, off the main thread (both IPC into `cfprefsd`).
    static let recordingStateQueue = DispatchQueue(label: "WorkoutRecorder.persistedRecordingState", qos: .utility)
}
