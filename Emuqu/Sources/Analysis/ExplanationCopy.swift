// The sentences of the "What This Means" paragraph, one builder per HRV band.

import Foundation

/// The "What This Means" paragraph, one builder per HRV band, in
/// `NarrativeLanguage`. Each joins its sentences with a space.
enum ExplanationCopy {
    /// What the builders read, numbers already formatted. A struct rather
    /// than a dozen parameters: SwiftLint caps a signature at seven.
    /// A marker the night did not produce is nil, and no sentence that
    /// needs it is chosen.
    struct Inputs {
        let rmssd: String
        let stress: Double?
        let lfhf: Double?
        let dfa: Double?
        /// " (below average for your age)", or empty.
        let ageNote: String
        let isShortSleep: Bool
        let isGoodSleep: Bool
        let isFragmented: Bool
        let isConsolidated: Bool
        let awakeMinutes: String
        let sleepFormatted: String
        let sleepContext: String?
    }

    /// The population age band, written to sit mid-sentence.
    static func agePhrase(_ category: RMSSDCategory) -> String {
        switch category {
        case .excellent: String(localized: "well above average for your age", bundle: NarrativeLanguage.bundle)
        case .good: String(localized: "above average for your age", bundle: NarrativeLanguage.bundle)
        case .fair: String(localized: "typical for your age", bundle: NarrativeLanguage.bundle)
        case .reduced: String(localized: "below average for your age", bundle: NarrativeLanguage.bundle)
        case .low: String(localized: "significantly below average for your age", bundle: NarrativeLanguage.bundle)
        }
    }

    static func low(_ v: Inputs) -> String {
        let opening = String(localized: "Your HRV is low at \(v.rmssd)ms\(v.ageNote).", bundle: NarrativeLanguage.bundle)
        if v.isShortSleep {
            return join(opening, String(localized: "With only \(v.sleepFormatted) of sleep, your body hasn't had adequate time to recover. This is the most likely explanation for your low HRV.", bundle: NarrativeLanguage.bundle))
        }
        let reason = if exceeds(v.stress, HRVThresholds.stressIndexHigh) {
            String(localized: "Combined with high stress markers, this pattern is most often seen after hard training, very short or poor sleep, alcohol, heavy stress or travel, and sometimes at the start of an illness.", bundle: NarrativeLanguage.bundle)
        } else if exceeds(v.lfhf, HRVThresholds.lfHfSympatheticDominance) {
            String(localized: "Your LF/HF ratio is well above its usual resting range too. That pattern turns up with mental or emotional stress, poor sleep quality, alcohol, and sometimes the start of an illness — though the ratio also moves with breathing rate, so read it alongside the rest.",
                bundle: NarrativeLanguage.bundle)
        } else {
            String(localized: "This suggests your parasympathetic (rest-and-digest) system is suppressed. Common causes include heavy recent training load, short or poor sleep, alcohol, ongoing stress, and sometimes the start of an illness.", bundle: NarrativeLanguage.bundle)
        }
        return join(opening, reason, v.sleepContext)
    }

    static func reduced(_ v: Inputs) -> String {
        let opening = String(localized: "Your HRV is reduced at \(v.rmssd)ms\(v.ageNote).", bundle: NarrativeLanguage.bundle)
        if v.isShortSleep {
            return join(opening, String(localized: "Your short sleep duration (\(v.sleepFormatted)) is likely contributing to incomplete recovery.", bundle: NarrativeLanguage.bundle))
        }
        if v.isFragmented {
            return join(opening, String(localized: "Fragmented sleep (\(v.awakeMinutes) min awake) may be preventing deep recovery even with adequate duration.", bundle: NarrativeLanguage.bundle))
        }
        let reason = if exceeds(v.dfa, HRVThresholds.dfaAlpha1Fatigue) {
            String(localized: "The reduced complexity in your heart rhythm suggests fatigue or incomplete recovery from recent demands.", bundle: NarrativeLanguage.bundle)
        } else if exceeds(v.stress, HRVThresholds.stressIndexElevated) {
            String(localized: "Elevated stress markers suggest your body is working harder than usual to maintain balance.", bundle: NarrativeLanguage.bundle)
        } else {
            String(localized: "This may reflect accumulated fatigue, short sleep, alcohol, mild dehydration or stress, and occasionally the start of an illness.", bundle: NarrativeLanguage.bundle)
        }
        return join(opening, reason, v.sleepContext)
    }

    /// The closing sentence never reads an autonomic-state verdict ("your
    /// nervous system is well-balanced") off the markers: see
    /// `ansBalanceFindings` for why.
    static func excellent(_ v: Inputs) -> String {
        let opening = String(localized: "Your HRV of \(v.rmssd)ms indicates strong vagal tone and excellent recovery capacity\(v.ageNote).", bundle: NarrativeLanguage.bundle)
        let reason = if v.isGoodSleep, !v.isFragmented, v.isConsolidated {
            String(localized: "Quality sleep (\(v.sleepFormatted)) combined with stable, sustained recovery patterns means you're fully ready for demands.", bundle: NarrativeLanguage.bundle)
        } else if v.isShortSleep {
            String(localized: "However, with only \(v.sleepFormatted) of sleep, treat this as capacity rather than a green light.", bundle: NarrativeLanguage.bundle)
        } else if !v.isConsolidated {
            String(localized: "The pattern shows capacity but wasn't sustained long enough to confirm full readiness. Listen to your body.", bundle: NarrativeLanguage.bundle)
        } else {
            String(localized: "Your beat-to-beat variation is in a good place relative to your own recent nights.", bundle: NarrativeLanguage.bundle)
        }
        return join(opening, reason)
    }

    /// With neither good nor short sleep, the sleep note (fragmented or
    /// inefficient sleep, if either) is all that follows the opening.
    static func good(_ v: Inputs) -> String {
        let opening = String(localized: "Your HRV of \(v.rmssd)ms is good\(v.ageNote).", bundle: NarrativeLanguage.bundle)
        if v.isGoodSleep, !v.isFragmented {
            return join(opening, String(localized: "Combined with quality sleep, you're well-positioned for activity today.", bundle: NarrativeLanguage.bundle))
        }
        if v.isShortSleep {
            return join(opening, String(localized: "With better sleep, you could see even stronger recovery.", bundle: NarrativeLanguage.bundle))
        }
        return join(opening, v.sleepContext)
    }

    /// No sentence reads sympathetic activation or balance off LF/HF; the
    /// key findings already say where the ratio sits.
    static func fair(_ v: Inputs) -> String {
        let opening = String(localized: "Your HRV of \(v.rmssd)ms is in a moderate range\(v.ageNote).", bundle: NarrativeLanguage.bundle)
        if v.isShortSleep {
            return join(opening, String(localized: "With only \(v.sleepFormatted) of sleep, your HRV may improve with better rest.", bundle: NarrativeLanguage.bundle))
        }
        return join(opening, v.sleepContext)
    }

    /// A marker above `threshold`; false when the marker is missing. The
    /// advice steps read their markers through it too.
    static func exceeds(_ marker: Double?, _ threshold: Double) -> Bool {
        marker.map { $0 > threshold } ?? false
    }

    private static func join(_ sentences: String?...) -> String {
        sentences.compactMap { $0 }.joined(separator: " ")
    }
}
