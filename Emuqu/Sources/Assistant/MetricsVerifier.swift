import Foundation
import os

/// Programmatic hallucination guard for the AI coach.
///
/// The system-prompt overlay tells the model "don't invent numbers,"
/// but the coach can still quote metrics that contradict
/// the live snapshot. Prompt-level guardrails are necessary but not
/// sufficient; this module is the runtime backstop.
///
/// **Approach.** Scan the assistant's drafted response for claims about
/// the CURRENT value of a metric ("your HR is 142 bpm", "TSB -17.2").
/// For each hit, look up the authoritative value in the current
/// `WorkoutAIContext` snapshot (or app state). If the cited number deviates
/// by more than a live metric's tolerance, or a stored value by more than
/// the rounding the claim is written to, emit a `Discrepancy`. A number the
/// user stated is not corrected (`verifyReply`).
///
/// **What is not a claim.** A number is only checked when the text says it
/// is the value now. Targets ("keep it under 150 bpm"), other metrics
/// ("your resting HR was 52 bpm"), history ("recovery 3 days ago was 55"),
/// durations ("CTL 42-day window") and comparisons are skipped, because
/// rewriting them to the live value would make a true sentence false.
///
/// **Caller responsibility.** This type never mutates the response it is
/// given. `Discrepancy.range` covers only the claimed value and its unit,
/// never the metric's label, so a caller that replaces that span with
/// `Discrepancy.actual` keeps the sentence intact. The voice pipeline does
/// exactly that before TTS, and also applies `verifyReply`'s
/// `correctedText` to each spoken chunk; the chat pipeline applies
/// `correctedText` to the saved turn.
///
/// Pure, sync, isolated to nothing — safe to call from any actor.
enum MetricsVerifier {
    // The regex compiles here must not `try?` and return `[]` on failure:
    // `[]` means "no discrepancies", so a malformed pattern would not
    // disable one check loudly; it would silently PASS every numeric claim
    // the model made about that metric. Verification failing open is worse
    // than no verification, because the surface still reports "verified".
    //
    // They route through `DebugLogger.compiledPattern`, which caches and
    // logs a compile failure instead of swallowing it.
    // `RedactionPatternTests.testEveryLiteralPatternInFailOpenSourcesCompiles`
    // compiles every raw-string pattern in the MetricsVerifier files it lists,
    // so each one is written as a complete pattern rather than assembled from
    // fragments.
    //
    // Every claim pattern names two groups: `value`, the number checked, and
    // `claim`, the span a correction replaces (the number plus its unit).
    struct Discrepancy: Equatable, Sendable {
        /// Short label of the metric ("HR", "power_watts", "alpha1",
        /// "hr_drift_percent"). Stable so callers can group / filter.
        let metric: String
        /// What the AI claimed, formatted like `actual`.
        let claimed: String
        /// What the snapshot reports, formatted to replace the claimed span.
        let actual: String
        /// Numeric absolute difference between parsed-claim and actual.
        /// Lets callers decide on severity ("trivial 1 bpm rounding"
        /// vs "30 bpm fabrication").
        let absoluteDelta: Double
        /// The claimed value and its unit in the text that was verified.
        /// Excludes the metric's label, so replacing it with `actual`
        /// leaves "your HR is 162 bpm", not "162 bpm".
        let range: Range<String.Index>
        /// `.appleHealth` when `actual` was read from Apple Health (last
        /// night's sleep, a heart rate that may be the Apple Watch's), so the
        /// next prompt's reminder leaves it out for a provider not given it
        /// (`pendingCorrectionsBlock(for:)`); nil for Emuqu's own figures.
        var sensitivity: TurnSensitivity?
    }

    /// Result of an app-state verification pass.
    ///
    /// The checks run on a NORMALIZED copy of the text, where
    /// `normalizeSpelledNumbers` has rewritten "negative thirty-one point
    /// seven" to "-31.7". Each discrepancy's range is mapped back to the
    /// ORIGINAL text before it is returned, and `correctedText` is the
    /// original with only those claimed spans replaced: every other spelled
    /// number ("this one", "two sessions") stays as the model wrote it.
    struct AppStateVerifyResult {
        /// Ranges are in the text the pass read (`verifyReply`).
        let discrepancies: [Discrepancy]
        /// The original text with each claimed span replaced by the actual
        /// value. nil when no discrepancies were detected (caller keeps
        /// original text).
        let correctedText: String?
    }

    /// The app's own values `verifyReply` checks claims against.
    struct AppState {
        /// The settings in force, for whether training load is paused.
        let settings: UserSettings
        let trainingMetricsCache: TrainingMetricsCache
        let archive: SessionArchive
        /// The moment the reply is checked at: today's night is the one that
        /// woke on this day.
        let now: Date
        /// What the provider that wrote the reply may be given: a reply from
        /// one not given Apple Health is never corrected to a value read from
        /// it, since the corrected reply is its next turn's history.
        let sharing: HealthDataSharing
        /// The live workout broker's snapshot as that provider may see it
        /// (`LiveWorkoutFeed`), nil while no workout records.
        var liveWorkout: AssistantContext.LiveWorkoutSnapshot?
        /// The user's messages the reply answers, newest first
        /// (`answering(replyAt:in:)`). When they ask about another time
        /// (`turnAsksAboutAnotherTime`) only the training-load, overnight and
        /// sleep claims the reply places at now are checked against today's
        /// values.
        var questions: [String] = []
    }

    /// Every check a reply gets, in one pass, for every pipeline that shows
    /// or speaks one: live-workout claims against `state.liveWorkout`, then
    /// training-load, overnight and sleep claims on the live-corrected text.
    /// `correctedText` is nil when nothing changed. Each discrepancy's range
    /// indexes the text its own pass read, so callers use the ranges only
    /// through `correctedText`.
    ///
    /// `preceding` is the part of the same reply already shown or spoken.
    /// A streamed reply is checked piece by piece, and a piece's meaning can
    /// be set by an earlier one: the heading "Night before (Nov 25)" in one
    /// piece makes "- Recovery score: 55" in the next a past night's value.
    /// So the whole reply so far is read, and only claims in `text` are
    /// checked; `correctedText` is `text` alone.
    ///
    /// A claim that repeats a number the user stated in the messages the
    /// reply answers is left as written (`echoesTheUser`): the user's value
    /// stands over the app's, as the prompt tells the model.
    @MainActor
    static func verifyReply(_ text: String, after preceding: String = "", against state: AppState) -> AppStateVerifyResult {
        guard mayHoldAClaim(text) else {
            acknowledgeDeliveredCorrections()
            return AppStateVerifyResult(discrepancies: [], correctedText: nil)
        }
        let whole = preceding + text
        let start = (preceding as NSString).length
        let stated = userStatedNumbers(in: state.questions)
        let live = claims(verify(whole, againstLive: state.liveWorkout), from: start, in: whole).filter { !echoesTheUser($0, in: whole, stated: stated) }
        let liveCorrected = correctedText(from: whole, applying: live) ?? whole
        let appState = claims(appStateDiscrepancies(liveCorrected, against: state), from: start, in: liveCorrected)
            .filter { !echoesTheUser($0, in: liveCorrected, stated: stated) }
        let corrected = correctedText(from: liveCorrected, applying: appState) ?? (live.isEmpty ? nil : liveCorrected)
        return AppStateVerifyResult(
            discrepancies: live + appState,
            correctedText: corrected.map { ($0 as NSString).substring(from: start) }
        )
    }

    /// Every number in the user's messages, spelled ones read as digits, in
    /// whatever language they are written.
    private static func userStatedNumbers(in questions: [String]) -> [Double] {
        questions.flatMap { ReplyNumberGrounding.numbersInText(SpelledNumberNormalizer.normalizeWithRewrites($0).text) }
    }

    /// Whether the claim at `d.range` of `text` states a number the user
    /// stated, by the number alone, so it holds in every language. Read
    /// without its sign: a spelled "negative" is a word, not a digit.
    private static func echoesTheUser(_ d: Discrepancy, in text: String, stated: [Double]) -> Bool {
        let claim = SpelledNumberNormalizer.normalizeWithRewrites(String(text[d.range])).text
        return ReplyNumberGrounding.numbersInText(claim).contains { claimed in
            stated.contains { abs(abs($0) - abs(claimed)) <= roundingSlack }
        }
    }

    /// Whether `text` has a number in it, written or spelled; one without
    /// has no claim to check, however much reply precedes it.
    private static func mayHoldAClaim(_ text: String) -> Bool {
        SpelledNumberNormalizer.normalizeWithRewrites(text).text.contains { $0.isNumber }
    }

    /// The discrepancies whose claim starts at or after UTF-16 offset `start`
    /// of `text`: the ones in the piece being checked.
    private static func claims(_ found: [Discrepancy], from start: Int, in text: String) -> [Discrepancy] {
        found.filter { NSRange($0.range, in: text).location >= start }
    }

    /// Training-load, overnight HRV and last night's sleep claims that
    /// disagree with the app's source-of-truth values (`TrainingLoadRegistry`
    /// for ATL / CTL / TSB / ACWR, unless training load is paused; today's
    /// reliable overnight for RMSSD / recovery score, the night
    /// `recovery_score_today` in the prompt names; the session `get_sleep`
    /// "latest" answers from for sleep duration and efficiency), ranges in
    /// `text`. Catches the model quoting TSB values across turns that range
    /// from −9 to −29 while the dashboard showed a single stable value.
    ///
    /// `verifyReply` runs this on each piece of a reply the model has just
    /// produced, so it also acknowledges the correction reminders the prompt
    /// for that reply carried (see `acknowledgeDeliveredCorrections`).
    ///
    /// Spelled-out numbers are normalised to digits BEFORE matching. The
    /// regexes capture digits, and in VOICE mode the AI replies
    /// conversationally ("TSB negative thirty-one point seven"), so without
    /// the normaliser every wrong value would escape the verifier.
    ///
    /// When the user's turn asks about another time than now, an unplaced
    /// claim in the reply is about the time asked, so only the claims the
    /// reply itself places at now are kept (`isPlacedAtNow`).
    @MainActor
    private static func appStateDiscrepancies(_ text: String, against state: AppState) -> [Discrepancy] {
        acknowledgeDeliveredCorrections()
        let normalized = SpelledNumberNormalizer.normalizeWithRewrites(text)
        let found = trainingLoadDiscrepancies(in: normalized.text, state: state)
            + overnightDiscrepancies(in: normalized.text, archive: state.archive, now: state.now)
            + lastNightSleepDiscrepancies(in: normalized.text, state: state)
        let placed = turnAsksAboutAnotherTime(state.questions) ? found.filter { isPlacedAtNow($0, in: normalized.text) } : found
        return placed.compactMap {
            remap($0, from: normalized.text, to: text, rewrites: normalized.rewrites)
        }
    }

    /// The metrics measured overnight, for which "last night" is now.
    private static let overnightMetrics: Set<String> = ["RMSSD", "recovery_score", "sleep_duration", "sleep_efficiency"]

    private static func isPlacedAtNow(_ discrepancy: Discrepancy, in text: String) -> Bool {
        isPlacedAtNow(NSRange(discrepancy.range, in: text), in: text as NSString, overnight: overnightMetrics.contains(discrepancy.metric))
    }

    /// Splice the actual values into `text` using ranges that index into it.
    /// Applied back-to-front so earlier ranges stay valid as later ones
    /// change length. A range that overlaps one already applied is skipped:
    /// two checks can claim the same span, and splicing the second into
    /// text the first has rewritten would use stale indices.
    static func correctedText(from text: String, applying found: [Discrepancy]) -> String? {
        guard !found.isEmpty else { return nil }
        var corrected = text
        var appliedFrom = text.endIndex
        for d in found.sorted(by: { $0.range.lowerBound > $1.range.lowerBound })
        where d.range.lowerBound >= text.startIndex && d.range.upperBound <= appliedFrom {
            corrected.replaceSubrange(d.range, with: d.actual)
            appliedFrom = d.range.lowerBound
        }
        return corrected
    }

    /// Format a list of discrepancies for a single warning log line.
    /// Stable representation so log scrapers can grep for them.
    static func formatForLog(_ discrepancies: [Discrepancy]) -> String {
        guard !discrepancies.isEmpty else { return "" }
        let parts = discrepancies.map { d in
            "\(d.metric)=claimed:\(d.claimed) actual:\(d.actual) Δ\(String(format: "%.1f", d.absoluteDelta))"
        }
        return "[Hallucination guard] \(parts.joined(separator: " | "))"
    }
}
