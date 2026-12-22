@testable import Emuqu
import XCTest

/// The composite guard leaves a non-finite sum unscored; the other scoring
/// guards turn an impossible NaN into a fixed value. Each leaves an `.error`
/// line naming its function.
@MainActor
final class ScoringNonFiniteLogTests: XCTestCase {
    func testComposeFinalScoreLeavesANonFiniteSumUnscoredAndLogs() async {
        let start = Date()
        XCTAssertNil(RecoveryScoreCalculator.composeFinalScore(weightedSum: .nan, vitals: nil, missingSleep: false))
        XCTAssertNil(RecoveryScoreCalculator.composeFinalScore(weightedSum: .infinity, vitals: nil, missingSleep: false))
        await assertErrorLogged("composeFinalScore", since: start)
    }

    func testComposeFinalScoreKeepsAFiniteSum() {
        XCTAssertEqual(RecoveryScoreCalculator.composeFinalScore(weightedSum: 64, vitals: nil, missingSleep: false), 64)
    }

    func testZScoreMappingsKeepTheMidpointAndLog() async {
        let start = Date()
        XCTAssertEqual(RecoveryScoreCalculator.zToRecoveryScore(.nan), ScoringBounds.neutralScore)
        XCTAssertEqual(RecoveryScoreCalculator.zToPercentileScore(.nan), ScoringBounds.neutralScore)
        await assertErrorLogged("zToRecoveryScore", since: start)
        await assertErrorLogged("zToPercentileScore", since: start)
    }

    func testReadinessGuardsKeepTheMidpointAndLog() async {
        let start = Date()
        XCTAssertEqual(ReadinessScoring.calculateReadiness(recoveryScore: .nan, todayTrimp: 0, ctl: 0), 50)
        XCTAssertEqual(
            ReadinessScoring.tenScaleClamped(.nan),
            RecoveryScoreConstants.ReadinessLabels.tenScaleMax / 2
        )
        await assertErrorLogged("calculateReadiness", since: start)
        await assertErrorLogged("tenScaleClamped", since: start)
    }

    /// Waits for the logger's main-queue hop, then looks for an `.error`
    /// line naming `function` logged from `start` on, so a line another test
    /// or the host left does not count.
    private func assertErrorLogged(_ function: String, since start: Date, line: UInt = #line) async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        let logged = AppDependencies.current.app.debugLogger.entries.contains {
            $0.timestamp >= start && $0.level == .error && $0.message.contains(function)
        }
        XCTAssertTrue(logged, "no .error line for \(function)", line: line)
    }
}
