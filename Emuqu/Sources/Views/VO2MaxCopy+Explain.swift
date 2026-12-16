import Foundation

/// The sentences that say how the estimate got to its number: its history,
/// each workout's part and where it started.
extension VO2MaxCopy {
    static var healthUnavailable: String {
        String(localized: "Apple Health couldn't be read. The app will try again.", bundle: LanguageManager.appBundle)
    }

    static var detailsButton: String { String(localized: "History and details", bundle: LanguageManager.appBundle) }
    static var historyTitle: String { String(localized: "History", bundle: LanguageManager.appBundle) }
    static var chartLabel: String { String(localized: "VO2max by week", bundle: LanguageManager.appBundle) }
    static var chartFootnote: String {
        String(localized: "The line is the estimate each week and the band its likely range. Dots mark workouts that counted.", bundle: LanguageManager.appBundle)
    }

    static var workoutsTitle: String { String(localized: "Workouts", bundle: LanguageManager.appBundle) }
    static var noWorkouts: String { String(localized: "No workouts read yet.", bundle: LanguageManager.appBundle) }
    static var workoutsFootnote: String {
        String(localized: "Tap a workout this app recorded to open its summary. Apple Health workouts don't open here.", bundle: LanguageManager.appBundle)
    }

    static var originTitle: String { String(localized: "How it got here", bundle: LanguageManager.appBundle) }

    static func day(_ date: Date) -> String {
        date.formatted(Date.FormatStyle().day().month(.abbreviated).year().locale(LanguageManager.appLocale))
    }

    static func decimal(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)).locale(LanguageManager.appLocale))
    }

    static func signed(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()).locale(LanguageManager.appLocale))
    }

    static func weight(_ kilograms: Double) -> String {
        Measurement(value: kilograms, unit: UnitMass.kilograms)
            .formatted(.measurement(width: .abbreviated, usage: .personWeight, numberFormatStyle: .number.precision(.fractionLength(0))).locale(LanguageManager.appLocale))
    }

    /// "Walk · 3 Dec 2026"; "Workout" when the sport was not kept.
    static func workoutTitle(_ row: VO2WorkoutRow) -> String {
        let sport = row.sport?.localizedName ?? String(localized: "Workout", bundle: LanguageManager.appBundle)
        return sport + " · " + day(row.date)
    }

    static func usefulMinutesCount(_ minutes: Double) -> String {
        String(localized: "\(Int(minutes.rounded())) useful minutes", bundle: LanguageManager.appBundle)
    }

    /// The estimate before and after a workout, with the change; the value
    /// after alone when there was none before it.
    static func movement(_ row: VO2WorkoutRow) -> String? {
        guard let after = row.vo2maxAfter else { return nil }
        guard let change = row.change else {
            return String(localized: "Estimate after: \(decimal(after))", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Estimate \(decimal(after - change)) → \(decimal(after)) (\(signed(change)))", bundle: LanguageManager.appBundle)
    }

    static func start(_ start: VO2StartSummary) -> String {
        let value = decimal(start.vo2max)
        let date = day(start.date)
        let mass = weight(start.weightKg)
        switch start.basis {
        case .bodyData, .bodyDataThenActivity:
            return String(localized: "Started at \(value) on \(date), from your age (\(start.age)), sex and weight (\(mass)).", bundle: LanguageManager.appBundle)
        case .bodyDataAndActivity:
            return String(localized: "Started at \(value) on \(date), from your age (\(start.age)), sex, weight (\(mass)), waist and activity answers.", bundle: LanguageManager.appBundle)
        }
    }

    /// The later step of the start: answers applied after it, or a test on its first day.
    static func startFollowUps(_ start: VO2StartSummary) -> [String] {
        var lines: [String] = []
        if case let .bodyDataThenActivity(date) = start.basis {
            lines.append(String(localized: "Your waist and activity answers were applied on \(day(date)).", bundle: LanguageManager.appBundle))
        }
        if let test = start.test, let after = start.afterTest {
            lines.append(test.isLabTest
                ? String(localized: "Your lab test on \(day(test.date)) then set it to \(decimal(after)).", bundle: LanguageManager.appBundle)
                : String(localized: "Your ramp test on \(day(test.date)) then set it to \(decimal(after)).", bundle: LanguageManager.appBundle))
        }
        return lines
    }

    static func usedCount(_ count: Int) -> String {
        String(localized: "Workouts used: \(count)", bundle: LanguageManager.appBundle)
    }

    static func notUsedCount(_ count: Int) -> String {
        String(localized: "Workouts not used: \(count)", bundle: LanguageManager.appBundle)
    }

    /// The hill factor in plain words: how much more or less a climb costs
    /// this person than the average walker.
    static func hillFactor(_ factor: Double) -> String {
        let percent = Int(((factor - 1) * 100).rounded())
        if percent > 0 {
            return String(localized: "Climbs cost you about \(percent)% more effort than the average walker.", bundle: LanguageManager.appBundle)
        }
        if percent < 0 {
            return String(localized: "Climbs cost you about \(-percent)% less effort than the average walker.", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Climbs cost you about the same effort as the average walker.", bundle: LanguageManager.appBundle)
    }
}
