import Foundation

/// The setup answers section 7.2 uses.
struct VO2SetupAnswers: Codable, Equatable, Sendable {
    var waistCm: Double?
    /// 0 less than weekly · 1 once a week · 2 two or three times · 3 almost every day.
    var exerciseFrequency: Int?
    /// 0 no sweat or heavy breathing · 5 sweat and heavy breathing · 10 near exhaustion.
    var exerciseIntensity: Int?
    /// 1 under 30 minutes · 1.5 for 30 minutes or more.
    var exerciseDuration: Double?
    /// When the person answered, for the later observation of 7.2.
    var answeredAt: Date?

    /// The waist equation needs the waist and all three activity answers.
    var activityScore: Double? {
        guard waistCm != nil, let exerciseFrequency, let exerciseIntensity, let exerciseDuration else { return nil }
        return Double(exerciseFrequency) * Double(exerciseIntensity) * exerciseDuration
    }

    var hasWaistEquation: Bool { activityScore != nil }
}

/// Body facts on a date.
struct VO2Body: Codable, Equatable, Sendable {
    var age: Int
    var isFemale: Bool
    var weightKg: Double
    var restingHeartRate: Double
}

/// A body-data estimate of VO2max with its SD, mL/kg/min.
struct VO2BodyEstimate: Equatable, Sendable {
    var value: Double
    var sd: Double

    static let floor = 20.0
    static let ceiling = 70.0

    /// Clamped to 20–70, then in log units.
    var logValue: Double { log(min(max(value, Self.floor), Self.ceiling)) }
    var logSD: Double { sd / min(max(value, Self.floor), Self.ceiling) }
}

/// Section 7.2: the basic equation (Myers et al. 2017) and the waist equation
/// (Nes et al. 2011).
enum VO2BodyData {
    static let basicSD = 7.2
    static let historyStartLogSD = 0.30
    static let poundsPerKilogram = 2.204_622_6

    static func basic(_ body: VO2Body) -> VO2BodyEstimate {
        let sex = body.isFemale ? 1.0 : 0
        let value = 79.9 - 0.39 * Double(body.age) - 13.7 * sex - 0.127 * body.weightKg * poundsPerKilogram
        return VO2BodyEstimate(value: value, sd: basicSD)
    }

    static func waist(_ body: VO2Body, answers: VO2SetupAnswers) -> VO2BodyEstimate? {
        guard let score = answers.activityScore, let waist = answers.waistCm else { return nil }
        let age = Double(body.age)
        if body.isFemale {
            let value = 74.74 - 0.247 * age + 0.198 * score - 0.259 * waist - 0.114 * body.restingHeartRate
            return VO2BodyEstimate(value: value, sd: 5.14)
        }
        let value = 100.27 - 0.296 * age + 0.226 * score - 0.369 * waist - 0.155 * body.restingHeartRate
        return VO2BodyEstimate(value: value, sd: 5.7)
    }

    /// The later waist observation's widened SD in log units, so the start and
    /// the observation together are never more certain than the waist
    /// equation alone: σ_obs = 1/√(1/σ_w² − 1/0.30²).
    static func widenedLogSD(waist: VO2BodyEstimate) -> Double {
        let sd = waist.logSD
        return 1 / (1 / (sd * sd) - 1 / (historyStartLogSD * historyStartLogSD)).squareRoot()
    }
}
