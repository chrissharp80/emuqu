@testable import Emuqu
import HealthKit
import XCTest

/// A Health read that failed or timed out is not an empty answer. Callers that
/// keep what they read (the VO2max catalog, an imported or rebuilt workout)
/// must be able to tell the two apart, or a locked phone or a slow store
/// becomes a lasting "no route", "no heart rate" or "no steps".
final class HealthUnansweredReadTests: XCTestCase {
    private let refused: [any Error] = [HKError(.errorAuthorizationNotDetermined), HKError(.errorAuthorizationDenied)]
    private let failed: [any Error] = [HKError(.errorDatabaseInaccessible), HKError(.errorHealthDataUnavailable)]

    func testARouteSeriesQueryThatFailedIsUnanswered() {
        for error in failed {
            XCTAssertNil(TrainingHealthQueries.oldestFirst(nil, unlessFailed: error))
        }
    }

    func testARouteSeriesQueryRefusedForAuthorizationReadsAsNoRoutes() {
        for error in refused {
            XCTAssertEqual(TrainingHealthQueries.oldestFirst(nil, unlessFailed: error)?.count, 0)
        }
    }

    func testARouteSeriesQueryWithNoErrorAndNoRoutesIsAnsweredEmpty() {
        XCTAssertEqual(TrainingHealthQueries.oldestFirst(nil, unlessFailed: nil)?.count, 0)
    }

    func testAStepQueryThatFailedIsUnanswered() {
        for error in failed {
            XCTAssertNil(HealthWorkoutImporter.stepWindows(nil, unlessFailed: error))
        }
    }

    func testAStepQueryRefusedForAuthorizationReadsAsNoSteps() {
        for error in refused {
            XCTAssertEqual(HealthWorkoutImporter.stepWindows(nil, unlessFailed: error)?.count, 0)
        }
    }

    func testAHeartRateSeriesThatFailedIsUnanswered() {
        for error in failed {
            XCTAssertNil(VO2HealthReader.answered([VO2HeartRateReading](), error: error))
        }
    }

    func testAnImportHeartRateReadThatFailedIsUnanswered() {
        for error in failed {
            XCTAssertNil(HeartRateHealthQueries.answeredSamples(nil, error))
        }
    }

    func testAnImportHeartRateReadRefusedForAuthorizationReadsAsNone() {
        for error in refused {
            XCTAssertEqual(HeartRateHealthQueries.answeredSamples(nil, error)?.count, 0)
        }
    }

    func testARebuildSumWithNoSamplesIsZero() {
        XCTAssertEqual(HealthWorkoutImporter.sum(nil, unit: .meter(), unlessFailed: HKError(.errorNoData)), 0)
        XCTAssertEqual(HealthWorkoutImporter.sum(nil, unit: .meter(), unlessFailed: nil), 0)
    }

    func testARebuildSumThatFailedIsUnanswered() {
        for error in failed {
            XCTAssertNil(HealthWorkoutImporter.sum(nil, unit: .meter(), unlessFailed: error))
        }
    }
}
