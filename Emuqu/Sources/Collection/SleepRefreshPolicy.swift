import Foundation

/// The decision layer behind automatic sleep refresh.
///
/// Every function here is pure — a session and a `SleepData` in, a verdict or
/// a mutated copy out — so tests can reach each one. They answer three
/// questions:
///
///  * may this session's sleep be refreshed at all (user edits);
///  * is the fresh HealthKit data actually an improvement, and does it move
///    the scoring window enough to justify a rescore (onset move
///    and source upgrade);
///  * when applying it, what has to change besides the display snapshot
///    (the ms boundaries WindowSelection actually scores from).
enum SleepRefreshPolicy {
    /// Honor user timeline edits (ADR 009:
    /// user edits are the source of truth). Every other automatic
    /// sleep path has this guard (`ReanalysisService.reanalyzeSession`
    /// and the `updateSessionSleepBoundaries` non-user branch);
    /// without it here, the next HK sleep sample arrival after
    /// a manual edit silently rewrites the snapshot — the user's corrected
    /// boundary reverts to the bogus 8 PM iPhone-guess start same-day,
    /// every day. Worse, when the edit saved a smaller total than
    /// HK's interpretation, the `newMinutes > priorMinutes` improvement
    /// gate is trivially satisfied, making the overwrite guaranteed.
    ///
    /// The `sleepSnapshot != nil` clause: CloudKit uploads strip
    /// HK-derived snapshots (Guideline 5.1.3), so a user-adjusted
    /// session pulled onto a second device arrives flag=true,
    /// snapshot=nil. First-fill of the snapshot from that device's own
    /// HealthKit is allowed (`applyAutoRefresh` keeps the user's synced
    /// boundaries and the verdict asks for no rescore); OVERWRITING an
    /// existing user-edited snapshot is blocked.
    static func autoSleepRefreshAllowed(for session: HRVSession) -> Bool {
        guard session.sleepUserAdjusted != true || session.sleepSnapshot == nil else {
            debugLog("[AutoRescore.sleep] skipped — session \(session.id.uuidString.prefix(8)) has user-adjusted sleep")
            return false
        }
        return true
    }

    /// What the improvement / rescore gates decided, plus the numbers the log
    /// lines quote.
    struct SleepRefreshVerdict {
        let shouldUpdate: Bool
        let needsRescore: Bool
        let priorMinutes: Int
        let newMinutes: Int
        let delta: Int
        let endMovedLater: Bool
        let firstSnapshot: Bool
        let onsetMovedMin: Int
        let onsetMovedMaterially: Bool
        let sourceUpgradedToWatch: Bool
        /// The stored night has no nap credit and the fresh fetch has one
        /// (`fillsUnknownNapCredit`).
        let napCreditFilled: Bool
        /// The stored night has no sleep bounds and the fresh fetch has a
        /// start (`fillsUnknownSleepBounds`).
        let sleepBoundsFilled: Bool
    }

    /// ONSET-MOVE + SOURCE-UPGRADE gating (once Apple Watch sleep syncs it
    /// always wins). Gates keyed ONLY on total sleep MINUTES (delta ≥ 20) and a
    /// later end are not enough: an HR-estimated
    /// onset is systematically MIS-TIMED — HR reaches its nadir ~an hour after
    /// true sleep onset, so an HR-drop threshold fires late — and Apple's data
    /// often lands with a similar TOTAL but a very different ONSET (e.g. HR
    /// guessed onset 117 min in; Apple: 5 min). With the same total, both the
    /// update gate and the rescore gate would skip, and the recovery SCORE would
    /// stay computed from the bogus HR window even after the sleep card
    /// corrects. Since WindowSelection places the 30–70% HRV band inside
    /// [sleepStart, sleepEnd], a moved onset changes the score. So we also act
    /// on a material onset move, and ALWAYS act when the boundary source
    /// upgrades from an HR estimate to an Apple/HealthKit-based source.
    ///
    /// The improvement gate passes
    /// on a material onset move or a source upgrade too, not just more/later
    /// sleep, so Apple's corrected window isn't discarded when the total matches.
    /// Rescore fires when the scoring WINDOW moved enough to change the score:
    /// total delta ≥ 20 min, a material onset shift, OR a source upgrade from an
    /// HR guess to Apple (the last always rescores — Apple's authoritative window
    /// must replace the estimate's, regardless of total minutes).
    ///
    /// `firstSnapshot` means the first sleep this session gets: no prior
    /// sleep minutes AND some fresh ones. A prior empty snapshot met by
    /// another empty reading is not a first fill, so a repeated empty HK
    /// sync does not force an update and rescore each time.
    ///
    /// A fresh fetch that brings nap credit to a night stored without one
    /// (`fillsUnknownNapCredit`) updates and rescores too, though the night's
    /// own minutes did not change: the nap read may have gone unanswered
    /// when the night was first scored, and the credit counts toward the
    /// score's 24 h sleep duration.
    ///
    /// A fresh fetch that brings a sleep start to a night stored with no
    /// bounds (`fillsUnknownSleepBounds`) updates and rescores too: the sleep
    /// read for window selection may have gone unanswered when the night was
    /// scored, though its minutes match.
    static func sleepRefreshVerdict(
        session: HRVSession,
        fresh: SleepData
    ) -> SleepRefreshVerdict {
        let priorMinutes = session.sleepSnapshot?.nightSleepMinutes ?? 0
        let newMinutes = fresh.nightSleepMinutes
        let priorEnd = session.sleepSnapshot?.sleepEnd ?? .distantPast
        let endMovedLater = (fresh.sleepEnd ?? .distantPast).timeIntervalSince(priorEnd) > 60
        let firstSnapshot = priorMinutes == 0 && newMinutes > 0
        let onsetMovedMin = onsetMoveMinutes(session: session, fresh: fresh)
        let onsetMovedMaterially = onsetMovedMin >= 15 // beyond typical SOL; shifts the HRV band
        let sourceUpgradedToWatch = isSourceUpgradeToWatch(session: session, fresh: fresh)
        let delta = abs(newMinutes - priorMinutes)
        let (napFilled, boundsFilled) = (fillsUnknownNapCredit(session: session, fresh: fresh), fillsUnknownSleepBounds(session: session, fresh: fresh))
        let filled = napFilled || boundsFilled
        return SleepRefreshVerdict(
            shouldUpdate: firstSnapshot || endMovedLater || newMinutes > priorMinutes
                || onsetMovedMaterially || sourceUpgradedToWatch || filled,
            needsRescore: firstSnapshot || delta >= 20 || onsetMovedMaterially || sourceUpgradedToWatch || filled,
            priorMinutes: priorMinutes, newMinutes: newMinutes, delta: delta,
            endMovedLater: endMovedLater, firstSnapshot: firstSnapshot,
            onsetMovedMin: onsetMovedMin, onsetMovedMaterially: onsetMovedMaterially,
            sourceUpgradedToWatch: sourceUpgradedToWatch, napCreditFilled: napFilled, sleepBoundsFilled: boundsFilled
        )
    }

    /// The stored night carries no nap credit (none, or a nap read that went
    /// unanswered) and the fresh fetch carries some.
    static func fillsUnknownNapCredit(session: HRVSession, fresh: SleepData) -> Bool {
        session.sleepSnapshot != nil && session.sleepSnapshot?.napSleepMinutes == nil && (fresh.napSleepMinutes ?? 0) > 0
    }

    /// The stored night has no sleep bounds, its sleep was not set by hand,
    /// and the fresh fetch has a sleep start.
    static func fillsUnknownSleepBounds(session: HRVSession, fresh: SleepData) -> Bool {
        session.sleepStartMs == nil && session.sleepEndMs == nil && session.sleepUserAdjusted != true && fresh.sleepStart != nil
    }

    static func onsetMoveMinutes(session: HRVSession, fresh: SleepData) -> Int {
        guard let prior = session.sleepStartMs,
              let freshStart = fresh.sleepStart
        else { return 0 }
        let newStartMs = max(0, MillisecondOffset.between(freshStart, and: session.startDate, fallback: 0))
        return Int(abs(newStartMs - prior) / 60_000)
    }

    static func isSourceUpgradeToWatch(session: HRVSession, fresh: SleepData) -> Bool {
        let priorSource = session.sleepSnapshot?.boundarySource
        let priorWasEstimate = priorSource == nil
            || priorSource == .hrEstimated
            || priorSource == .healthKitHREstimated
            || priorSource == .recordingBounds
        let newIsWatchBased = fresh.boundarySource == .healthKit || fresh.boundarySource == .hrValidated
        return newIsWatchBased && priorWasEstimate
    }

    /// Apply an automatic refresh. A user-adjusted night (reaching here only
    /// with no snapshot, on a second device) gets the snapshot filled but
    /// keeps the boundaries and segments the user edited, which sync — so
    /// the caller does not rescore it: its scoring window did not move.
    static func applyAutoRefresh(_ fresh: SleepData, to session: inout HRVSession) {
        if session.sleepUserAdjusted == true {
            applyPulledSleep(fresh, to: &session)
        } else {
            applyFreshSleep(fresh, to: &session)
        }
    }

    /// `applyAutoRefresh` on the copy as stored at the write, when that copy
    /// still allows an automatic refresh (`autoSleepRefreshAllowed`) and the
    /// fresh sleep still improves on it (`sleepRefreshVerdict`). False, with
    /// the copy unchanged, otherwise: a sleep the user edited while Health
    /// was being read is the source of truth and stays. The verdict is
    /// checked here, beside the write, so its thresholds count as scoring
    /// code (`check_scoring_governance.sh`).
    static func applyAutoRefreshIfAllowed(_ fresh: SleepData, to session: inout HRVSession) -> Bool {
        guard autoSleepRefreshAllowed(for: session),
              sleepRefreshVerdict(session: session, fresh: fresh).shouldUpdate else { return false }
        applyAutoRefresh(fresh, to: &session)
        return true
    }

    /// The snapshot is always updated when the new data is an improvement —
    /// even if the rescore threshold isn't met, the displayed sleep should
    /// reflect what HK actually has.
    ///
    /// CRITICAL: also update the ms boundaries + segments, not
    /// just the snapshot. `sleepStartMs`/`sleepEndMs` are what WindowSelection
    /// reads to pick the 30-70% HRV band and score the night; the snapshot is
    /// display-only. Updating just the snapshot leaves the
    /// rescore scoring against the STALE HR-estimated window while the sleep
    /// card shows the corrected Apple data.
    /// Mirrors `ReanalysisService.updateSessionSleepBoundaries`. Both
    /// boundaries are clamped at 0: a sleep end before the session began must
    /// not become a negative offset, any more than a start may. Each
    /// segment's offsets are clamped the same way, so a segment the Watch
    /// began before the recording did still lies inside the clamped window.
    static func applyFreshSleep(_ fresh: SleepData, to session: inout HRVSession) {
        session.sleepSnapshot = fresh.keepingNapCredit(of: session.sleepSnapshot)
        if let freshStart = fresh.sleepStart {
            session.sleepStartMs = max(0, MillisecondOffset.between(freshStart, and: session.startDate, fallback: 0))
        }
        if let freshEnd = fresh.sleepEnd {
            session.sleepEndMs = max(0, MillisecondOffset.between(freshEnd, and: session.startDate, fallback: 0))
        }
        // A single-segment night drops any older multi-segment array so it
        // can't disagree with the snapshot just written.
        guard fresh.segments.count > 1 else {
            session.sleepSegments = nil
            return
        }
        session.sleepSegments = fresh.segments.map { seg in
            HRVSession.SleepSegmentMs(
                startMs: max(0, MillisecondOffset.between(seg.sleepStart, and: session.startDate, fallback: 0)),
                endMs: max(0, MillisecondOffset.between(seg.sleepEnd, and: session.startDate, fallback: 0))
            )
        }
    }

    /// Keep the scoring boundaries consistent with the snapshot we
    /// just wrote, but ONLY fill them when currently nil — never
    /// overwrite real boundaries and never recompute the frozen score.
    /// Prevents the "display snapshot present, scoring window
    /// nil/stale" divergence on CloudKit-pulled sessions.
    static func applyPulledSleep(_ resolvedSleep: SleepData, to session: inout HRVSession) {
        session.sleepSnapshot = resolvedSleep.keepingNapCredit(of: session.sleepSnapshot)
        if session.sleepStartMs == nil, let s = resolvedSleep.sleepStart {
            session.sleepStartMs = max(0, MillisecondOffset.between(s, and: session.startDate, fallback: 0))
        }
        if session.sleepEndMs == nil, let e = resolvedSleep.sleepEnd {
            session.sleepEndMs = max(0, MillisecondOffset.between(e, and: session.startDate, fallback: 0))
        }
    }
}
