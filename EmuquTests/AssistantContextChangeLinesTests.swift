@testable import Emuqu
import XCTest

/// The app writes how the latest reading compares with the one before and
/// with the baseline, so a reply states the app's change instead of working
/// one out itself.
final class AssistantContextChangeLinesTests: XCTestCase {
    private let generatedAt = Date(timeIntervalSince1970: 1_700_000_000)

    private func snapshot(rmssd: Double, meanHR: Double, score10: Double, daysAgo: Double) -> AssistantContext.SessionSnapshot {
        let end = generatedAt.addingTimeInterval(-daysAgo * 86_400)
        return AssistantContext.SessionSnapshot(
            id: UUID(), startDate: end.addingTimeInterval(-8 * 3_600), endDate: end, sessionType: SessionType.overnight.rawValue,
            recoveryScore: score10, scoreTier: 2, scoreFactors: [], scorePenalties: [], scoreMessage: nil,
            timeDomain: AssistantContext.TimeDomainSnapshot(rmssd: rmssd, sdnn: nil, pnn50: nil, meanRR: nil, meanHR: meanHR),
            frequencyDomain: nil, nonlinear: nil, ansMetrics: nil, overnightHR: nil, sleep: nil, vitals: nil, training: nil, tags: [], notes: nil,
            morningFeeling: nil, morningFeelingTags: [], hrvDataQuality: nil, perceivedReadiness: nil, artifactPercentage: nil
        )
    }

    private func baselines(rmssd: Double) -> AssistantContext.BaselineSnapshot {
        AssistantContext.BaselineSnapshot(
            lnRmssdMean: nil, lnRmssdSD: nil, lnRmssdCV7Day: nil, meanHRBaseline: nil, meanHRSD: nil, daysInWindow: 7,
            lastDataPointDate: nil, rmssdBaseline: rmssd, sdnnBaseline: nil, dfaAlpha1Baseline: nil, stressIndexBaseline: nil
        )
    }

    private func context(
        today: AssistantContext.SessionSnapshot?, yesterday: AssistantContext.SessionSnapshot?, baselines: AssistantContext.BaselineSnapshot?
    ) -> AssistantContext {
        AssistantContext(
            generatedAt: generatedAt,
            userProfile: AssistantContext.UserProfileSnapshot(
                age: 44, biologicalSex: "Male", fitnessLevel: "intermediate", vo2Max: nil, typicalSleepHours: 7.5, customTagNames: [],
                maxHR: 178, maxHRIsUserOverride: true, unitsPreference: "metric", onTrainingBreak: false, trainingBreakReason: nil,
                sleepIntegrationEnabled: true, trainingLoadIntegrationEnabled: true, comebackModeActive: false, comebackModeDayInWindow: nil,
                scoreAlgorithmVersion: "v3", scoreHistoryRecomputed: true
            ),
            today: today, yesterday: yesterday, yesterdayDiagnostic: nil, recent: [], baselines: baselines,
            trends7Day: nil, trends30Day: nil, analysisSummary: nil, recentWorkouts: []
        )
    }

    func testTheChangesAreTheAppsArithmetic() {
        let latest = snapshot(rmssd: 41, meanHR: 55, score10: 7.2, daysAgo: 0)
        let previous = snapshot(rmssd: 48, meanHR: 52, score10: 7.6, daysAgo: 1)
        let lines = context(today: latest, yesterday: previous, baselines: baselines(rmssd: 45)).changeLines()
        XCTAssertEqual(lines, [
            "RMSSD vs previous session: difference -7.0 ms (-14.6%)",
            "RMSSD vs baseline: difference -4.0 ms (-8.9%)",
            "Mean HR vs previous session: difference +3.0 bpm (+5.8%)",
            "Recovery vs previous session: difference -4 (-5.3%)"
        ])
    }

    /// A pair with a side missing is left out, and with no latest reading there is nothing.
    func testAMissingSideLeavesTheChangeOut() {
        let latest = snapshot(rmssd: 41, meanHR: 55, score10: 7.2, daysAgo: 0)
        XCTAssertEqual(context(today: latest, yesterday: nil, baselines: baselines(rmssd: 45)).changeLines(), ["RMSSD vs baseline: difference -4.0 ms (-8.9%)"])
        XCTAssertEqual(context(today: nil, yesterday: latest, baselines: baselines(rmssd: 45)).changeLines(), [])
        XCTAssertEqual(context(today: latest, yesterday: nil, baselines: nil).compactChangeLines(), [])
    }

    /// Both data blocks carry the changes, and a reply that says one as its
    /// size is grounded by them.
    func testBothDataBlocksCarryTheChanges() {
        let built = context(
            today: snapshot(rmssd: 41, meanHR: 55, score10: 7.2, daysAgo: 0), yesterday: snapshot(rmssd: 48, meanHR: 52, score10: 7.6, daysAgo: 1), baselines: nil
        )
        XCTAssertTrue(built.compactRender().contains(AssistantContext.changesHeader + "\nRMSSD vs previous session: difference -7.0 ms (-14.6%)"))
        let liveState = built.renderLiveStateForCloud()
        XCTAssertTrue(liveState.contains("RMSSD vs previous session: difference -7.0 ms (-14.6%)"), liveState)
        let reply = "Your RMSSD is 7 ms lower than the session before, down 14.6%."
        XCTAssertEqual(ReplyNumberGrounding.ungrounded(in: reply, sources: GroundingSources(appData: [liveState])).map(\.text), [])
    }
}
