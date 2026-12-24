import Foundation

/// The VO2max the scoring context, a workout's training snapshot and Flo read,
/// chosen by one rule:
///
/// 1. The app's own estimate once it rests on evidence: workouts over two
///    weeks, or a lab or ramp test (`VO2DisplayStage.estimated`,
///    `.anchoredByLabTest`, `.anchoredByRampTest`).
/// 2. While the app's estimate is still a starting value or learning, Apple
///    Health's estimate, when the user lets the app use it: it comes from
///    measured workouts, the app's starting value from an equation.
/// 3. Otherwise the app's starting value.
/// 4. None while the app hides VO2max for a heart-rate-limiting medication.
///
/// A lab test is entered as an anchor of the app's estimate, so it reaches
/// step 1 through that estimate.
enum EffectiveVO2Max {
    enum Source: String, Sendable {
        case appEstimate = "app_estimate"
        case appleHealth = "apple_health"
        case appStartingEstimate = "app_starting_estimate"
    }

    struct Value: Equatable, Sendable {
        let vo2Max: Double
        let source: Source
    }

    static func resolve(app: VO2LatestEstimate.Reading?, appleHealth: Double?) -> Value? {
        let health = appleHealth.flatMap { $0 > 0 ? Value(vo2Max: $0, source: .appleHealth) : nil }
        guard let app else { return health }
        switch app.stage {
        case .hidden: return nil
        case .established: return Value(vo2Max: app.vo2Max, source: .appEstimate)
        case .starting, .learning: return health ?? Value(vo2Max: app.vo2Max, source: .appStartingEstimate)
        }
    }

    /// The rule with the app's latest estimate as last recorded on this
    /// device, and Apple Health's when the user allows it.
    static func current(appleHealth: Double?, useAppleHealth: Bool) -> Value? {
        resolve(app: VO2LatestEstimate.load(), appleHealth: useAppleHealth ? appleHealth : nil)
    }
}

/// The app's latest VO2max estimate and how far it has come, kept on this
/// device each time the estimate card's coordinator settles, so the places
/// that need a VO2max read it without the coordinator.
enum VO2LatestEstimate {
    enum Stage: String, Codable, Sendable {
        case starting, learning, established, hidden

        init(_ stage: VO2DisplayStage) {
            switch stage {
            case .startingEstimate: self = .starting
            case .learning: self = .learning
            case .estimated, .anchoredByLabTest, .anchoredByRampTest: self = .established
            case .hiddenForMedication: self = .hidden
            }
        }
    }

    struct Reading: Codable, Equatable, Sendable {
        let vo2Max: Double
        let stage: Stage
    }

    private static let key = "VO2LatestEstimate.reading"

    /// A ready estimate and a medication hold replace the record; states
    /// that carry no estimate (computing, setup, a failed read) leave it.
    static func record(_ status: VO2CoordinatorStatus, defaults: UserDefaults = SharedUserDefaults.appGroup) {
        let reading: Reading
        switch status {
        case let .ready(readout): reading = Reading(vo2Max: readout.display.vo2max, stage: Stage(readout.display.stage))
        case .hiddenForMedication: reading = Reading(vo2Max: 0, stage: .hidden)
        case .computing, .needsSetup, .checkValue, .healthUnavailable: return
        }
        save(reading, defaults: defaults)
    }

    /// Replaces the record; nil removes it.
    static func save(_ reading: Reading?, defaults: UserDefaults = SharedUserDefaults.appGroup) {
        guard let reading else { return defaults.removeObject(forKey: key) }
        guard let data = attempt("vo2Latest.encode", { try JSONEncoder().encode(reading) }) else { return }
        defaults.set(data, forKey: key)
    }

    static func load(defaults: UserDefaults = SharedUserDefaults.appGroup) -> Reading? {
        defaults.data(forKey: key).flatMap { data in attempt("vo2Latest.decode", { try JSONDecoder().decode(Reading.self, from: data) }) }
    }
}
