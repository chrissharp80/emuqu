// The Coach Report's heart rate recovery paragraph: the drop after Stop or
// from the peak, and how a one-minute drop reads against the bands.

import CoreLocation
import Foundation

extension CoachReportGenerator {
    static func recoveryParagraph(meta: WorkoutMetadata, hrrBaseline: HRRBaseline) -> String? {
        guard let hrr = meta.hrrReadings(shownFrom: hrrBaseline),
              let one = hrr.bestAtOneMinute
        else { return nil }
        if one.measuredFrom == .peak { return peakRecoveryParagraph(hrr, one: one) }
        let drop = one.shownDrop
        // Apple's one-minute value is measured from its own end-of-workout
        // reference, so the stop-rate pair this capture never measured is not
        // quoted with it.
        let measured = one.provenance == .healthKitComputed
            ? String(localized: "**Recovery:** Apple Health recorded a \(drop) bpm drop in the first minute after the workout.", bundle: LanguageManager.appBundle)
            : stopRecoveryLine(one, two: hrr.recoveryAtTwoMinutes)
        // As on the PDF, a drop of zero or less is not read against the bands.
        guard drop > 0 else { return measured }
        return measured + " " + hrrRecoverySentence(oneMinuteDrop: drop)
    }

    /// The first minute after Stop as it went: a drop, or no drop, or a rise
    /// when the heart rate one minute on was above the rate at Stop. The
    /// two-minute drop is added only when there is one and the heart rate
    /// did not rise again after the first minute (`recoveryAtTwoMinutes`).
    private static func stopRecoveryLine(_ one: HRRSample, two: HRRSample?) -> String {
        let (drop, peak, after) = (one.shownDrop, one.referenceHR, one.hr)
        if drop < 0 {
            return String(localized: "**Recovery:** Your heart rate rose \(-drop) bpm in the first minute after you stopped (\(peak) → \(after)).", bundle: LanguageManager.appBundle)
        }
        if drop == 0 {
            return String(localized: "**Recovery:** Your heart rate had not come down one minute after you stopped (\(peak) → \(after)).", bundle: LanguageManager.appBundle)
        }
        if let two, two.drop > 0 {
            return String(localized: "**Recovery:** Your heart rate dropped \(drop) bpm in the first minute after you stopped (\(peak) → \(after)) and \(two.drop) bpm by two minutes.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "**Recovery:** Your heart rate dropped \(drop) bpm in the first minute after you stopped (\(peak) → \(after)).", bundle: LanguageManager.appBundle)
    }

    /// A drop measured from the workout's peak names its reference and is not
    /// read against the bands, which were set on the heart rate at Stop
    /// (register `hrr-from-session-peak`). Apple's one-minute value is quoted
    /// without the +60 s rate the app derived for it.
    private static func peakRecoveryParagraph(_ hrr: [HRRSample], one: HRRSample) -> String {
        let (drop, peak, after) = (one.shownDrop, one.referenceHR, one.hr)
        if one.provenance == .healthKitComputed {
            return String(localized: "**Recovery:** Measured from your peak heart rate of \(peak) bpm with Apple Health's one-minute value, your heart rate fell \(drop) bpm in the first minute.", bundle: LanguageManager.appBundle)
        }
        return hrr.recoveryAtTwoMinutes.map {
            String(localized: "**Recovery:** Measured from your peak heart rate of \(peak) bpm, your heart rate was \(after) bpm one minute after you stopped, \(drop) bpm lower, and \($0.shownDrop) bpm lower by two minutes.", bundle: LanguageManager.appBundle)
        } ?? String(localized: "**Recovery:** Measured from your peak heart rate of \(peak) bpm, your heart rate was \(after) bpm one minute after you stopped, \(drop) bpm lower.", bundle: LanguageManager.appBundle)
    }

    /// How to read a one-minute heart-rate-recovery drop. The 25 / 18 / 12 bpm
    /// cutoffs are the conventional clinical/athletic ones. The 12 bpm one is
    /// Cole 1999 (NEJM): after symptom-limited maximal testing, against a
    /// mortality endpoint. A self-paced session is not that test, so the line
    /// under it states that context instead of naming causes (science
    /// register: `hrr-12bpm-band`).
    private static func hrrRecoverySentence(oneMinuteDrop drop: Int) -> String {
        switch drop {
        case 25...:
            String(localized: "That's excellent autonomic recovery — vagal reactivation is strong, a classic well-trained aerobic profile.", bundle: LanguageManager.appBundle)
        case 18 ..< 25:
            String(localized: "That's solid recovery, in line with a fit aerobic athlete.", bundle: LanguageManager.appBundle)
        case 12 ..< 18:
            String(localized: "That's moderate recovery — there's headroom to improve aerobic conditioning.", bundle: LanguageManager.appBundle)
        default:
            String(localized: "That's under 12 bpm. Cole (1999) set that cut-off after maximal treadmill tests, so after a self-paced session compare it with your usual drop rather than read it as a verdict.", bundle: LanguageManager.appBundle)
        }
    }
}
