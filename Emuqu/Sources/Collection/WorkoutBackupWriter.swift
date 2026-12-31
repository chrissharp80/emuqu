import Foundation

/// The one writer of a live workout's crash backups: the raw-RR append and
/// its iCloud copy, the track, sample and sensor streams, the pause events,
/// and, once the session is saved or left unsaved, the raw backup's archived
/// mark and the track's discard. Jobs run one at a time in
/// the order they were queued, on one task that lives as long as the
/// ticker, so an older snapshot never lands after a newer one and a discard
/// never runs ahead of an append queued before it. The iCloud copy of the
/// beats is the one step not in that order: it waits on the network, so it
/// is sent on its own task once the beats are on disk. Each outcome comes back
/// on the main actor (`onOutcome`), so a stream is marked backed up only
/// once its write landed. The backups write through their own serial queues
/// (`appendQueue.sync`), which blocks this one task while a write runs.
@MainActor
final class WorkoutBackupWriter {
    struct RawBeats: Sendable {
        let points: [RRPoint]
        let sessionId: UUID
        let deviceId: String?
        let captureDate: Date
    }

    struct TrackRows: Sendable {
        let sessionId: UUID
        let sport: Sport
        let startDate: Date
        let fixes: [WorkoutTrackBackup.PersistedFix]
        let samples: [WorkoutSample]
        let healthKitHROffsets: [Int]
        /// The rows whose distance or pace the pedometer measured.
        var pedometerOffsets: [Int] = []
        let baro: [WorkoutTrackBackup.PersistedBaro]
        let sensorFixes: [WorkoutTrackBackup.PersistedFix]
        let sensorBarometer: [WorkoutTrackBackup.PersistedBaro]
    }

    enum Job: Sendable {
        case rawBeats(RawBeats)
        case track(TrackRows)
        case pauses(sessionId: UUID, events: [PauseTimeline.Event])
        /// After a save: the track backup goes, when `coveredBy` holds every
        /// row (`WorkoutTrackBackup.discard(_:ifCoveredBy:trackReplaced:)`),
        /// or as it is when nil (a workout the user did not keep).
        case discardTrack(sessionId: UUID, coveredBy: HRVSession?)
        /// After a save or an unsaved stop: the raw-RR backup is marked
        /// archived, behind the appends queued before it, so a late first
        /// append cannot write the row back unarchived.
        case markRawArchived(UUID)
        /// Resumes once every job queued before it has run.
        case barrier(CheckedContinuation<Void, Never>)
    }

    enum Outcome: Sendable, Equatable {
        case rawBeats
        case track
        case pauses(sessionId: UUID, count: Int, onDisk: Bool)
    }

    /// Where the jobs write.
    struct Targets: Sendable {
        let rawBackup: RawRRBackup
        let trackBackup: WorkoutTrackBackup
        let cloudSyncManager: CloudKitSyncManager
    }

    private let continuation: AsyncStream<Job>.Continuation

    init(targets: Targets, onOutcome: @escaping @MainActor @Sendable (Outcome) -> Void) {
        let (stream, continuation) = AsyncStream<Job>.makeStream()
        self.continuation = continuation
        Task.detached(priority: .utility) { await Self.consume(stream, on: targets, onOutcome: onOutcome) }
    }

    /// Runs each job as it arrives, until the stream finishes (`deinit`).
    nonisolated private static func consume(
        _ stream: AsyncStream<Job>, on targets: Targets, onOutcome: @escaping @MainActor @Sendable (Outcome) -> Void
    ) async {
        for await job in stream {
            guard let outcome = perform(job, on: targets) else { continue }
            await onOutcome(outcome)
        }
    }

    deinit {
        continuation.finish()
    }

    func enqueue(_ job: Job) {
        continuation.yield(job)
    }

    /// Returns once every job queued before the call has run.
    func drained() async {
        await withCheckedContinuation { continuation.yield(.barrier($0)) }
    }

    nonisolated private static func perform(_ job: Job, on targets: Targets) -> Outcome? {
        switch job {
        case let .rawBeats(beats):
            writeRawBeats(beats, on: targets)
            return .rawBeats
        case let .track(rows):
            writeTrack(rows, to: targets.trackBackup)
            return .track
        case let .pauses(sessionId, events):
            let onDisk = targets.trackBackup.appendPauses(sessionId: sessionId, events: events)
            return .pauses(sessionId: sessionId, count: events.count, onDisk: onDisk)
        case let .discardTrack(sessionId, coveredBy):
            discard(sessionId, coveredBy: coveredBy, from: targets.trackBackup)
            return nil
        case let .markRawArchived(sessionId):
            targets.rawBackup.markAsArchived(sessionId)
            return nil
        case let .barrier(waiter):
            waiter.resume()
            return nil
        }
    }

    /// The new beats appended to the raw-RR backup; their iCloud copy only
    /// once they are on disk, sent on its own task so a slow network never
    /// holds the disk writes queued behind it.
    nonisolated private static func writeRawBeats(_ beats: RawBeats, on targets: Targets) {
        guard targets.rawBackup.incrementalBackup(
            points: beats.points, sessionId: beats.sessionId, deviceId: beats.deviceId, captureDate: beats.captureDate
        ) else { return }
        let cloudSyncManager = targets.cloudSyncManager
        Task {
            await cloudSyncManager.uploadLiveBackup(
                sessionId: beats.sessionId, points: beats.points, recordingStart: beats.captureDate, deviceId: beats.deviceId
            )
        }
    }

    nonisolated private static func writeTrack(_ rows: TrackRows, to trackBackup: WorkoutTrackBackup) {
        trackBackup.appendIncremental(
            sessionId: rows.sessionId, sport: rows.sport, startDate: rows.startDate, track: rows.fixes,
            samples: rows.samples, healthKitHROffsets: rows.healthKitHROffsets, pedometerOffsets: rows.pedometerOffsets,
            barometricSamples: rows.baro
        )
        trackBackup.appendSensorStreams(sessionId: rows.sessionId, fixes: rows.sensorFixes, barometer: rows.sensorBarometer)
    }

    nonisolated private static func discard(_ sessionId: UUID, coveredBy session: HRVSession?, from trackBackup: WorkoutTrackBackup) {
        guard let session else {
            trackBackup.discard(sessionId)
            return
        }
        trackBackup.discard(sessionId, ifCoveredBy: session)
    }
}
