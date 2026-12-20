@testable import Emuqu
import HealthKit
import XCTest

/// A Health read that failed or timed out is not an empty answer, for the
/// reads whose result is kept beyond the moment: heart rate recovery, the
/// training snapshot's resting heart rate and VO2max, daytime resting heart
/// rate, naps, and the sleep and heart rate reads that date or bound a night.
///
/// "No Apple Health on the device" is the app's own check
/// (`HealthStoreError.notAvailable`) and answers with none. HealthKit's
/// `errorHealthDataUnavailable`, raised by a query, is a failed read.
@MainActor
final class HealthUnansweredKeptReadTests: XCTestCase {
    private let refused: [any Error] = [HKError(.errorAuthorizationNotDetermined), HKError(.errorAuthorizationDenied)]
    private let failed: [any Error] = [
        HKError(.errorDatabaseInaccessible), HKError(.errorHealthDataUnavailable),
        HealthStoreError.queryTimedOut("test")
    ]

    func testAnAuthorizationRefusalNoDataOrNoHealthAnswersAsNone() {
        for error in refused + [HKError(.errorNoData), HealthStoreError.notAvailable] {
            XCTAssertTrue(TrainingHealthQueries.answersAsNone(error), "\(error)")
        }
    }

    func testAFailedOrTimedOutReadDoesNotAnswerAsNone() {
        for error in failed {
            XCTAssertFalse(TrainingHealthQueries.answersAsNone(error), "\(error)")
        }
    }

    func testALatestQuantityReadThatFailedIsUnanswered() {
        for error in failed {
            XCTAssertThrowsError(try TrainingHealthQueries.newestValueAndDate(nil, unit: .count(), unlessFailed: error).get())
        }
    }

    func testALatestQuantityReadRefusedOrEmptyIsNone() throws {
        for error in refused {
            XCTAssertNil(try TrainingHealthQueries.newestValueAndDate(nil, unit: .count(), unlessFailed: error).get())
        }
        XCTAssertNil(try TrainingHealthQueries.newestValueAndDate([], unit: .count(), unlessFailed: nil).get())
    }

    func testAVO2MaxTrendReadThatFailedIsUnanswered() {
        for error in failed {
            XCTAssertThrowsError(try TrainingHealthQueries.vo2Trend(from: nil, unlessFailed: error).get())
        }
    }

    func testAVO2MaxTrendReadRefusedOrEmptyIsNone() throws {
        for error in refused {
            XCTAssertNil(try TrainingHealthQueries.vo2Trend(from: nil, unlessFailed: error).get())
        }
        XCTAssertNil(try TrainingHealthQueries.vo2Trend(from: [], unlessFailed: nil).get())
    }

    func testADaytimeRestingHeartRateReadThatFailedKeepsTheStoredValue() {
        for error in failed {
            XCTAssertEqual(HRVAnalysisPipeline.daytimeRestingHR(.failure(error), stored: 62), 62)
        }
    }

    func testADaytimeRestingHeartRateReadRefusedOrEmptyIsNone() {
        for error in refused {
            XCTAssertNil(HRVAnalysisPipeline.daytimeRestingHR(.failure(error), stored: 62))
        }
        XCTAssertNil(HRVAnalysisPipeline.daytimeRestingHR(.success(nil), stored: 62))
        XCTAssertEqual(HRVAnalysisPipeline.daytimeRestingHR(.success(58), stored: 62), 58)
    }

    func testANapReadThatFailedIsUnanswered() {
        for error in failed {
            XCTAssertThrowsError(try SleepHealthQueries.napSamples(failedWith: error))
        }
    }

    func testANapReadRefusedForAuthorizationReadsAsNoNap() throws {
        for error in refused {
            XCTAssertEqual(try SleepHealthQueries.napSamples(failedWith: error).count, 0)
        }
    }

    func testAnEmptyHRRCaptureWithAnUnansweredHealthTierIsNotKept() {
        XCTAssertNil(HRRCaptureService.kept(.init(samples: [], healthUnanswered: true)))
    }

    func testAnEmptyHRRCaptureWhoseHealthTiersAnsweredIsKeptEmpty() {
        XCTAssertEqual(HRRCaptureService.kept(.init(samples: [], healthUnanswered: false))?.count, 0)
    }

    func testAnHRRCaptureWithReadingsIsKeptWhateverHealthAnswered() {
        XCTAssertEqual(HRRCaptureService.kept(.init(samples: [reading], healthUnanswered: true))?.count, 1)
    }

    // MARK: - Call sites

    private let reading = HRRSample(offsetSec: 60, hr: 120, drop: 30, peakHR: 150, provenance: .strap)

    private func run() -> WorkoutRecorder.HRRCaptureRun {
        WorkoutRecorder.HRRCaptureRun(
            stopDate: Date(timeIntervalSince1970: 1_700_000_000),
            reference: HRRReference(stopHR: 150, peakHR: 160, fromWatch: false),
            samples: Task { nil }, strap: nil
        )
    }

    /// The write-back writes nothing for an unanswered capture, and an
    /// answered empty one as empty ("tried, got nothing").
    func testTheHRRWriteBackWritesNothingForAnUnansweredCapture() {
        XCTAssertNil(WorkoutRecorder.hrrSamplesToWrite(nil, run: run(), before: nil))
        XCTAssertEqual(WorkoutRecorder.hrrSamplesToWrite([], run: run(), before: nil)?.count, 0)
        XCTAssertEqual(WorkoutRecorder.hrrSamplesToWrite([reading], run: run(), before: nil)?.count, 1)
    }

    private func scoringContext(healthKit: MockHealthKitService) -> SessionScoringContext {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UnansweredLoad-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return SessionScoringContext(
            settingsManager: SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json")),
            healthKit: healthKit,
            baselineTracker: BaselineTracker(baselineFile: directory.appendingPathComponent("HRVBaseline.json"))
        )
    }

    private func load(atl: Double) -> HealthKitManager.TrainingLoad {
        HealthKitManager.TrainingLoad(
            vo2Max: nil, recentWorkouts: [], weeklyLoadScore: 0, daysSinceHardWorkout: nil, acuteChronicRatio: nil,
            metrics: TrainingMetrics(atl: atl, ctl: 40, tsb: 40 - atl, dailyTrimp: [:], todayTrimp: 0, todayWorkouts: [], recentWorkouts: [])
        )
    }

    /// The morning and quick-reading cache keeps today's load when the new
    /// read went unanswered.
    func testAnUnansweredTrainingLoadLeavesTheCachedLoad() {
        let scoring = scoringContext(healthKit: MockHealthKitService())
        scoring.cacheAnsweredTrainingLoad(load(atl: 55))
        scoring.cacheAnsweredTrainingLoad(nil)
        XCTAssertEqual(scoring.cachedTrainingLoad?.metrics?.atl, 55)
        scoring.cacheAnsweredTrainingLoad(load(atl: 30))
        XCTAssertEqual(scoring.cachedTrainingLoad?.metrics?.atl, 30)
    }

    /// A fresh training context is not built, or cached, from a workout
    /// query Apple Health did not answer.
    func testNoTrainingContextIsFrozenFromAnUnansweredWorkoutQuery() async {
        let healthKit = MockHealthKitService()
        healthKit.trainingLoadMetrics = load(atl: 55).metrics
        healthKit.workoutQueryAnswers = false
        let scoring = scoringContext(healthKit: healthKit)
        let context = await scoring.createTrainingContextEnsuringFresh(relativeTo: Date())
        XCTAssertNil(context)
        XCTAssertNil(scoring.cachedTrainingLoad)
        healthKit.workoutQueryAnswers = true
        let answered = await scoring.createTrainingContextEnsuringFresh(relativeTo: Date())
        XCTAssertNotNil(answered)
    }
}
