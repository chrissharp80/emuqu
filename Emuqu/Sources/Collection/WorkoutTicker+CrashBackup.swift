// What a tick writes so a crash loses nothing: the incremental RR backup,
// pause events and the track, and the writer's outcome.

import AudioToolbox
import AVFoundation
import Combine
import CoreLocation
import Foundation
import UIKit

extension WorkoutTicker {
    /// Tick stage — the raw-RR backup and its iCloud copy, queued on the
    /// backup writer only when the backup is due
    /// (`RawRRBackup.isIncrementalBackupDue`, about once a minute) and no
    /// earlier one is still queued, so the buffer is copied for a write that
    /// happens, not every second; then the track
    /// (`persistWorkoutTrackIfChanged`). The writer runs off the main actor,
    /// so the ticker never blocks on disk I/O.
    func runIncrementalBackup(buffer: [RRPoint]) {
        guard let session = lifecycle.currentSession else { return }
        queueRawBeatsIfDue(buffer: buffer, session: session)
        persistWorkoutTrackIfChanged(session: session, sessionId: session.id)
    }

    private func queueRawBeatsIfDue(buffer: [RRPoint], session: HRVSession) {
        guard !buffer.isEmpty, !capture.rawBeatsBackupInFlight,
              core.rawBackup.isIncrementalBackupDue(sessionId: session.id) else { return }
        capture.rawBeatsBackupInFlight = true
        backupWriter.enqueue(.rawBeats(.init(
            points: buffer, sessionId: session.id, deviceId: core.strapLink.connectedDeviceId, captureDate: session.startDate
        )))
    }

    /// Tick stage: the pause and resume events into the crash backup, when
    /// one was added since the last write that landed. Apart from the track
    /// watermark, which skips while paused: a pause is written as it begins,
    /// so a workout lost while paused still knows it was paused. A failed
    /// write is tried again after `WorkoutConstants.failedBackupWriteRetrySec`.
    private func persistPauseEventsIfChanged(sessionId: UUID) {
        let events = lifecycle.pauseTimeline.events
        guard capture.pauseEventsBackedUp[sessionId] != events.count, !capture.pauseBackupInFlight,
              (capture.pauseBackupRetryAt ?? .distantPast) <= Date() else { return }
        capture.pauseBackupInFlight = true
        backupWriter.enqueue(.pauses(sessionId: sessionId, events: events))
    }

    /// A queued backup job ran: its stream may be queued again, and pause
    /// events count as backed up only once they are on disk.
    func noteBackupOutcome(_ outcome: WorkoutBackupWriter.Outcome) {
        switch outcome {
        case .rawBeats:
            capture.rawBeatsBackupInFlight = false
        case .track:
            capture.trackBackupInFlight = false
        case let .pauses(sessionId, count, onDisk):
            capture.pauseBackupInFlight = false
            capture.pauseBackupRetryAt = onDisk ? nil : Date().addingTimeInterval(WorkoutConstants.failedBackupWriteRetrySec)
            if onDisk { capture.pauseEventsBackedUp = [sessionId: count] }
        }
    }

    /// Tick stage — GPS/baro/samples track persistence with the no-new-work skip.
    ///
    /// Workout-side persistence: GPS fixes, per-tick samples, and
    /// barometric altitude. Every tick — the per-stream cursor in
    /// `WorkoutTrackBackup` short-circuits no-op writes, so most
    /// ticks do nothing on disk. Crash mid-workout = the recovery
    /// path can rebuild a real workout (route, distance, splits,
    /// elevation) instead of just an HR-only fragment.
    ///
    /// Skip the whole `.map` snapshot if no new
    /// fixes / samples / baro entries arrived since the last
    /// snapshot. The internal cursor still protects the disk path,
    /// but the allocation churn from copying the whole growing
    /// array every tick (`.map` materializes a new array of the
    /// SAME size, not the delta) is wasted CPU + memory.
    ///
    /// While recording, a sample row lands every unpaused second, and the
    /// sensor trace keeps growing while paused, so the watermark rarely
    /// skips; the track and barometer rows are therefore extended
    /// incrementally rather than re-mapped each tick.
    ///
    /// The samples mark is the newest row's `offsetSec`, not the row count:
    /// past 12 h `capWorkoutSampleMemory` drops a row for each one added, so
    /// the count stops changing while new rows still need backing up.
    private func persistWorkoutTrackIfChanged(session: HRVSession, sessionId: UUID) {
        persistPauseEventsIfChanged(sessionId: sessionId)
        let location = sensors.startedLocation
        // The watermark advances only when a job is queued, so rows that
        // arrive while one is in flight go with the next.
        guard !capture.trackBackupInFlight, capture.trackBackupWatermark.advanceIfChanged(
            trackCount: location?.track.count ?? 0,
            baroCount: location?.barometricSamples.count ?? 0,
            samplesCount: capture.workoutSamples.last?.offsetSec ?? 0,
            sensorCount: (location?.sensorFixes.count ?? 0) + (location?.sensorBarometer.count ?? 0)
        ) else { return }
        appendTrackSnapshot(session: session, sessionId: sessionId)
    }

    /// Conversion to value types is done on the MainActor so the writer
    /// only sees `Sendable` payloads — `CLLocation` is non-Sendable in
    /// Swift 6. The rows are kept on the capture and extended by what
    /// arrived since the last snapshot (`TrackBackupRows`), not re-mapped
    /// whole each tick.
    private func appendTrackSnapshot(session: HRVSession, sessionId: UUID) {
        let location = sensors.startedLocation
        capture.trackBackupRows.sync(sessionId: sessionId, track: location?.track ?? [], baro: location?.barometricSamples ?? [])
        capture.trackBackupInFlight = true
        backupWriter.enqueue(.track(.init(
            sessionId: sessionId, sport: session.sport ?? .run, startDate: lifecycle.sessionStartDate ?? session.startDate,
            fixes: capture.trackBackupRows.fixes, samples: capture.workoutSamples, healthKitHROffsets: capture.wristHROffsets,
            pedometerOffsets: capture.pedometerOffsets, baro: capture.trackBackupRows.baro,
            sensorFixes: location?.sensorFixes ?? [], sensorBarometer: location?.sensorBarometer ?? []
        )))
    }
}
