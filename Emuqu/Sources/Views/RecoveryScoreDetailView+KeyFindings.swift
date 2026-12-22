// The recovery-score detail screen's key findings: which HRV, sleep, stress and
// DFA findings apply to this night, and their list.

import Charts
import SwiftUI

extension RecoveryScoreDetailView {
    var keyFindingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeading(String(localized: "Key findings", bundle: LanguageManager.appBundle))
            keyFindingsList
        }
    }

    private var keyFindingsList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(buildKeyFindings().prefix(4)), id: \.self) { finding in
                keyFindingRow(finding)
            }
        }
    }

    private func keyFindingRow(_ finding: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(AppTheme.wongGood).frame(width: 6, height: 6).padding(.top, 7)
            Text(verbatim: finding)
                .font(.system(size: dt14))
                .foregroundStyle(AppTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func buildKeyFindings() -> [String] {
        [hrvFinding(), sleepHRFinding(), sleepEfficiencyFinding(), stressFinding(), dfaFinding()]
            .compactMap { $0 }
    }

    /// Deviation vs the GEOMETRIC baseline exp(mean) so the percent
    /// matches the score (percent-of-ln is meaningless). A reading the score
    /// replaced with the baseline is named as not used, with no percent.
    func hrvFinding() -> String {
        if hrvReplacedByBaseline != nil {
            return String(localized: "HRV \(rmssdText), not used for the score", bundle: LanguageManager.appBundle)
        }
        guard let pct = hrvPercentVsBaseline else {
            return String(localized: "HRV \(rmssdText)", bundle: LanguageManager.appBundle)
        }
        let sign = pct >= 0 ? "+" : ""
        return String(localized: "HRV \(rmssdText), \(sign)\(Int(pct.rounded()))% vs your average", bundle: LanguageManager.appBundle)
    }

    /// Nil without a strap heart rate (`strapSleepHR`), never "Sleep HR 0 bpm".
    func sleepHRFinding() -> String? {
        guard let meanHR = baselineStats?.meanHRBaseline, meanHR > 0, let sleepHR = strapSleepHR else { return nil }
        let delta = sleepHR - meanHR
        let bpm = Int(sleepHR.rounded())
        guard abs(delta) >= 1 else {
            return String(localized: "Sleep HR \(bpm) bpm (at baseline)", bundle: LanguageManager.appBundle)
        }
        let sign = delta >= 0 ? "+" : ""
        return String(localized: "Sleep HR \(bpm) bpm (\(sign)\(Int(delta.rounded())) vs baseline)", bundle: LanguageManager.appBundle)
    }

    /// Nil when the night's efficiency was not measured.
    func sleepEfficiencyFinding() -> String? {
        guard let sleep = session.sleepSnapshot, sleep.nightSleepMinutes > 0,
              let efficiency = sleep.measuredSleepEfficiency else { return nil }
        let duration = LocalizedDuration.hoursMinutes(minutes: sleep.nightSleepMinutes)
        return String(localized: "Sleep efficiency \(Int(efficiency.rounded()))% across \(duration)", bundle: LanguageManager.appBundle)
    }

    /// Bands follow `HRVThresholds` (Baevsky SI) — the app's own scale — and
    /// the words do not claim a state: calling anything under 100 "very
    /// relaxed" labels an SI of 89 sitting 77 % above the user's own average
    /// very relaxed on the same screen that flags it in red.
    func stressFinding() -> String? {
        guard let stress = result.ansMetrics?.stressIndex, stress > 0 else { return nil }
        let band = stress < HRVThresholds.stressIndexVeryLow
            ? String(localized: "very low", bundle: LanguageManager.appBundle)
            : stress < HRVThresholds.stressIndexLow
            ? String(localized: "low", bundle: LanguageManager.appBundle)
            : stress < HRVThresholds.stressIndexNormal
            ? String(localized: "normal", bundle: LanguageManager.appBundle)
            : stress < HRVThresholds.stressIndexElevated
            ? String(localized: "elevated", bundle: LanguageManager.appBundle)
            : String(localized: "high", bundle: LanguageManager.appBundle)
        return String(localized: "Stress index \(Int(stress.rounded())) — \(band) band", bundle: LanguageManager.appBundle)
    }

    func dfaFinding() -> String? {
        guard let dfa = result.nonlinear.dfaAlpha1, dfa >= 0.75, dfa <= 1.0 else { return nil }
        return String(localized: "DFA α1 was within the app's reference range (0.75–1.0)", bundle: LanguageManager.appBundle)
    }
}
