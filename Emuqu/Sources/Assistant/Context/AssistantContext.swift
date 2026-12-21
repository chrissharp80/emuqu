import Foundation

/// Single source of truth for everything the AI Assistant knows about the user.
///
/// Built fresh per request by `ContextBuilder` from the live app state
/// (Archive, BaselineTracker, TrendAnalyzer, AnalysisSummaryGenerator).
/// Apple's on-device FoundationModels provider consumes this via
/// `compactRender()` — its tool-use API is different from the hosted
/// providers, and its 4K context window favours a curated dump over the
/// tool-catalog approach. Hosted providers (Anthropic, OpenAI, DeepSeek,
/// Gemini, Grok) get the history through Fact Catalog tool calls, plus the
/// small always-relevant slice of this type that `renderLiveStateForCloud()`
/// puts in their `<live_state>` block; `compactRender()` also reaches them
/// on the no-tools fallback paths.
///
/// Pure data — no analysis logic lives here. If a number isn't already
/// computed somewhere in the app, it doesn't belong in the context. The
/// renderers read only this value: ages and day windows are measured from
/// `generatedAt`, and the live HR history from `liveWorkoutSamples`, so the
/// same context renders the same text whenever it is rendered.
struct AssistantContext: Codable {
    // MARK: - Top-level fields

    let generatedAt: Date
    let userProfile: UserProfileSnapshot
    let today: SessionSnapshot?
    /// Yesterday's overnight session in full detail (for day-over-day comparisons).
    let yesterday: SessionSnapshot?
    /// Yesterday's pre-computed analysis summary (cached from MorningResults if available).
    let yesterdayDiagnostic: AnalysisSummarySnapshot?
    let recent: [SessionSnapshotLite] // Most recent first, the 14 most recent sessions (a count, not a 14-day window)
    let baselines: BaselineSnapshot?
    let trends7Day: TrendSnapshot?
    let trends30Day: TrendSnapshot?
    let analysisSummary: AnalysisSummarySnapshot?
    /// Compact workout history — last ~30 days of completed workout sessions.
    /// Complements `recent` (which is HRV-oriented) with sport-specific fields
    /// (distance, pace, TRIMP, METs). So "how many runs this week?" and "how
    /// did my last bike ride go?" have answers without the AI having to load
    /// each full session.
    let recentWorkouts: [WorkoutHistoryEntry]
    /// Set ONLY during a live workout. Gives the AI real-time HR / pace /
    /// distance / DFA α1 so "what's my HR right now?" has a real answer.
    /// Made `var` (not `let`) so `AssistantContextSource` can overlay the
    /// freshest `LiveWorkoutBroker` snapshot after the build, so the block
    /// reflects the moment the context is returned rather than the moment
    /// the build started.
    var liveWorkout: LiveWorkoutSnapshot?
    /// Set whenever RRCollector is actively collecting or analyzing a
    /// recording. Same `var` reasoning as `liveWorkout` — overlaid from
    /// LiveHRVBroker on every request so the snapshot is always fresh.
    var liveHRVSession: LiveHRVSnapshot?

    /// Always-on resolved location, populated by
    /// `ContextBuilder` from `RoadGeocodingService.current` plus the
    /// raw `CLLocation` in `AmbientLocationService`. Independent of
    /// `liveWorkout` — the AI sees the user's road / cross-street /
    /// heading / speed whether a workout is recording or not. If location
    /// only reached the prompt inside the `if let live
    /// = liveWorkout` block, non-workout queries ("suggest a route",
    /// "what's around me") would have no location context and the model would
    /// have to call the `location.current` tool — which itself depends on
    /// a cache the user might not have warmed yet.
    struct AmbientLocationSnapshot: Codable {
        let road: String?
        let nearestCrossStreet: String?
        let locality: String?
        let subdivision: String?
        let administrativeArea: String?
        let country: String?
        let headingCardinal: String?
        let headingDegrees: Double?
        let speedMS: Double?
        let altitudeMeters: Double?
        let accuracyMeters: Double?
        /// Seconds since the fix was observed. Lets the AI decide if it's
        /// fresh enough for the question being asked (e.g. "what street
        /// am I on" tolerates 60 s; "how fast am I going" doesn't).
        let ageSeconds: Int?
    }

    /// Always-on resolved-address snapshot. `var` so the cache-overlay
    /// path in `AssistantContextSource` can refresh just this field
    /// without rebuilding the whole tree.
    var ambientLocation: AmbientLocationSnapshot?

    /// The live workout's per-tick samples, captured with `liveWorkout` (and
    /// overlaid with it in `AssistantContextSource`), so the HR-history line
    /// renders from this context rather than from whatever the broker holds
    /// at render time. Nil outside a workout.
    var liveWorkoutSamples: [WorkoutSample]?
    /// Recent archived sessions whose files could not be read for this
    /// context. Above zero, `today` may not be the latest recording, and the
    /// rendered state says so.
    var unreadableRecentSessions = 0
}

// MARK: - Text shared by the renderers

extension AssistantContext {
    /// "HRV: RMSSD 42.1ms, SDNN 55.0ms, mean HR 52bpm" — today and yesterday.
    /// SDNN and mean HR are left out when the reading holds them as estimates.
    func hrvLine(_ td: TimeDomainSnapshot) -> String {
        "HRV: RMSSD \(formatNum(td.rmssd, 1))ms\(sdnnClause(td))\(meanHRClause(td))"
    }

    /// ", mean HR 52bpm" when mean HR was measured; empty when it was not.
    func meanHRClause(_ td: TimeDomainSnapshot) -> String {
        td.meanHR.map { ", mean HR \(formatNum($0, 0))bpm" } ?? ""
    }

    /// ", SDNN 55.0ms" when SDNN was measured; empty when it was not.
    func sdnnClause(_ td: TimeDomainSnapshot) -> String {
        td.sdnn.map { ", SDNN \(formatNum($0, 1))ms" } ?? ""
    }
}

func formatNum(_ value: Double, _ digits: Int) -> String {
    String(format: "%.\(digits)f", value)
}

/// "efficiency 92%", or "efficiency not measured" for a night whose wake was
/// not measured (a passive Apple Watch heart-rate estimate).
func sleepEfficiencyClause(_ sleep: AssistantContext.SleepSnapshot) -> String {
    guard let efficiency = sleep.sleepEfficiency else { return "efficiency not measured" }
    return "efficiency \(formatNum(efficiency * 100, 0))%"
}

extension AssistantContext {
    /// The 0–100 score a stored 0–10 score is shown as ("72/100"), or
    /// "unavailable" for a non-finite one (`ScoreVerdict.shownScore`), so a
    /// broken score is never told as 0.
    static func shownScoreText(_ score10: Double) -> String {
        ScoreVerdict.shownScore(score10 * 10).map { "\($0)/100" } ?? "unavailable"
    }
}
