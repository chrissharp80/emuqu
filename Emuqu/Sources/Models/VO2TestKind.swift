import Foundation

/// The three kinds of test a person can enter.
enum VO2TestKind: String, CaseIterable, Hashable {
    case labTreadmill
    case labBike
    case rampTest

    var title: String {
        switch self {
        case .labTreadmill: String(localized: "Lab test, treadmill", bundle: LanguageManager.appBundle)
        case .labBike: String(localized: "Lab test, bike", bundle: LanguageManager.appBundle)
        case .rampTest: String(localized: "Ramp test on a trainer", bundle: LanguageManager.appBundle)
        }
    }

    var valueLabel: String {
        self == .rampTest
            ? String(localized: "Power (W)", bundle: LanguageManager.appBundle)
            : String(localized: "VO2max (mL/kg/min)", bundle: LanguageManager.appBundle)
    }

    var explanation: String {
        switch self {
        case .labTreadmill, .labBike: String(localized: "From gas analysis in a lab. It sets the number far more firmly than workouts can.", bundle: LanguageManager.appBundle)
        case .rampTest: String(localized: "Rise 15 W each minute on a trainer until you cannot continue. Enter the average power of the last full 30 seconds.", bundle: LanguageManager.appBundle)
        }
    }

    func anchorKind(_ value: Double) -> VO2Anchor.Kind {
        switch self {
        case .labTreadmill: .labTreadmill(vo2max: value)
        case .labBike: .labBike(vo2max: value)
        case .rampTest: .rampTest(watts: value)
        }
    }

    /// The checks of section 9.5, made where the value is typed: a VO2max of
    /// 15 to 90, a ramp power of 50 to 600 W.
    var validRange: ClosedRange<Double> { self == .rampTest ? VO2AnchorUpdate.rampPower : VO2AnchorUpdate.anchorVO2max }

    func anchor(from text: String, on date: Date) -> VO2Anchor? {
        let style = FloatingPointFormatStyle<Double>(locale: LanguageManager.appLocale)
        let parsed = attempt("vo2Test.parse") { try style.parseStrategy.parse(text.trimmingCharacters(in: .whitespaces)) }
        guard let number = parsed, validRange.contains(number) else { return nil }
        return VO2Anchor(id: UUID().uuidString, date: date, kind: anchorKind(number), altitudeMeters: nil)
    }

    static func describe(_ anchor: VO2Anchor) -> String {
        let when = anchor.date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(LanguageManager.appLocale))
        switch anchor.kind {
        case let .labTreadmill(vo2max): return String(localized: "Lab test, treadmill: \(VO2MaxCopy.number(vo2max)) mL/kg/min, \(when)", bundle: LanguageManager.appBundle)
        case let .labBike(vo2max): return String(localized: "Lab test, bike: \(VO2MaxCopy.number(vo2max)) mL/kg/min, \(when)", bundle: LanguageManager.appBundle)
        case let .rampTest(watts): return String(localized: "Ramp test: \(VO2MaxCopy.number(watts)) W, \(when)", bundle: LanguageManager.appBundle)
        }
    }
}
