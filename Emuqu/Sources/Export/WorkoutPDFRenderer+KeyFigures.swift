// The formatted figures the report pages print (pace, peak HR, calories, best split,
// efficiency, HRR) and the alpha-1 band totals behind them.

import CoreGraphics
import CoreLocation
import Foundation
import MapKit
import PDFKit
import UIKit

extension WorkoutPDFRenderer {
    /// The best 1-minute HRR drop for the key-metrics grid, or "—". A drop
    /// measured from the workout's peak says so.
    func oneMinuteHRRString() -> String {
        guard let one = report.hrrReadings?.bestAtOneMinute else { return "—" }
        guard one.measuredFrom == .peak else { return "\(one.drop) bpm" }
        return String(localized: "\(one.shownDrop) bpm from peak", bundle: LanguageManager.appBundle)
    }

    /// Efficiency factor as stored is speed in m/s ÷ bpm (about 0.02); shown
    /// as m/min per beat (about 1–2) so two decimals carry information.
    static func efficiencyFactorText(_ ef: Double) -> String {
        String(format: "%.2f", locale: LanguageManager.appLocale, ef * 60)
    }

    /// The "strong" bar for the efficiency bullet, in m/min per beat: about
    /// Friel's 1.8 yards/min per beat for running. Speed-based EF only means
    /// anything for running, so the bullet is limited to running sports.
    static let strongRunningEfficiency = 1.65

    /// Distance over moving time, so a stop mid-run does not slow the pace.
    func avgPaceString() -> String {
        guard let dist = report.session.workoutMetadata?.distanceMeters, dist > 100,
              let dur = report.session.activeWorkoutSeconds, dur > 10 else { return "—" }
        return report.units.formatPace(elapsedSec: Int(dur), distanceMeters: dist) ?? "—"
    }

    func peakHRString() -> String {
        let samples = report.session.workoutMetadata?.samples ?? []
        if let peak = samples.compactMap({ $0.heartRate }).max() { return "\(peak) bpm" }
        return "—"
    }

    /// The workout's active energy (`WorkoutEnergy.activeKilocalories(of:)`),
    /// the figure written to Apple Health's Active Energy; paused time burns
    /// nothing here.
    func calorieString() -> String {
        guard let kcal = WorkoutEnergy.activeKilocalories(of: report.session.workoutMetadata, settingsWeightKg: report.userBodyWeightKg)
        else { return "—" }
        return String(format: "%.0f kcal", locale: LanguageManager.appLocale, kcal)
    }

    /// Fastest full split from the same splits the table shows
    /// (`resolvedSplitsForPDF`); a short last split does not count.
    func bestSplitString() -> String {
        let splits = resolvedSplitsForPDF()
        guard let fullDistance = splits.map(\.distanceMeters).max(), fullDistance > 0 else { return "—" }
        let paced = splits.compactMap { s -> Double? in
            guard s.distanceMeters >= fullDistance * 0.99, let p = s.averagePaceSecPerKm, p > 0 else { return nil }
            return p
        }
        guard let best = paced.min() else { return "—" }
        return report.units.formatPace(secondsPerMeter: best / 1_000) ?? "—"
    }

    /// The mean α1 the statistics table prints (`alpha1Stats`, beat-artifact
    /// samples left out), so page 1 and page 2 agree.
    func alphaAvgString() -> String {
        guard let avg = alpha1Stats().avgAlpha1 else { return "—" }
        return String(format: "%.2f", locale: LanguageManager.appLocale, avg)
    }

    func provenanceLabel(_ p: HRRSample.Provenance) -> String {
        switch p {
        case .strap: return String(localized: "strap", bundle: LanguageManager.appBundle)
        case .watchSamples: return "Apple Watch"
        case .healthKitComputed: return "Apple Health"
        }
    }

    struct Alpha1Stats {
        let avgAlpha1: Double?
        let maxAlpha1: Double?
        let minAlpha1: Double?
        let secondsBelowAT1: Int
        let secondsBetween: Int
        let secondsAboveAT2: Int
        var totalSec: Int { secondsBelowAT1 + secondsBetween + secondsAboveAT2 }
        /// The effort the summary's chip shows.
        var effort: SessionEffort? {
            SessionEffort(.init(easy: secondsBelowAT1, threshold: secondsBetween, veryHard: secondsAboveAT2))
        }
    }

    /// Band seconds from the calculation the on-screen α1 card and the
    /// stored snapshot use (`Alpha1ReportCards.alpha1BandTotals`), and the
    /// mean/min/max of the α1 samples outside a beat-artifact dip
    /// (`Alpha1ReportCards.ectopicShadows(in:)`).
    func alpha1Stats() -> Alpha1Stats {
        let samples = report.session.workoutMetadata?.samples ?? []
        let shadows = Alpha1ReportCards.ectopicShadows(in: samples)
        let bands = Alpha1ReportCards.alpha1BandTotals(samples: samples, shadows: shadows)
        let clean = samples.compactMap { sample -> Double? in
            guard let alpha = sample.alpha1, !Self.isBeatArtifact(sample, shadows: shadows) else { return nil }
            return alpha
        }
        return Alpha1Stats(
            avgAlpha1: clean.isEmpty ? nil : clean.reduce(0, +) / Double(clean.count),
            maxAlpha1: clean.max(),
            minAlpha1: clean.min(),
            secondsBelowAT1: bands.belowAT1,
            secondsBetween: bands.between,
            secondsAboveAT2: bands.aboveAT2
        )
    }

    /// Whether the sample falls inside a beat-artifact dip of the α1 trace.
    private static func isBeatArtifact(_ sample: WorkoutSample, shadows: [Alpha1ReportCards.EctopicShadow]) -> Bool {
        shadows.contains { $0.contains(offsetSec: sample.offsetSec) }
    }

    /// The first sustained downward AT1 crossing, from the detector the
    /// on-screen α1 card uses (`Alpha1ReportCards.AT1CrossDetector` through
    /// `alpha1BandTotals`): 120 s warmup + 180 s sustain, with the same
    /// sample timing and beat-artifact exclusion.
    /// The sustain length is deliberately > the α1 rolling-window length so
    /// a single ectopic beat (which contaminates exactly one
    /// window-length of samples) cannot satisfy the sustain check. 180 s
    /// aligns with Rogers & Gronwald's >= 3-min ramp-phase protocol.
    ///
    /// A downward crossing needs α1 to have been at or above 0.75 after the
    /// warm-up first; a session already below it at 2:00 never crossed, and
    /// must not report its 2:00 heart rate as the LT1 estimate.
    func firstDownwardAT1Crossing() -> (offsetSec: Int, hr: Int?)? {
        let samples = report.session.workoutMetadata?.samples ?? []
        let shadows = Alpha1ReportCards.ectopicShadows(in: samples)
        guard let crossing = Alpha1ReportCards.alpha1BandTotals(samples: samples, shadows: shadows).firstCrossing else { return nil }
        return (offsetSec: crossing.0, hr: crossing.1)
    }
}
