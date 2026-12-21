import Foundation

/// The recovery score's weights as Flo's prompts, the app reference and the
/// tool descriptions write them, read from `ScoringWeights` so no copy can
/// drift from the score the app computes.
enum ScoreWeightsText {
    /// One weight as a whole percent: "60%".
    static func percent(_ weight: Double) -> String {
        "\(Int((weight * 100).rounded()))%"
    }

    /// "HRV 60% / Sleep 25% / Vitals 15%"; the vitals part only when given.
    static func split(hrv: Double, sleep: Double, vitals: Double? = nil) -> String {
        let text = "HRV \(percent(hrv)) / Sleep \(percent(sleep))"
        return vitals.map { text + " / Vitals \(percent($0))" } ?? text
    }

    /// Tier 3: HRV, sleep and vitals.
    static let allInputs = split(hrv: ScoringWeights.Tier3.hrv, sleep: ScoringWeights.Tier3.sleep, vitals: ScoringWeights.Tier3.vitals)
    /// Tier 2: no vitals.
    static let withoutVitals = split(hrv: ScoringWeights.Tier2.hrvNormal, sleep: ScoringWeights.Tier2.sleepNormal)
    /// Tier 2 on a night with HRV more than 1 SD below baseline and a sleep score under 50.
    static let withoutVitalsDampened = split(hrv: ScoringWeights.Tier2.hrvDampened, sleep: ScoringWeights.Tier2.sleepDampened)
    /// Comeback mode, on a day with vitals.
    static let comeback = split(hrv: ScoringWeights.Comeback.hrv, sleep: ScoringWeights.Comeback.sleep, vitals: ScoringWeights.Comeback.vitals)
}
