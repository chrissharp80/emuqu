@testable import Emuqu
import XCTest

/// The composite guard leaves a non-finite sum unscored; the other scoring
/// guards turn an impossible NaN into a fixed value. Each leaves an `.error`
/// line naming its function.
@MainActor
final class ScoringNonFiniteLogTests: XCTestCase {
    func testComposeFinalScoreLeavesANonFiniteSumUnscoredAndLogs() async {
        XCTAssertNil(RecoveryScoreCalculator.composeFinalScore(weightedSum: .nan, vitals: nil, missingSleep: false))
        XCTAssertNil(RecoveryScoreCalculator.composeFinalScore(weightedSum: .infinity, vitals: nil, missingSleep: false))
        await assertErrorLogged("composeFinalScore")
    }

    func testComposeFinalScoreKeepsAFiniteSum() {
        XCTAssertEqual(RecoveryScoreCalculator.composeFinalScore(weightedSum: 64, vitals: nil, missingSleep: false), 64)
    }

    func testZScoreMappingsKeepTheMidpointAndLog() async {
        XCTAssertEqual(RecoveryScoreCalculator.zToRecoveryScore(.nan), ScoringBounds.neutralScore)
        XCTAssertEqual(RecoveryScoreCalculator.zToPercentileScore(.nan), ScoringBounds.neutralScore)
        await assertErrorLogged("zToRecoveryScore")
        await assertErrorLogged("zToPercentileScore")
    }

    func testReadinessGuardsKeepTheMidpointAndLog() async {
        XCTAssertEqual(ReadinessScoring.calculateReadiness(recoveryScore: .nan, todayTrimp: 0, ctl: 0), 50)
        XCTAssertEqual(
            ReadinessScoring.tenScaleClamped(.nan),
            RecoveryScoreConstants.ReadinessLabels.tenScaleMax / 2
        )
        await assertErrorLogged("calculateReadiness")
        await assertErrorLogged("tenScaleClamped")
    }

    /// Waits for the logger's main-queue hop, then looks for an `.error`
    /// line naming `function`.
    private func assertErrorLogged(_ function: String, line: UInt = #line) async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        let logged = AppDependencies.current.app.debugLogger.entries.contains {
            $0.level == .error && $0.message.contains(function)
        }
        XCTAssertTrue(logged, "no .error line for \(function)", line: line)
    }
}
