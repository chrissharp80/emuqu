import Foundation

/// Every sentence the VO2max surfaces show (section 13), in one place so the
/// wording stays consistent and each is translated once.
enum VO2MaxCopy {
    static func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0)).locale(LanguageManager.appLocale))
    }

    static func monthYear(_ date: Date) -> String {
        date.formatted(Date.FormatStyle().month(.wide).year().locale(LanguageManager.appLocale))
    }

    static var computing: String { String(localized: "Working out your VO2max…", bundle: LanguageManager.appBundle) }
    static var setupPrompt: String { String(localized: "Answer a few questions to start your VO2max estimate from your workouts.", bundle: LanguageManager.appBundle) }
    static var setupButton: String { String(localized: "Start", bundle: LanguageManager.appBundle) }
    static var medicationHidden: String { String(localized: "VO2max isn't shown while you take a medication that limits heart rate.", bundle: LanguageManager.appBundle) }
    static var notMedical: String { String(localized: "This is a fitness estimate, not a medical measurement.", bundle: LanguageManager.appBundle) }

    static func range(_ lower: Double, _ upper: Double) -> String {
        String(localized: "Likely \(number(lower)) to \(number(upper)) mL/kg/min", bundle: LanguageManager.appBundle)
    }

    static func checkValue(_ field: VO2InputField) -> String {
        switch field {
        case .weight: String(localized: "Add or check your body weight in Settings to see your VO2max.", bundle: LanguageManager.appBundle)
        case .restingHeartRate: String(localized: "Your resting heart rate is missing or out of range. Check it in Settings or Apple Health.", bundle: LanguageManager.appBundle)
        case .maxHeartRate: String(localized: "Your max heart rate is missing or too close to your resting heart rate. Check it in Settings.", bundle: LanguageManager.appBundle)
        case .age: String(localized: "Add or check your birthday in Settings to see your VO2max.", bundle: LanguageManager.appBundle)
        }
    }

    static func stage(_ stage: VO2DisplayStage) -> String {
        switch stage {
        case .startingEstimate: String(localized: "This is a rough starting guess from your body data. It could be well off. It gets better as you record workouts.", bundle: LanguageManager.appBundle)
        case .learning: String(localized: "Still learning you. This number could be well off.", bundle: LanguageManager.appBundle)
        case .estimated: String(localized: "Estimated from your workouts", bundle: LanguageManager.appBundle)
        case let .anchoredByLabTest(date): String(localized: "Anchored by lab test, \(monthYear(date))", bundle: LanguageManager.appBundle)
        case let .anchoredByRampTest(date): String(localized: "Anchored by ramp test, \(monthYear(date))", bundle: LanguageManager.appBundle)
        case .hiddenForMedication: medicationHidden
        }
    }

    static func trendStatus(_ status: VO2TrendStatus) -> String {
        switch status {
        case .improving: String(localized: "Improving", bundle: LanguageManager.appBundle)
        case .declining: String(localized: "Declining", bundle: LanguageManager.appBundle)
        case .steady: String(localized: "Steady", bundle: LanguageManager.appBundle)
        case .noClearChange: String(localized: "No clear change", bundle: LanguageManager.appBundle)
        case .notEnoughHistory: String(localized: "Not enough history", bundle: LanguageManager.appBundle)
        case .notEnoughRecentWorkouts: String(localized: "Not enough recent workouts", bundle: LanguageManager.appBundle)
        }
    }

    static func trendLine(weeks: Int, _ status: VO2TrendStatus) -> String {
        String(localized: "\(weeks) weeks: \(trendStatus(status))", bundle: LanguageManager.appBundle)
    }

    static func weightLine(_ part: Double) -> String {
        String(localized: "\(number(abs(part))) mL/kg/min of the change came from body weight, not fitness.", bundle: LanguageManager.appBundle)
    }

    static func usefulMinutes(_ minutes: Double) -> String {
        String(localized: "Last workout: \(Int(minutes.rounded())) useful minutes", bundle: LanguageManager.appBundle)
    }

    static func outcome(_ outcome: VO2WorkoutOutcome) -> String {
        switch outcome {
        case .used: String(localized: "It counted toward your VO2max.", bundle: LanguageManager.appBundle)
        case .tooLittleEvidence: String(localized: "Not used: too few minutes of steady, hard enough effort to read.", bundle: LanguageManager.appBundle)
        case .doesNotMatch: String(localized: "Not used: heart rate did not match the effort.", bundle: LanguageManager.appBundle)
        case .solverFailure: String(localized: "Not used: the numbers could not be worked out.", bundle: LanguageManager.appBundle)
        case let .notUsed(reason): notUsed(reason)
        case let .invalidInput(field): checkValue(field)
        }
    }

    static func notUsed(_ reason: VO2NotUsedReason) -> String {
        switch reason {
        case .trekkingPoles: String(localized: "Not used: trekking poles change the effort.", bundle: LanguageManager.appBundle)
        case .indoor: String(localized: "Not used: indoor workouts have no hills to read.", bundle: LanguageManager.appBundle)
        case .rideWithoutPower: String(localized: "Not used: rides need a power meter.", bundle: LanguageManager.appBundle)
        case .missingHeartRate: String(localized: "Not used: heart rate was missing for too much of it.", bundle: LanguageManager.appBundle)
        case .heartRateLimitingMedication: medicationHidden
        case .noAltitude, .noTimedTrack: String(localized: "Not used: no reliable altitude was recorded.", bundle: LanguageManager.appBundle)
        case .waitingForMaxHeartRateAnswer: String(localized: "Waiting for your answer about max heart rate.", bundle: LanguageManager.appBundle)
        case .restingSourceDisagrees: String(localized: "Not used: your resting heart rate sources disagree.", bundle: LanguageManager.appBundle)
        case .beforeFirstWeight: String(localized: "Not used: no body weight was recorded by then.", bundle: LanguageManager.appBundle)
        case .duplicate: String(localized: "Not used: another copy of this workout was used.", bundle: LanguageManager.appBundle)
        }
    }

    static func question(reading: Int, current: Int, fromAge: Bool) -> String {
        if fromAge {
            return String(localized: "You hit \(reading). Your max heart rate is estimated at \(current) from your age. Change it to \(reading)?", bundle: LanguageManager.appBundle)
        }
        return String(localized: "You hit \(reading). Your max heart rate is set to \(current). Change it to \(reading)?", bundle: LanguageManager.appBundle)
    }

    static var questionFootnote: String { String(localized: "Your heart rate zones and training load will use the new value from then on.", bundle: LanguageManager.appBundle) }
    static var yes: String { String(localized: "Yes, change it", bundle: LanguageManager.appBundle) }
    static var no: String { String(localized: "No, keep it", bundle: LanguageManager.appBundle) }

    static func maxHeartRate(_ value: Double, source: VO2MaxHeartRateSource) -> String {
        let bpm = Int(value.rounded())
        switch source {
        case .maximalTest: return String(localized: "Max heart rate in use: \(bpm) bpm, from a maximal test", bundle: LanguageManager.appBundle)
        case .typedOrAccepted: return String(localized: "Max heart rate in use: \(bpm) bpm, from your settings", bundle: LanguageManager.appBundle)
        case .ageFormula: return String(localized: "Max heart rate in use: \(bpm) bpm, estimated from your age", bundle: LanguageManager.appBundle)
        }
    }

    static func hillFactor(_ factor: Double) -> String {
        let percent = Int(((factor - 1) * 100).rounded())
        return String(localized: "Your hill cost: \(percent)% compared with average", bundle: LanguageManager.appBundle)
    }

    static var methodsDisagree: String { String(localized: "A simple walking formula disagrees with this estimate by more than 10 mL/kg/min. Treat the number with extra caution.", bundle: LanguageManager.appBundle) }

    static var liveLabel: String { String(localized: "VO2max now", bundle: LanguageManager.appBundle) }

    /// The live number, or the stored one while collecting; a dash before any.
    static func liveValue(_ reading: VO2LiveReading?) -> String {
        switch reading {
        case let .live(value, _), let .collecting(value), let .doesNotMatch(value): number(value.vo2max)
        case nil: "–"
        }
    }

    static func liveCaption(_ reading: VO2LiveReading?) -> String? {
        switch reading {
        case let .live(_, minutes): String(localized: "\(Int(minutes.rounded())) useful min", bundle: LanguageManager.appBundle)
        case .collecting: String(localized: "Collecting", bundle: LanguageManager.appBundle)
        case .doesNotMatch: String(localized: "Heart rate doesn't match the effort", bundle: LanguageManager.appBundle)
        case nil: nil
        }
    }

    static func setupNeed(_ need: VO2SetupNeed) -> String {
        switch need {
        case .medication: setupPrompt
        case .birthday: String(localized: "Add your birthday in Settings › Biometrics to start your VO2max estimate.", bundle: LanguageManager.appBundle)
        case .sex: String(localized: "Set sex to male or female in Settings › Biometrics. The estimate's equations need one of the two.", bundle: LanguageManager.appBundle)
        }
    }

    static var testNotUsed: String { String(localized: "Not used: check this value", bundle: LanguageManager.appBundle) }

    static func validRange(_ kind: VO2TestKind) -> String {
        kind == .rampTest
            ? String(localized: "Enter a power from 50 to 600 W.", bundle: LanguageManager.appBundle)
            : String(localized: "Enter a VO2max from 15 to 90.", bundle: LanguageManager.appBundle)
    }
}
