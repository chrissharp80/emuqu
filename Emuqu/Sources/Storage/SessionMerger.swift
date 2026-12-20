import Foundation

// MARK: - Session Merging
//
// Every merge DECISION (which RR series wins, whose analysis is
// adopted, which metadata fills in) is computed up front as a pure
// `MergeOutcome` value from immutable snapshots of both sessions, and a
// separate apply step performs the mutations. Decisions and effects cannot
// interleave: a decision that reads a field an earlier mutation already
// changed clobbers a score or compares post-merge counts (see the notes
// inside `rrOutcome`).

/// The session-merge decision and its application: how an imported session is
/// folded into one already in the archive.
///
/// It needs nothing from the archive at all, because the decision core is
/// pure: it takes two immutable session snapshots and returns what to change.
enum SessionMerger {
    /// Pure description of everything a merge would change on the existing
    /// session. Computed before any mutation so the decision logic is
    /// testable in isolation (see ArchivePolicyTests).
    struct MergeOutcome {
        enum RRChange {
            /// Both sessions had RR points — replace existing's series with
            /// the composite and install a "composite" data-source summary.
            /// `adoptImportedSleepBounds` fills sleep bounds from the
            /// imported (device) session when existing was the streaming
            /// side; `adoptImportedAnalysis` swaps in imported's
            /// analysisResult + recoveryScore.
            case composite(
                mergedPoints: [RRPoint],
                summary: HRVSession.DataSourceSummary,
                adoptImportedSleepBounds: Bool,
                adoptImportedAnalysis: Bool
            )
            /// Existing had no RR series — adopt imported's series and its
            /// RR-adjacent fields wholesale.
            case adoptImportedSeries(adoptImportedAnalysis: Bool)
        }

        var rrChange: RRChange?
        /// The start of the clock both sessions are moved onto before an RR
        /// change is applied: the earlier of the two starts. Nil when no RR
        /// change is made, and the existing session keeps its own clock.
        var clockStart: Date?
        /// The two series are separate recordings of one sleep, not copies of
        /// one recording: the merged sleep runs from the earlier sleep start
        /// to the later sleep end.
        var spansBothSleeps = false
        /// Fill existing's nil analysisResult from imported (no-RR-merge path).
        var adoptAnalysisResult = false
        /// Fill existing's nil recoveryScore from imported (no-RR-merge path).
        var adoptRecoveryScore = false
        /// The user's own content on the imported side (`decideUserContent`).
        var tagsToAppend: [ReadingTag] = []
        var adoptNotes = false
        var adoptMorningFeeling = false
        var adoptPerceivedReadiness = false
        var adoptImportedMetrics = false

        /// Mirrors the historical `changed` return contract: any RR change
        /// counts (both RR branches always returned true), otherwise any
        /// fill-in counts.
        var hasChanges: Bool {
            rrChange != nil || adoptAnalysisResult || adoptRecoveryScore
                || !tagsToAppend.isEmpty || adoptNotes || adoptMorningFeeling
                || adoptPerceivedReadiness || adoptImportedMetrics
        }
    }

    /// Merge data from an imported session into an existing session.
    /// When both sessions have RR data, uses DataSourceSelector to create a
    /// composite that preserves beats from both sources instead of discarding one.
    /// Returns true if any changes were made.
    ///
    /// Both sessions are first moved onto one clock, starting at the earlier
    /// start, so a beat keeps its real time whichever recording it came from.
    /// Whether two recordings should be merged at all is the caller's
    /// decision (`relation(of:to:mergeGap:)`): this combines whatever it is
    /// given.
    static func mergeSessionData(from imported: HRVSession, into existing: inout HRVSession) -> Bool {
        mergeSessionDataChangingBeats(from: imported, into: &existing).changed
    }

    /// `mergeSessionData`, also saying whether the beats changed. A night
    /// whose beats changed is analysed again from what it then holds once it
    /// is written (`NightBeatsEdit.requestReanalysis`): the analysis and
    /// score kept from one side describe that side's beats only.
    static func mergeSessionDataChangingBeats(from imported: HRVSession, into existing: inout HRVSession) -> (changed: Bool, beatsChanged: Bool) {
        let outcome = Self.mergeOutcome(imported: imported, existing: existing)
        Self.apply(outcome, from: imported, to: &existing)
        return (outcome.hasChanges, outcome.rrChange != nil)
    }

    // MARK: Pure decision core

    /// Compute the full merge decision from immutable snapshots. Pure:
    /// no mutation, no I/O, deterministic for the same pair of sessions.
    static func mergeOutcome(imported: HRVSession, existing: HRVSession) -> MergeOutcome {
        let clockStart = commonClockStart(of: imported, and: existing)
        var outcome = rrOutcome(
            imported: onClock(imported, startingAt: clockStart),
            existing: onClock(existing, startingAt: clockStart)
        )
        if outcome.rrChange != nil {
            outcome.clockStart = clockStart
            outcome.spansBothSleeps = !overlaps(span(of: imported), span(of: existing))
        }
        decideMetadataFills(imported: imported, existing: existing, into: &outcome)
        return outcome
    }

    /// Metadata fills. RR decisions never touch the user's content or
    /// importedMetrics, so deciding from the pre-merge snapshot is safe.
    private static func decideMetadataFills(
        imported: HRVSession, existing: HRVSession, into outcome: inout MergeOutcome
    ) {
        decideUserContent(imported: imported, existing: existing, into: &outcome)
        if existing.importedMetrics == nil, imported.importedMetrics != nil {
            outcome.adoptImportedMetrics = true
        }
    }

    /// One side has no beats: adopt the imported series wholesale when the
    /// existing session has none (no series, or an empty one), otherwise fill
    /// in only what's missing.
    ///
    /// The score fill follows the analysis: an existing session that keeps its
    /// own analysis does not take the imported score, which was computed from
    /// a different one (the score triple and the analysis move together, as
    /// `adoptAnalysis` does on the other paths).
    private static func singleSeriesOutcome(imported: HRVSession, existing: HRVSession) -> MergeOutcome {
        var outcome = MergeOutcome()
        let existingHasBeats = existing.rrSeries?.points.isEmpty == false
        if !existingHasBeats, imported.rrSeries != nil {
            outcome.rrChange = .adoptImportedSeries(adoptImportedAnalysis: imported.analysisResult != nil)
        } else {
            outcome.adoptAnalysisResult = existing.analysisResult == nil && imported.analysisResult != nil
            outcome.adoptRecoveryScore = existing.recoveryScore == nil && imported.recoveryScore != nil
                && existing.analysisResult == nil
        }
        return outcome
    }

    /// RR-data decision.
    private static func rrOutcome(imported: HRVSession, existing: HRVSession) -> MergeOutcome {
        guard let importedPoints = imported.rrSeries?.points, !importedPoints.isEmpty,
              let existingPoints = existing.rrSeries?.points, !existingPoints.isEmpty else {
            return singleSeriesOutcome(imported: imported, existing: existing)
        }
        var outcome = MergeOutcome()
        outcome.rrChange = compositeChange(
            imported: imported, existing: existing,
            importedPoints: importedPoints, existingPoints: existingPoints
        )
        return outcome
    }

    /// Both sessions carry beats: interleave them and describe the result.
    private static func compositeChange(
        imported: HRVSession, existing: HRVSession,
        importedPoints: [RRPoint], existingPoints: [RRPoint]
    ) -> MergeOutcome.RRChange {
        let existingIsStreaming = isStreamed(existing.dataSourceSummary)
        let importedIsStreaming = isStreamed(imported.dataSourceSummary)
        let mergedPoints = mergePoints(
            importedPoints: importedPoints, existingPoints: existingPoints,
            existingIsStreaming: existingIsStreaming, importedIsStreaming: importedIsStreaming
        )
        let importedBeats = beatSources(imported.dataSourceSummary, count: importedPoints.count, streamed: importedIsStreaming)
        let existingBeats = beatSources(existing.dataSourceSummary, count: existingPoints.count, streamed: existingIsStreaming)
        let summary = compositeSummary(
            imported: imported, existing: existing, existingPoints: existingPoints, mergedPoints: mergedPoints,
            beats: (importedBeats.streaming + existingBeats.streaming, importedBeats.device + existingBeats.device)
        )
        let adoptAnalysis = shouldAdoptImportedAnalysis(imported: imported, existing: existing,
                                                        importedPoints: importedPoints, existingPoints: existingPoints)
        return .composite(
            mergedPoints: mergedPoints, summary: summary,
            adoptImportedSleepBounds: existingIsStreaming && !importedIsStreaming,
            adoptImportedAnalysis: adoptAnalysis
        )
    }

    /// Whichever series is streaming plays the streaming role in the merge and
    /// adds only the beats the device recording lacks; with both or neither
    /// streaming, the larger series is treated as the internal one.
    private static func mergePoints(
        importedPoints: [RRPoint], existingPoints: [RRPoint],
        existingIsStreaming: Bool, importedIsStreaming: Bool
    ) -> [RRPoint] {
        if existingIsStreaming, !importedIsStreaming {
            return DataSourceSelector.mergeAddingOnlyUncoveredBeats(internal: importedPoints, streaming: existingPoints)
        }
        if importedIsStreaming, !existingIsStreaming {
            return DataSourceSelector.mergeAddingOnlyUncoveredBeats(internal: existingPoints, streaming: importedPoints)
        }
        if importedPoints.count >= existingPoints.count {
            return DataSourceSelector.mergePoints(internal: importedPoints, streaming: existingPoints)
        }
        return DataSourceSelector.mergePoints(internal: existingPoints, streaming: importedPoints)
    }

    /// A series counts as streamed when its summary says "streaming", or when
    /// it is an earlier composite whose beats were mostly streamed — a merged
    /// session keeps the role its beats had.
    private static func isStreamed(_ summary: HRVSession.DataSourceSummary?) -> Bool {
        guard let summary else { return false }
        switch summary.source {
        case .streaming?: return true
        case .composite?: return summary.streamingBeats > (summary.deviceBeats ?? 0)
        case .internal?, nil: return false
        }
    }

    /// How many of one side's beats were streamed and how many came from the
    /// device: an earlier composite keeps its own split, any other side counts
    /// wholly as whichever kind it is.
    private static func beatSources(
        _ summary: HRVSession.DataSourceSummary?, count: Int, streamed: Bool
    ) -> (streaming: Int, device: Int) {
        if let summary, summary.source == .composite {
            return (summary.streamingBeats, summary.deviceBeats ?? 0)
        }
        return streamed ? (count, 0) : (0, count)
    }

    /// The composite's summary: the beat split is the sum of both sides'
    /// (`beatSources`), so each side's beats are attributed to what they were.
    private static func compositeSummary(
        imported: HRVSession, existing: HRVSession,
        existingPoints: [RRPoint], mergedPoints: [RRPoint], beats: (streaming: Int, device: Int)
    ) -> HRVSession.DataSourceSummary {
        let baseSummary = imported.dataSourceSummary ?? existing.dataSourceSummary
        let diffPct: Double? = existingPoints.count > 0
            ? Double(mergedPoints.count - existingPoints.count) / Double(existingPoints.count) * 100.0
            : baseSummary?.beatDifferencePercent
        return HRVSession.DataSourceSummary(
            selectedSource: DataSource.composite.rawValue,
            streamingBeats: beats.streaming,
            deviceBeats: beats.device,
            totalBeats: mergedPoints.count,
            beatDifferencePercent: diffPct,
            reconnectCount: baseSummary?.reconnectCount ?? 0,
            deviceModel: baseSummary?.deviceModel
        )
    }

    /// Don't overwrite a good existing `analysisResult`
    /// with a worse incoming one. A merge that unconditionally
    /// copies imported's `analysisResult` + `recoveryScore` over the
    /// existing values lets a 22-min partial-backup recovery merged
    /// into the real overnight session replace its recoveryScore
    /// (say 70+) with the partial reading's (say 25).
    ///
    /// Not gated on `cleanBeatCount`: that's the
    /// analysis-WINDOW size, ~400 beats for any session that finds
    /// a usable window. It doesn't distinguish a 22-min recovery
    /// from an 8-hour overnight. Gated on total RR points in
    /// the imported vs existing series — the actual amount of
    /// raw data behind each analysis.
    ///
    /// Compares the PRE-merge series sizes. Reading
    /// `existing.rrSeries` AFTER it has been
    /// replaced with the merged composite makes the existing total
    /// ≥ the imported total always — the imported analysis can NEVER
    /// win once `existing.analysisResult` is non-nil. That's the exact
    /// inverse of the intent: a fresh 8-hour overnight
    /// folded into an existing 22-min partial keeps the partial's
    /// recovery score and silently discards the full-night
    /// analysis. Taking the point arrays as parameters makes a
    /// post-merge read structurally impossible.
    ///
    /// When this is false we keep the existing analysis — it was computed on
    /// at least as much raw data, and swapping in a smaller-session analysis
    /// would be a regression.
    ///
    /// A window the user picked (`windowUserAdjusted`) wins over beat counts
    /// on either side: the existing pick is kept, an imported pick is taken.
    /// The kept analysis is re-pointed at the same beats in the composite
    /// (`applyComposite`), so the pick and the score it gave stay valid.
    private static func shouldAdoptImportedAnalysis(
        imported: HRVSession, existing: HRVSession,
        importedPoints: [RRPoint], existingPoints: [RRPoint]
    ) -> Bool {
        guard imported.analysisResult != nil, existing.windowUserAdjusted != true else { return false }
        return imported.windowUserAdjusted == true || existing.analysisResult == nil
            || importedPoints.count > existingPoints.count
    }

    // MARK: Imperative shell

    /// Apply a computed outcome to the existing session. The only place in
    /// the merge path that mutates.
    ///
    /// A sleep the user adjusted on either side is kept as they set it
    /// (`userAdjustedSleep`).
    static func apply(_ outcome: MergeOutcome, from imported: HRVSession, to existing: inout HRVSession) {
        let userSleep = userAdjustedSleep(imported: imported, existing: existing, outcome: outcome)
        if let clockStart = outcome.clockStart {
            existing = onClock(existing, startingAt: clockStart)
            let importedOnClock = onClock(imported, startingAt: clockStart)
            existing.endDate = [existing.endDate, importedOnClock.endDate].compactMap { $0 }.max()
            applyRRChange(outcome, from: importedOnClock, to: &existing)
        } else {
            applyRRChange(outcome, from: imported, to: &existing)
        }
        applyUserContent(outcome, from: imported, to: &existing)
        if outcome.adoptImportedMetrics {
            existing.importedMetrics = imported.importedMetrics
        }
        if let userSleep { keepUserSleep(of: userSleep, in: &existing) }
    }

    private static func applyRRChange(
        _ outcome: MergeOutcome, from imported: HRVSession, to existing: inout HRVSession
    ) {
        switch outcome.rrChange {
        case let .composite(mergedPoints, summary, adoptImportedSleepBounds, adoptImportedAnalysis):
            applySleepBounds(
                adoptImported: adoptImportedSleepBounds, spanBoth: outcome.spansBothSleeps,
                from: imported, to: &existing
            )
            applyComposite(
                mergedPoints: mergedPoints, summary: summary,
                adoptImportedAnalysis: adoptImportedAnalysis,
                from: imported, to: &existing
            )
        case let .adoptImportedSeries(adoptImportedAnalysis):
            applyImportedSeries(adoptImportedAnalysis, from: imported, to: &existing)
        case nil:
            applyFills(outcome, from: imported, to: &existing)
        }
    }

    /// No RR change: fill the analysis and score the existing session lacks.
    /// The imported analysis's times are re-counted from the existing start,
    /// and its window indices re-pointed by those times at the existing
    /// session's own beats, since its indices counted the imported series.
    private static func applyFills(
        _ outcome: MergeOutcome, from imported: HRVSession, to existing: inout HRVSession
    ) {
        if outcome.adoptAnalysisResult {
            let offsetMs = MillisecondOffset.between(imported.startDate, and: existing.startDate, fallback: 0)
            let existingPoints = existing.rrSeries?.points ?? []
            let previous = existing
            existing.analysisResult = imported.analysisResult.map { repointed(shifted($0, by: offsetMs), onto: existingPoints) }
            adoptAnalysisDerivedState(from: imported, to: &existing, replacing: previous)
        }
        if outcome.adoptRecoveryScore {
            adoptFrozenScore(from: imported, to: &existing)
        }
    }

    /// The existing session had no beats of its own — take the imported
    /// series and everything derived from it. The series is filed under the
    /// existing session's id; both are already on one clock.
    private static func applyImportedSeries(
        _ adoptImportedAnalysis: Bool, from imported: HRVSession, to existing: inout HRVSession
    ) {
        existing.rrSeries = imported.rrSeries.map {
            RRSeries(points: $0.points, sessionId: existing.id, startDate: existing.startDate)
        }
        existing.artifactFlags = imported.artifactFlags
        existing.dataSourceSummary = imported.dataSourceSummary
        existing.sleepStartMs = imported.sleepStartMs
        existing.sleepEndMs = imported.sleepEndMs
        // The auto window was chosen on a series; it goes with the series.
        existing.autoWindowResult = imported.autoWindowResult
        existing.autoWindowScore = imported.autoWindowScore
        adoptAnalysis(adoptImportedAnalysis, from: imported, to: &existing)
    }

    /// Sleep bounds after a composite. A streamed copy takes the strap
    /// file's bounds; two segments of one sleep run from the earlier sleep
    /// start to the later sleep end. Both sessions are on one clock.
    private static func applySleepBounds(
        adoptImported: Bool, spanBoth: Bool, from imported: HRVSession, to existing: inout HRVSession
    ) {
        if spanBoth {
            existing.sleepStartMs = [existing.sleepStartMs, imported.sleepStartMs].compactMap { $0 }.min()
            existing.sleepEndMs = [existing.sleepEndMs, imported.sleepEndMs].compactMap { $0 }.max()
        } else if adoptImported {
            existing.sleepStartMs = imported.sleepStartMs ?? existing.sleepStartMs
            existing.sleepEndMs = imported.sleepEndMs ?? existing.sleepEndMs
        }
    }

    /// Artifact flags are cleared: they index the pre-merge series and would
    /// mislabel beats in the composite one. The analysis kept, whichever side
    /// it came from, has its window re-pointed at the same beats in the
    /// composite.
    private static func applyComposite(
        mergedPoints: [RRPoint],
        summary: HRVSession.DataSourceSummary,
        adoptImportedAnalysis: Bool,
        from imported: HRVSession,
        to existing: inout HRVSession
    ) {
        let existingPoints = existing.rrSeries?.points ?? []
        let importedPoints = imported.rrSeries?.points ?? []
        existing.rrSeries = RRSeries(points: mergedPoints, sessionId: existing.id, startDate: existing.startDate)
        existing.dataSourceSummary = summary
        existing.artifactFlags = nil
        existing.autoWindowResult = existing.autoWindowResult.map {
            reindexed($0, from: existingPoints, onto: mergedPoints)
        }
        adoptAnalysis(adoptImportedAnalysis, from: imported, to: &existing)
        let analysisSource = adoptImportedAnalysis ? importedPoints : existingPoints
        existing.analysisResult = existing.analysisResult.map {
            reindexed($0, from: analysisSource, onto: mergedPoints)
        }
    }

    /// The analysis result and the frozen score triple move together, with
    /// the state read off that analysis (`adoptAnalysisDerivedState`).
    private static func adoptAnalysis(
        _ shouldAdopt: Bool, from imported: HRVSession, to existing: inout HRVSession
    ) {
        guard shouldAdopt else { return }
        let previous = existing
        existing.analysisResult = imported.analysisResult
        adoptFrozenScore(from: imported, to: &existing)
        adoptAnalysisDerivedState(from: imported, to: &existing, replacing: previous)
    }

    /// What was decided about the analysis being adopted goes with it: its
    /// quality class, whether its window was picked by hand, and the sleep and
    /// vitals snapshots taken for its night.
    /// Left behind, a full night folded into a short fragment would keep the
    /// fragment's `.insufficient` (which re-scoring never revisits once set)
    /// and its snapshots. A snapshot the adopted side never took keeps the
    /// one there is, with its sleep HR moved from `previous`'s analysis to
    /// the adopted one (`HRVSession.refreshSleepHeartRate`), so the kept
    /// snapshot never holds the replaced analysis's heart rate.
    private static func adoptAnalysisDerivedState(
        from imported: HRVSession, to existing: inout HRVSession, replacing previous: HRVSession
    ) {
        existing.hrvDataQuality = imported.hrvDataQuality
        existing.windowUserAdjusted = imported.windowUserAdjusted
        existing.sleepSnapshot = imported.sleepSnapshot ?? existing.sleepSnapshot
        existing.vitalsSnapshot = imported.vitalsSnapshot ?? existing.vitalsSnapshot
        existing.refreshSleepHeartRate(replacing: previous)
    }

    /// Adopt the imported session's frozen SCORE TRIPLE as a unit.
    /// `recoveryScore`, `scoreBreakdown`, and `frozenReadiness` are written
    /// together at freeze time (§13.3 integrity contract) and must move
    /// together — copying the headline `recoveryScore` alone leaves the detail
    /// card's breakdown and the training-readiness number contradicting the
    /// new headline. Additive: only invoked where the merge already decided
    /// to adopt the imported score.
    private static func adoptFrozenScore(from imported: HRVSession, to existing: inout HRVSession) {
        existing.recoveryScore = imported.recoveryScore
        existing.scoreBreakdown = imported.scoreBreakdown
        existing.frozenReadiness = imported.frozenReadiness
    }
}
