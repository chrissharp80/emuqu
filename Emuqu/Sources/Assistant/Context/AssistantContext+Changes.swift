import Foundation

// The latest reading against the one before it and against the personal
// baseline, as the app computes them: the model compares without doing the
// arithmetic, and says the change the app wrote. Math only, no verdict.

extension AssistantContext {
    /// The heading of the change lines in the compact render.
    static let changesHeader = "--- Changes (computed by the app) ---"

    /// One line per change the context holds both sides of ("RMSSD vs
    /// previous session: difference -7.0 ms (-14.6%)"); empty without a
    /// latest reading.
    func changeLines() -> [String] {
        guard let today else { return [] }
        return changeComparisons(today).compactMap(\.line)
    }

    /// The change lines under their heading, for the compact render; empty
    /// when there are none.
    func compactChangeLines() -> [String] {
        let lines = changeLines()
        return lines.isEmpty ? [] : ["", Self.changesHeader] + lines
    }

    private func changeComparisons(_ today: SessionSnapshot) -> [ChangeComparison] {
        let previous = "previous session"
        let baseline = "baseline"
        return [
            ChangeComparison(name: "RMSSD", against: previous, unit: "ms", places: 1, old: yesterday?.timeDomain?.rmssd, new: today.timeDomain?.rmssd),
            ChangeComparison(name: "RMSSD", against: baseline, unit: "ms", places: 1, old: baselines?.rmssdBaseline, new: today.timeDomain?.rmssd),
            ChangeComparison(name: "Mean HR", against: previous, unit: "bpm", places: 1, old: yesterday?.timeDomain?.meanHR, new: today.timeDomain?.meanHR),
            ChangeComparison(name: "Mean HR", against: baseline, unit: "bpm", places: 1, old: baselines?.meanHRBaseline, new: today.timeDomain?.meanHR),
            ChangeComparison(
                name: "Recovery", against: previous, unit: "", places: 0,
                old: yesterday?.recoveryScore.flatMap(Self.shownScore), new: today.recoveryScore.flatMap(Self.shownScore)
            ),
            ChangeComparison(
                name: "Sleep", against: previous, unit: "min", places: 0,
                old: yesterday?.sleep.map { Double($0.totalSleepMinutes) }, new: today.sleep.map { Double($0.totalSleepMinutes) }
            )
        ]
    }

    /// The 0–100 score the user sees for a stored 0–10 score
    /// (`ScoreVerdict.shownScore`), so a change is between the scores on screen.
    private static func shownScore(_ score10: Double) -> Double? {
        ScoreVerdict.shownScore(score10 * 10).map(Double.init)
    }
}

/// One reading against another, written as the difference and the percent
/// change `AnalyzeDataMath` computes.
private struct ChangeComparison {
    let name: String
    let against: String
    let unit: String
    /// Decimal places of the difference, as the reading is shown.
    let places: Int
    let old: Double?
    let new: Double?

    /// "RMSSD vs baseline: difference +3.4 ms (+7.5%)"; nil when a side is missing.
    var line: String? {
        guard let old, let new else { return nil }
        let difference = AnalyzeDataMath.analyzeDataRounded(new - old, places: places)
        let unitText = unit.isEmpty ? "" : " \(unit)"
        let percent = AnalyzeDataMath.analyzeDataPercentChange(from: old, to: new).map { String(format: " (%+.1f%%)", $0) } ?? ""
        return "\(name) vs \(against): difference \(String(format: "%+.\(places)f", difference))\(unitText)\(percent)"
    }
}
