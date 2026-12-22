// The result of analysing an HRV recording: its window, metrics, training
// context and whole-recording heart rate figures.

import Foundation

/// Complete HRV analysis result for a window
struct HRVAnalysisResult: Codable, Sendable {
    let windowStart: Int
    let windowEnd: Int
    let timeDomain: TimeDomainMetrics
    let frequencyDomain: FrequencyDomainMetrics?
    let nonlinear: NonlinearMetrics
    let ansMetrics: ANSMetrics?
    let artifactPercentage: Double
    let cleanBeatCount: Int
    let analysisDate: Date

    // Window selection info (for display)
    var windowStartMs: Int64?
    var windowEndMs: Int64?
    var windowMeanHR: Double?
    var windowHRStability: Double?
    var windowSelectionReason: String?
    /// How the window was chosen, with the numbers `windowSelectionReason`
    /// names. Nil on results saved before it was kept.
    var windowSelection: WindowSelection?
    /// Relative position of analysis window within sleep episode (0.0-1.0)
    var windowRelativePosition: Double?
    /// Whether the window represents consolidated recovery (sustained plateau AND stable HR)
    /// This distinguishes true readiness from mere high HRV capacity
    var isConsolidated: Bool?
    /// Whether the window shows organized parasympathetic control (DFA α1 ~0.75-1.0, low LF/HF)
    /// vs high variability without organization (capacity, not recovery)
    var isOrganizedRecovery: Bool?
    /// Classification label for the selected window (Organized Recovery vs High Variability)
    var windowClassification: String?
    /// All organized-recovery zones found in the 30–70% sleep band.
    /// Used by the overnight chart to paint green highlights showing where
    /// organized parasympathetic control was detected — so the user can see
    /// at a glance where recovery lives instead of trial-and-error with
    /// manual window selection.
    var organizedRecoveryZones: [TimeRange]?

    /// A simple millisecond time range, Codable for archive persistence.
    struct TimeRange: Codable, Equatable {
        let startMs: Int64
        let endMs: Int64
    }

    /// Peak autonomic capacity - highest sustained HRV values observed during the night
    /// This represents physiological capacity, separate from readiness assessment
    var peakCapacity: PeakCapacity?
    /// Training context snapshot - ATL/CTL/TSB frozen at time of this reading
    var trainingContext: TrainingContext?
    /// Provenance: which sleep segment this analysis covers (e.g., "Segment 2 (6:30–9:00 AM)")
    var analysisSegmentLabel: String?
    /// Provenance: whether this result came from a reanalysis (vs original analysis)
    var isReanalysis: Bool?

    /// Whole-session HR summary computed across the FULL recording (not just the
    /// analysis window). The user reasons about "what was my nadir last night"
    /// over the whole night, not over a 5-minute slice. Persisted on the result
    /// so the AI assistant, history view, and exports all see the same value
    /// without needing to re-scan the RR series. `nadirTimeMs` is relative to
    /// session start; pair with `RRSeries.wallClockTime(forTMs:)` for clock time.
    var overnightNadirHR: Double?
    var overnightNadirTimeMs: Int64?
    var overnightMinHR: Double?
    var overnightMaxHR: Double?
    var overnightMeanHR: Double?

    /// Provenance: the metrics in this result that were estimated rather
    /// than measured or read from a file, as `EstimatedMetric` raw values.
    /// Nil for every result the analysis pipeline computes. Raw strings, not
    /// the enum, so a name a newer build adds does not fail the decode.
    var estimatedMetrics: [String]?
}

extension HRVAnalysisResult {
    /// The heart rate shown as the reading's average ("Avg HR", "Mean HR"):
    /// the mean over the whole recording, artifact beats excluded, as every
    /// mainstream sleep tracker shows it. A result saved before the whole-
    /// recording mean was kept falls back to the analysis-window mean.
    /// Baseline comparisons (sleep HR, resting HR, trends) keep using
    /// `timeDomain.meanHR`, the window mean the baseline is built from.
    var recordingMeanHR: Double {
        overnightMeanHR ?? timeDomain.meanHR
    }

    /// The lowest heart rate over the whole recording (the lowest 30-second
    /// rolling mean, so one long beat cannot set it), shown beside
    /// `recordingMeanHR`; the analysis window's minimum for an older result.
    var recordingMinHR: Double {
        overnightMinHR ?? timeDomain.minHR
    }

    /// The highest heart rate over the whole recording, shown beside
    /// `recordingMeanHR`; the analysis window's maximum for an older result.
    var recordingMaxHR: Double {
        overnightMaxHR ?? timeDomain.maxHR
    }
}
