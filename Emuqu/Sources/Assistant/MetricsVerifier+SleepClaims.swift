// Last night's sleep claims (duration and efficiency) checked against the night
// `get_sleep` answers about, when the reply's provider is given Apple Health.

import Foundation
import os

extension MetricsVerifier {
    /// Claims about last night's sleep that disagree with `nightMinutes` and
    /// `efficiency` (percent, nil when the night's wake was not measured).
    /// Only claims in a sentence about the user's own sleep now are checked:
    /// "you slept 7 hours and 5 minutes", "sleep efficiency of 95%", "6h 55m
    /// of sleep". Advice and norms ("adults need 7 to 9 hours of sleep"),
    /// other nights and averages are not.
    static func sleepDiscrepancies(in text: String, nightMinutes: Int, efficiency: Double?) -> [Discrepancy] {
        var found = sleepDurationDiscrepancies(in: text, nightMinutes: nightMinutes)
        if let efficiency {
            found += sleepEfficiencyDiscrepancies(in: text, efficiency: efficiency)
        }
        var kept: [Discrepancy] = []
        for d in found where !isNotAboutLastNight(d.range, in: text) && !kept.contains(where: { $0.range.overlaps(d.range) }) {
            kept.append(d)
        }
        return kept
    }

    /// A duration said three ways: after "slept", after a "sleep" label, and
    /// before "of sleep". Each names `hours`, optional `minutes`, and `claim`.
    private static let sleepDurationPatterns = [
        #"\bslept\s+(?:for\s+)?(?:(?:about|around|roughly|nearly|almost|just)\s+)?(?<claim>(?<hours>\d{1,2}(?:\.\d+)?)\s*(?:h|hrs?|hours?)\b(?:,?\s*(?:and\s+)?(?<minutes>\d{1,2})\s*(?:m|mins?|minutes?)\b)?)"#,
        #"\bsleep(?:\s+(?:duration|time|total))?(?:\s*:|\s+(?:was|is|of|at|came\s+in\s+at|totall?ed))+\s*(?:(?:about|around|roughly|nearly|almost|just)\s+)?(?<claim>(?<hours>\d{1,2}(?:\.\d+)?)\s*(?:h|hrs?|hours?)\b(?:,?\s*(?:and\s+)?(?<minutes>\d{1,2})\s*(?:m|mins?|minutes?)\b)?)"#,
        #"(?<![\d.\-–])(?<claim>(?<hours>\d{1,2}(?:\.\d+)?)\s*(?:h|hrs?|hours?)\b(?:,?\s*(?:and\s+)?(?<minutes>\d{1,2})\s*(?:m|mins?|minutes?)\b)?)\s+of\s+(?:(?:total|actual|night(?:time)?)\s+)?sleep\b"#
    ]

    private static func sleepDurationDiscrepancies(in text: String, nightMinutes: Int) -> [Discrepancy] {
        let whole = NSRange(location: 0, length: (text as NSString).length)
        let masked = maskedForMatching(text)
        return sleepDurationPatterns
            .compactMap { DebugLogger.compiledPattern($0, options: [.caseInsensitive]) }
            .flatMap { $0.matches(in: masked, range: whole) }
            .compactMap { durationDiscrepancy(from: $0, in: text, nightMinutes: nightMinutes) }
    }

    /// One duration match as a Discrepancy, held to the rounding the claim
    /// is written to: a minute for "6h 55m", a tenth of an hour for "6.9
    /// hours", half an hour for "about 7 hours".
    private static func durationDiscrepancy(
        from match: NSTextCheckingResult,
        in text: String,
        nightMinutes: Int
    ) -> Discrepancy? {
        let ns = text as NSString
        let claimRange = match.range(withName: "claim")
        guard claimRange.location != NSNotFound,
              let claimed = claimedSleepMinutes(match, in: ns),
              isAboutTheCurrentValue(match.range, in: ns, referent: .overnight),
              !isRangeOrDelta(after: claimRange, in: ns),
              let range = Range(claimRange, in: text) else { return nil }
        let delta = abs(claimed.minutes - Double(nightMinutes))
        guard delta > claimed.halfStepMinutes + Self.roundingSlack else { return nil }
        let longForm = ns.substring(with: claimRange).lowercased().contains("hour")
        return Discrepancy(
            metric: "sleep_duration", claimed: sleepDurationText(claimed.minutes, longForm: longForm),
            actual: sleepDurationText(Double(nightMinutes), longForm: longForm), absoluteDelta: delta, range: range,
            sensitivity: .appleHealth
        )
    }

    /// The claimed total in minutes, and half a unit in the last place it is
    /// written to, in minutes: the minute when it names minutes, else the
    /// hours' last place.
    private static func claimedSleepMinutes(
        _ match: NSTextCheckingResult,
        in ns: NSString
    ) -> (minutes: Double, halfStepMinutes: Double)? {
        let hoursText = ns.substring(with: match.range(withName: "hours"))
        guard let hours = Double(hoursText) else { return nil }
        let minutesRange = match.range(withName: "minutes")
        guard minutesRange.location != NSNotFound else {
            return (hours * 60, ReplyNumberGrounding.roundingHalfStep(of: hoursText, before: "") * 60)
        }
        let minutes = Double(ns.substring(with: minutesRange)) ?? 0
        return (hours * 60 + minutes, ReplyNumberGrounding.roundingHalfStep(of: ns.substring(with: minutesRange), before: ""))
    }

    /// "6 hours and 55 minutes" when the claim spelled its units out, else
    /// "6h 55m".
    static func sleepDurationText(_ minutes: Double, longForm: Bool) -> String {
        let total = Int(minutes.rounded())
        let (hours, rest) = (total / 60, total % 60)
        guard longForm else { return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m" }
        let hourText = hours == 1 ? "1 hour" : "\(hours) hours"
        guard rest > 0 else { return hourText }
        return hourText + (rest == 1 ? " and 1 minute" : " and \(rest) minutes")
    }

    /// "sleep efficiency of 95%", "efficiency was 95%", "95% sleep
    /// efficiency", "95% efficient". The bare forms count only in a sentence
    /// about sleep. Held to the rounding the claim is written to.
    private static func sleepEfficiencyDiscrepancies(in text: String, efficiency: Double) -> [Discrepancy] {
        let check = ClaimCheck(
            actual: efficiency, metric: "sleep_efficiency", referent: .overnight, sensitivity: .appleHealth
        ) { "\(Int($0.rounded()))%" }
        let found = claimsMatching(
            in: text,
            pattern: #"\b(?:sleep\s+)?efficiency(?:\s+(?:of|was|is|at|came\s+in\s+at|reached|hit))*\s*:?\s+(?:(?:about|around|roughly|nearly|almost|just)\s+)?(?<claim>(?<value>\d{1,3}(?:\.\d+)?)\s*%)"#,
            check: check
        ) + claimsMatching(
            in: text,
            pattern: #"(?<claim>(?<value>\d{1,3}(?:\.\d+)?)\s*%)\s+(?:sleep\s+)?efficien(?:cy|t)\b"#,
            check: check
        )
        return found.filter { isInSleepSentence($0.range, in: text) }
    }

    /// True when the sentence holding `range` is about sleep.
    private static func isInSleepSentence(_ range: Range<String.Index>, in text: String) -> Bool {
        sentence(containing: range, in: text, matches: #"\b(?:sleep|slept|asleep)\b"#)
    }

    /// True when the claim's clause states a norm or advice, or names
    /// another night, rather than describing last night: "adults need 7 to 9
    /// hours", "7-9 hours a night", "the recommended 85%", "on September 3
    /// you slept 6 hours", "over the past 3 nights". The sentence is read up
    /// to the end of the claim's own clause, as `isAboutTheCurrentValue`
    /// reads it: in "You slept 5 hours, so I recommend 8 tonight" the advice
    /// is about another number, and the 5 hours is still checked.
    private static func isNotAboutLastNight(_ range: Range<String.Index>, in text: String) -> Bool {
        sentence(containing: range, in: text, matches: generalSleepMarkers, throughClause: true)
            || sentence(containing: range, in: text, matches: otherNightMarkers, throughClause: true)
    }

    private static let generalSleepMarkers =

        #"\b(?:need|needs|recommend(?:s|ed|ation)?|adults?|most\s+people|guidelines?|per\s+night|a\s+night|each\s+night|every\s+night|nightly|to\s+\d)\b|\d\s*[-–]\s*\d"#

    /// Dates, weekdays and spans of nights. "May" is left out: as a verb it
    /// is far more common than the month.
    private static let otherNightMarkers =

        #"\b(?:january|february|march|april|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sept?|oct|nov|dec|monday|tuesday|wednesday|thursday|friday|saturday|sunday|night\s+of|that\s+night|nights|weeks?|month)\b|\d{1,2}/\d{1,2}|\d{4}-\d{2}-\d{2}"#

    /// Sleep duration and efficiency. Source of truth: the session
    /// `get_sleep` "latest" answers from (`OvernightArchive.latest`), read the
    /// way the Recovery Score detail and Flo's own context read it
    /// (`nightSleepMinutes`, `measuredSleepEfficiency`), so a correction puts
    /// back the number the user sees on screen and the model was given. The
    /// archive is read only when the text talks about sleep, and never for a
    /// reply from a provider not given Apple Health: its copy of the night
    /// holds no sleep figure (`HealthDataShaping`), so there is nothing to
    /// correct to, and reading the archive for it would only cost the main
    /// actor.
    @MainActor
    static func lastNightSleepDiscrepancies(in text: String, state: AppState) -> [Discrepancy] {
        guard !state.sharing.withholdsAppleHealth,
              text.range(of: #"\b(?:sleep|slept|asleep|efficien)"#, options: [.regularExpression, .caseInsensitive]) != nil,
              let sleep = latestOvernightSleep(in: FactArchive(state.archive, sharing: state.sharing)) else { return [] }
        return sleepDiscrepancies(
            in: text, nightMinutes: sleep.nightSleepMinutes, efficiency: sleep.measuredSleepEfficiency
        )
    }

    /// The frozen sleep of the night `get_sleep` "latest" answers about, or
    /// nil. Never an older night: when that night has no frozen snapshot yet
    /// (not accepted, or sleep synced after acceptance) `get_sleep` answers
    /// from a live HealthKit read this cannot see, so nothing is checked. A
    /// nap or quick reading is not last night.
    @MainActor
    private static func latestOvernightSleep(in archive: FactArchive) -> SleepData? {
        guard let session = OvernightArchive.latest(archive), session.sessionType == .overnight,
              let sleep = session.sleepSnapshot, sleep.nightSleepMinutes > 0 else { return nil }
        return sleep
    }
}
