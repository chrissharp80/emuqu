// Which sessions reach the baseline and how: the rebuild from the archive, the update
// after a night, the structural and admission rules, the stored data point, and the
// change callback.

import Foundation
import UIKit

extension BaselineTracker {
    /// Rebuild baseline from archived sessions when historical data is missing
    /// (e.g. after app reinstall where sessions were restored from CloudKit but
    /// the local HRVBaseline.json was lost).
    /// - Parameters:
    ///   - sessions: Completed sessions with analysis results, sorted oldest-first
    ///   - sleepSchedule: User's sleep schedule for morning reading detection
    ///
    /// Every session is merged under one hold of the lock, then the baseline
    /// is recalculated, published and written once, not once per session.
    func rebuildFromSessions(_ sessions: [HRVSession], sleepSchedule: SleepSchedule) {
        // Mirror the reliability gate enforced in `update(with:)` so the logged
        // rebuild count reflects what actually contributes, and restored
        // archives (post-CloudKit reinstall) don't silently re-admit the same
        // bad partials the live path rejects.
        let validSessions = sessions.filter(Self.isRebuildCandidate).sorted { $0.startDate < $1.startDate }
        guard !validSessions.isEmpty else {
            debugLog("[Baseline] Rebuild: No valid sessions to rebuild from")
            return
        }
        debugLog("[Baseline] Rebuilding from \(validSessions.count) archived sessions")
        defer { notifyIfChanged() }
        lock.lock()
        defer { lock.unlock() }
        lastSleepSchedule = sleepSchedule
        reloadAfterUnlock()
        let admitted = validSessions.map { merge($0, sleepSchedule: sleepSchedule) }
        if admitted.contains(true) { commitChanges() }
        debugLog("[Baseline] Rebuild complete: \(historicalData.count) data points, baseline: \(currentBaseline != nil ? "available" : "not yet established")")
    }

    /// Finished, analyzed, HRV-reliable overnight sessions.
    private static func isRebuildCandidate(_ session: HRVSession) -> Bool {
        session.state == .complete && session.sessionType == .overnight
            && session.analysisResult != nil && session.isReliableForHRVAggregates
    }

    /// Whether `session` can hold a night of the baseline: a rebuild
    /// candidate that also passes the structural gate and carries a measured
    /// SDNN, i.e. what `rebuildFromSessions` admits (`admitsToBaseline`).
    static func isBaselineCandidate(_ session: HRVSession) -> Bool {
        guard isRebuildCandidate(session), let result = session.analysisResult else { return false }
        return isStructurallySoundForBaseline(session: session, result: result) && !result.isEstimated(.sdnn)
    }

    /// RMSSD of the nights the recovery score's baseline holds for the night
    /// of `session`, rebuilt from `sessions`, oldest first: the sessions
    /// `rebuildFromSessions` admits (`isBaselineCandidate`), merged in start
    /// order one per night (`SleepSchedule.nightKey`) by the same replacement
    /// rule, from nights before `session`'s only, the most recent
    /// `recoveryWindowNights` of them — what
    /// `recoveryBaselineStats(excludingNightOf:sleepSchedule:)` reads. The
    /// daily report's baseline comes from here, so it counts the nights the
    /// score counts: a short window is left out, a split night counts once,
    /// and an earlier segment of the reported night is not a night before it.
    static func baselineRMSSDs(
        rebuiltFrom sessions: [HRVSession], beforeNightOf session: HRVSession, sleepSchedule: SleepSchedule
    ) -> [Double] {
        nights(rebuiltFrom: sessions, beforeNightOf: session, sleepSchedule: sleepSchedule)
            .suffix(recoveryWindowNights).map(\.rmssd)
    }

    /// Update baseline with new session data.
    /// Whether a session has enough structural signal to be admitted to the
    /// rolling baseline — a *different* question from whether it is worth
    /// showing the user, and deliberately answered differently.
    ///
    /// `isReliableForHRVAggregates` is derived from
    /// `hrvDataQuality`, and that classification is intentionally asymmetric:
    /// a short window whose RMSSD lands at or above baseline is still shown as
    /// a real reading (`SessionAcceptanceQualityTests` pins this deliberately,
    /// and for display it is the right call — the measurement is clean, just
    /// brief).
    ///
    /// For baseline admission that same asymmetry is actively harmful, because
    /// it is one-directional. Short windows carry the largest **positive**
    /// RMSSD sampling error, so admitting the above-baseline ones while
    /// rejecting the below-baseline ones lets in only the samples that raise
    /// `lnRmssdMean` and filters out the ones that would pull it back down.
    /// That mean anchors every future z-score, so the bias compounds: the
    /// baseline drifts upward, every later night scores lower against it, and
    /// the app reports declining recovery for a user whose physiology has not
    /// changed. It also could not self-correct, because the correcting samples
    /// are exactly the ones being excluded.
    ///
    /// Hence the split: **display stays asymmetric, aggregation is
    /// structural.** A four-minute window is not a baseline-quality
    /// measurement whichever side of the mean it happens to land on, and a
    /// night under overnight length is not one either: the display rule
    /// keeps the below-baseline short nights out, so admitting the others
    /// would let in only the short nights that raise the mean.
    static func isStructurallySoundForBaseline(
        session: HRVSession,
        result: HRVAnalysisResult
    ) -> Bool {
        let sessionEnd = session.endDate ?? session.startDate
        return isStructurallySound(result: result, sessionDuration: sessionEnd.timeIntervalSince(session.startDate))
    }

    /// Whether a reading can stand for a night in the baseline: the analysed
    /// span — the window, or the whole session when the analysis had none —
    /// reaches `forReliableWindowMs`, read as the insufficient-data rule
    /// (`SessionAcceptanceService.isInsufficientData`) reads it; the session
    /// reaches overnight length, organized recovery or not; and it is not a
    /// whole-recording analysis noisier than any window the selector accepts.
    static func isStructurallySound(result: HRVAnalysisResult, sessionDuration: TimeInterval) -> Bool {
        let spanMs = SessionAcceptanceService.analysedSpanMs(of: result, sessionDuration: sessionDuration)
        guard spanMs >= HRVConstants.MinimumDuration.forReliableWindowMs else { return false }
        guard !result.isNoisyWholeRecording else { return false }
        return sessionDuration >= HRVConstants.MinimumDuration.forOvernightSessionSeconds
    }

    /// - Parameters:
    ///   - session: Completed session with analysis results
    ///   - sleepSchedule: User's sleep schedule (provided by caller from SettingsManager)
    /// Only overnight readings contribute, one per night. A session already
    /// in the baseline (re-analysed, or its window re-picked by hand) takes
    /// its own reading's place whatever the replacement rule would say, and
    /// leaves the baseline when it no longer passes the gates (`merge`).
    /// The callback runs after the lock is released (`notifyIfChanged()`).
    func update(with session: HRVSession, sleepSchedule: SleepSchedule) {
        defer { notifyIfChanged() }
        lock.lock()
        defer { lock.unlock() }
        lastSleepSchedule = sleepSchedule
        reloadAfterUnlock()
        guard merge(session, sleepSchedule: sleepSchedule) else { return }
        commitChanges()
    }

    /// Drops the reading `session` put in the baseline before, then admits
    /// the session into its night's slot when it passes the gates. A newer
    /// analysis of the same session is not a rival for its night: it
    /// replaces the old reading outright, and one the gates now turn away
    /// (`.preSleep`, `.insufficient`, a window too short) takes the old
    /// reading out rather than leave a value the session no longer supports.
    /// False when nothing changed. Caller holds `lock`.
    private func merge(_ session: HRVSession, sleepSchedule: SleepSchedule) -> Bool {
        let storedBefore = historicalData.count
        historicalData.removeAll { Self.isReading($0, of: session) }
        let removedOwnReading = historicalData.count != storedBefore
        guard let result = session.analysisResult, admitsToBaseline(session, result: result) else {
            if removedOwnReading {
                debugLog("[Baseline] Removed the earlier reading of session \(session.id.uuidString.prefix(8)) — it no longer passes the baseline gates")
            }
            return removedOwnReading
        }
        Self.mergeIntoNight(Self.dataPoint(session: session, result: result), into: &historicalData, sleepSchedule: sleepSchedule)
        return true
    }

    /// Whether `point` is a reading of `session`: by session id, or, for a
    /// point saved before ids were recorded, by the session's start.
    static func isReading(_ point: BaselineDataPoint, of session: HRVSession) -> Bool {
        guard let id = point.sessionId else { return point.date == session.startDate }
        return id == session.id
    }

    /// Sorts and trims the stored nights, then recalculates and writes the
    /// baseline and marks it for the callback (`notifyIfChanged()`). Caller
    /// holds `lock`.
    func commitChanges() {
        historicalData.sort { $0.date < $1.date }
        if historicalData.count > Self.maxHistoricalPoints {
            historicalData = Array(historicalData.suffix(Self.maxHistoricalPoints))
        }
        recalculateBaseline()
        changedSinceNotify = true
        save()
    }

    /// Four gates a session must pass to reach the baseline.
    ///
    /// Overnight only. A quick or nap reading carries no `hrvDataQuality`, so
    /// it passes the quality gate, and a daytime reading is not the resting
    /// state the baseline describes: it would lower `lnRmssdMean` and raise
    /// `meanHRBaseline`. Every cause detector already reads overnight only.
    ///
    /// Untrustworthy-HRV sessions must NEVER enter the baseline.
    /// `.insufficient` (awake / too-short partials, e.g. a pre-sleep recording
    /// paused while still up) and `.preSleep` (recording ended before sleep → the
    /// RMSSD is an awake value) both carry HRV the analyzer itself won't trust
    /// (it forces useBaselineHRV for both). Their RMSSD would be folded into
    /// `historicalData` and drag the rolling baseline down, corrupting the NEXT
    /// morning's score. This is the authoritative gate: every update path —
    /// including `rebuildFromSessions` — routes through here. See
    /// `HRVSession.isReliableForHRVAggregates`.
    ///
    /// The STRUCTURAL gate is separate from the quality flag; see
    /// `isStructurallySoundForBaseline` for why.
    ///
    /// A reading whose SDNN is an estimate (an Elite HRV summary import,
    /// `HRVAnalysisResult.estimatedMetrics`) stays out: a data point's SDNN
    /// is a stored number the SDNN baseline averages.
    func admitsToBaseline(_ session: HRVSession, result: HRVAnalysisResult) -> Bool {
        guard session.sessionType == .overnight else {
            debugLog("[Baseline] Skipping \(session.sessionType.rawValue) session \(session.id.uuidString.prefix(8)) — only overnight readings form the baseline")
            return false
        }
        guard session.isReliableForHRVAggregates else {
            debugLog("[Baseline] Skipping \(session.hrvDataQuality.map { "\($0)" } ?? "unrated") session \(session.id.uuidString.prefix(8)) — not reliable for HRV aggregates")
            return false
        }
        guard Self.isStructurallySoundForBaseline(session: session, result: result) else {
            debugLog("[Baseline] Skipping session \(session.id.uuidString.prefix(8)) — window or night too short, or a noisy whole recording")
            return false
        }
        return !result.isEstimated(.sdnn)
    }

    static func dataPoint(session: HRVSession, result: HRVAnalysisResult) -> BaselineDataPoint {
        BaselineDataPoint(
            date: session.startDate,
            endDate: session.endDate,
            sessionId: session.id,
            rmssd: result.timeDomain.rmssd,
            sdnn: result.timeDomain.sdnn,
            meanHR: result.timeDomain.meanHR,
            hf: result.frequencyDomain?.hf,
            lf: result.frequencyDomain?.lf,
            lfHfRatio: result.frequencyDomain?.lfHfRatio,
            dfaAlpha1: result.nonlinear.dfaAlpha1,
            stressIndex: result.ansMetrics?.stressIndex,
            readinessScore: result.ansMetrics?.readinessScore,
            isConsolidated: result.isConsolidated,
            isOrganizedRecovery: result.isOrganizedRecovery,
            windowHRStability: result.windowHRStability,
            artifactPercentage: result.artifactPercentage
        )
    }

    /// Runs the callback for a change committed since the last call, with
    /// the baseline as it stands. Takes `lock` only to read and clear the
    /// pending-change mark; the callback itself runs with the lock released.
    /// Caller must not hold `lock`.
    func notifyIfChanged() {
        lock.lock()
        let changed = changedSinceNotify
        changedSinceNotify = false
        let baseline = currentBaseline
        lock.unlock()
        guard changed else { return }
        notify(baseline)
    }

    /// Hands `baseline` to the injected callback once it has enough nights.
    func notify(_ baseline: Baseline?) {
        guard let baseline, baseline.sampleCount >= Baseline.minimumSamples else {
            return
        }
        onBaselineUpdated?(baseline.rmssd, baseline.meanHR)
    }
}
