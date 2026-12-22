import Foundation

// MARK: - Profile figures of a pulled workout

extension SessionReanalysisCoordinator {
    /// Queues `sessionIds` (`pulledFigures`) and works out
    /// again, for up to `maxPerCycle` queued workouts, the zones, max heart
    /// rate and energy the iCloud upload left out
    /// (`WorkoutProfileFiguresRestore`). Runs with each pass of the pulled
    /// sessions' Health backfill: after a pull, at launch and on each
    /// unlock. A workout still waiting for this device's profile, for Apple
    /// Health or for a readable archive stays queued, so a birthday entered
    /// later is used on the next pass. A pass reads at most
    /// `readsPerRestore` times as many archived copies as it may restore, so
    /// sessions that need nothing (nights, workouts the upload kept whole)
    /// leave the queue without using a restore's place, and a long queue of
    /// waiting workouts costs a bounded number of reads.
    func restoreFiguresOfPulledWorkouts(_ sessionIds: [UUID], maxPerCycle: Int = 10) async {
        let queue = pulledFigures.adding(sessionIds)
        guard !queue.isEmpty, !isRestoringPulledFigures else { return }
        isRestoringPulledFigures = true
        defer { isRestoringPulledFigures = false }
        var pass = FiguresPass(settings: scoring.settingsManager.settings)
        for sessionId in queue.prefix(maxPerCycle * Self.readsPerRestore) where pass.restores < maxPerCycle {
            await restorePulledWorkoutFigures(sessionId, pass: &pass)
        }
        pulledFigures.removing(pass.settled)
        pulledFigures.deferring(pass.waiting)
        if pass.wroteAny { archiveSignal.notifyChanged() }
    }

    /// Archived copies a pass may read for each restore it may make.
    static let readsPerRestore = 5

    /// One pass's settings, its Apple Health body-mass answer (read at
    /// most once a pass) and what it did with each workout.
    struct FiguresPass {
        let settings: UserSettings
        /// Nil until read; then Apple Health's answer, nil inside when it
        /// went unanswered.
        var bodyMass: [VO2DatedValue]??
        var restores = 0
        var settled: Set<UUID> = []
        var waiting: [UUID] = []
        var wroteAny = false

        init(settings: UserSettings) {
            self.settings = settings
        }

        /// Notes `sessionId` as settled, or as waiting for a later pass.
        mutating func record(_ sessionId: UUID, settled isSettled: Bool) {
            if isSettled { settled.insert(sessionId) } else { waiting.append(sessionId) }
        }
    }

    /// Settles, keeps waiting or restores one queued workout, on the
    /// archived copy as it is now. Not uploaded again: the upload leaves the
    /// figures out once more. Waiting while this device's settings hold no
    /// max heart rate or birthday, Apple Health's body mass went unanswered,
    /// the archive could not be read, or the write failed.
    func restorePulledWorkoutFigures(_ sessionId: UUID, pass: inout FiguresPass) async {
        switch WorkoutProfileFiguresRestore.step(for: await archivedSession(sessionId), settings: pass.settings) {
        case .settled: pass.record(sessionId, settled: true)
        case .waiting: pass.record(sessionId, settled: false)
        case let .restore(session):
            pass.restores += 1
            let settled = await restore(session, pass: &pass)
            pass.record(sessionId, settled: settled)
        }
    }

    /// Restores `session`'s figures; true when nothing is left to wait for.
    private func restore(_ session: HRVSession, pass: inout FiguresPass) async -> Bool {
        let needsEnergy = WorkoutProfileFiguresRestore.needsEnergy(session)
        let zonesCanRestore = WorkoutProfileFiguresRestore.needsZones(session) && WorkoutProfileFiguresRestore.hasProfile(pass.settings)
        let weight = needsEnergy ? await savedWeight(for: session, pass: &pass) : nil
        guard zonesCanRestore || weight != nil else { return false }
        guard let written = writeProfileFigures(session.id, settings: pass.settings, weight: weight) else { return false }
        pass.wroteAny = pass.wroteAny || written.wrote
        return written.zones != .waitingForProfile && (!needsEnergy || weight != nil)
    }

    /// The archived workout, read off the main actor.
    private func archivedSession(_ sessionId: UUID) async -> ArchivedSessionRead {
        let archiveRef = archive
        return await Task.detached {
            ArchivedSessionRead.read(sessionId, from: archiveRef, caller: "PulledWorkoutFigures")
        }.value
    }

    /// Restores the figures on the archived copy as it is now; nil when the
    /// write failed.
    private func writeProfileFigures(
        _ sessionId: UUID, settings: UserSettings, weight: BodyWeightInEffect.SavedWeight?
    ) -> (zones: WorkoutProfileFiguresRestore.ZonesOutcome, wrote: Bool)? {
        var zones = WorkoutProfileFiguresRestore.ZonesOutcome.notNeeded
        let wrote: Bool
        do {
            wrote = try archive.updateIfChanged(sessionId, requestingReupload: false) {
                Self.restoreProfileFigures(on: &$0, settings: settings, weight: weight, zones: &zones)
            }
        } catch {
            debugLog("[PulledWorkoutFigures] write failed for \(sessionId.uuidString.prefix(8)): \(error.localizedDescription)", level: .warning)
            return nil
        }
        if wrote { debugLog("[PulledWorkoutFigures] worked out the profile figures of pulled workout \(sessionId.uuidString.prefix(8)) again") }
        return (zones, wrote)
    }

    /// The zones, then the energy at `weight` when one was read; true when
    /// either changed the copy.
    private static func restoreProfileFigures(
        on session: inout HRVSession, settings: UserSettings, weight: BodyWeightInEffect.SavedWeight?,
        zones: inout WorkoutProfileFiguresRestore.ZonesOutcome
    ) -> Bool {
        zones = WorkoutProfileFiguresRestore.restoreZones(on: &session, settings: settings)
        let energy = weight.map { WorkoutProfileFiguresRestore.restoreEnergy($0, on: &session) } ?? false
        return zones == .restored || energy
    }

    /// The weight the workout is saved at on this device, picked from the
    /// lists Stop picks from (`WorkoutEnergyWriteBack`): the Settings
    /// weights, the current one dated now when the VO2max estimate has not
    /// dated it (dating it on an older workout's start would put today's
    /// weight on it), else Apple Health's body-mass history. Nil when Apple
    /// Health was needed and did not answer.
    private func savedWeight(for session: HRVSession, pass: inout FiguresPass) async -> BodyWeightInEffect.SavedWeight? {
        let settingsWeights = WorkoutEnergyWriteBack.settingsWeights(pass.settings, datingCurrentOn: Date())
        guard settingsWeights.isEmpty else {
            return BodyWeightInEffect.savedWeight(on: session.startDate, settings: settingsWeights, appleHealth: [])
        }
        if pass.bodyMass == nil { pass.bodyMass = .some(await bodyMass.bodyMassHistory()) }
        return BodyWeightInEffect.savedWeight(on: session.startDate, settings: [], appleHealth: pass.bodyMass ?? nil)
    }
}
