import Foundation

/// When the "unusually similar day-to-day" monotony warning shows. Load &
/// Trajectory and the Training Load screen both ask here, so the two screens
/// never disagree about the same week.
///
/// Monotony (mean ÷ SD of the week's daily load) and strain (load ×
/// monotony) are Foster's (1998, Med Sci Sports Exerc 30(7):1164-1168),
/// who reported that illnesses followed individually identifiable
/// thresholds, mostly of strain; the abstract sets no fixed threshold. The
/// warning needs both: monotony over
/// `RecoveryScoreConstants.Training.monotonyThreshold` and strain over
/// `RecoveryScoreConstants.Training.strainThreshold`, values that are this
/// app's (register `foster-monotony-warning`). A light week of similar
/// sessions is not the pattern Foster describes.
enum FosterMonotonyWarning {
    /// Whether the week ending on `referenceDate` raises the warning
    /// (`RecoveryScoreCalculator.fosterMonotonyStrain` over its seven days).
    static func isRaised(dailyLoad: [Date: Double], referenceDate: Date = Date()) -> Bool {
        guard let foster = RecoveryScoreCalculator.fosterMonotonyStrain(dailyTrimp: dailyLoad, referenceDate: referenceDate) else {
            return false
        }
        return isRaised(foster)
    }

    /// Whether a computed monotony and strain raise the warning.
    static func isRaised(_ foster: (monotony: Double, strain: Double)) -> Bool {
        foster.monotony > RecoveryScoreConstants.Training.monotonyThreshold
            && foster.strain > RecoveryScoreConstants.Training.strainThreshold
    }
}
