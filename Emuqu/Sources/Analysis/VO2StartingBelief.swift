import Foundation

/// Section 7.1: the starting means and SDs of the persistent terms, with the
/// doubt about maximum heart rate carried through economy.
enum VO2StartingBelief {
    /// Starting SD of k_w: how far the walking blend can sit from a person.
    /// Two independent parts, added as variances: the blend's own error in
    /// the field, the mean of the log errors of its two models, and how far
    /// individuals sit from an equation, the root mean square of their
    /// percent errors.
    static let walkEconomySD: Double = {
        let lcdaError = log(fieldLCDATotal / fieldMeasuredTotal)
        let minimumMechanicsError = log(fieldMinimumMechanicsTotal / fieldMeasuredTotal)
        let blendError = (lcdaError + minimumMechanicsError) / 2
        let percentRootMeanSquare = (individualErrorMean * individualErrorMean + individualErrorSD * individualErrorSD).squareRoot()
        let personSpread = log(1 + percentRootMeanSquare / 100)
        return (blendError * blendError + personSpread * personSpread).squareRoot()
    }()

    static let startingSD: [VO2Param: Double] = [
        .walkEconomy: walkEconomySD, .walkHill: 0.15, .trailCost: 0.08, .runEconomy: 0.08, .runHill: 0.10,
        .cyclingEfficiency: 0.06, .bikeOffset: 0.07, .logLag: 0.35, .bend: 0.15, .heatResponse: 1.5,
        .restingOffset: 4, .rampBias: 0.128
    ]

    /// Weyand et al. 2021 (J Appl Physiol 131:1272), 7 people on a 6,415 m
    /// field course, unloaded: total oxygen measured, and the totals Looney
    /// et al. 2019 (LCDA's graded equation) and Minimum Mechanics predicted,
    /// mL O2/kg.
    private static let fieldMeasuredTotal = 981.0
    private static let fieldLCDATotal = 1176.0
    private static let fieldMinimumMechanicsTotal = 1018.0
    /// Weyand et al. 2013 (J Appl Physiol 115:1332): validation subjects were
    /// predicted within 8.1 ± 6.7 percent.
    private static let individualErrorMean = 8.1
    private static let individualErrorSD = 6.7

    static let startingMean: [VO2Param: Double] = [
        .trailCost: log(1.10), .bikeOffset: -0.10, .logLag: log(57.0), .heatResponse: 2.5
    ]

    /// j = (σ_M/(M − R))² is added to the variances of k_w, k_r and e and to
    /// the covariance between each pair of them.
    static func belief(logVO2max: Double, logSD: Double, maxHeartRateSD: Double, maxHeartRate: Double, restingHeartRate: Double) -> VO2Belief {
        let doubt = maxHeartRateDoubt(sd: maxHeartRateSD, maxHeartRate: maxHeartRate, restingHeartRate: restingHeartRate)
        return belief(logVO2max: logVO2max, logSD: logSD, doubt: doubt)
    }

    /// Section 7.1's `j`: the doubt about maximum heart rate, carried on the
    /// economy terms.
    static func maxHeartRateDoubt(sd: Double, maxHeartRate: Double, restingHeartRate: Double) -> Double {
        pow(sd / (maxHeartRate - restingHeartRate), 2)
    }

    /// The starting belief with `doubt` already worked out; 0 leaves `j` for
    /// the first resting heart rate (section 11).
    static func belief(logVO2max: Double, logSD: Double, doubt: Double) -> VO2Belief {
        var mean = VO2Vector(count: VO2Param.persistentCount)
        var variances = Array(repeating: 0.0, count: VO2Param.persistentCount)
        for param in VO2Param.persistent {
            mean[param] = startingMean[param] ?? 0
            variances[param.rawValue] = pow(startingSD[param] ?? 0, 2)
        }
        mean[.logVO2max] = logVO2max
        variances[VO2Param.logVO2max.rawValue] = logSD * logSD
        let covariance = VO2Matrix.diagonal(variances)
        return VO2Belief(mean: mean, covariance: addingMaxHeartRateDoubt(covariance, doubt: doubt))
    }

    static let economyTerms: [VO2Param] = [.walkEconomy, .runEconomy, .cyclingEfficiency]

    static func addingMaxHeartRateDoubt(_ covariance: VO2Matrix, doubt: Double) -> VO2Matrix {
        var result = covariance
        for first in economyTerms {
            for second in economyTerms { result[first.rawValue, second.rawValue] += doubt }
        }
        return result
    }
}
