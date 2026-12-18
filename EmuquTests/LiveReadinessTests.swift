@testable import Emuqu
import HealthKit
import XCTest

/// Tests for `LiveReadiness.compute` — the dashboard medallion's "right now"
/// readiness number. The math wraps `RecoveryScoreCalculator.calculateReadiness`
/// (which has its own coverage); these tests pin the *wrapping* layer:
/// the morning anchor, missing-context fallbacks, the
/// pulledDownByTodaysTraining flag, and the 72h workout load filter.
final class LiveReadinessTests: XCTestCase {

    /// Deterministic "now" anchored to **noon today**.
    ///
    /// These tests build fixtures with `hoursAgo: 6` and then assert the result
    /// counts as *today*. Anchored to `Date()`, that silently breaks between
    /// midnight and ~06:00 local: six hours before 01:06 is 19:06 *yesterday*,
    /// so `todayPrimary` correctly excludes it and four tests fail. It is a real
    /// time-of-day flake, not a product bug, the same class of fragility as a
    /// leaked `NSTimeZone.default`.
    ///
    /// Noon leaves ≥6 h of same-day headroom in every time zone, so the fixtures
    /// mean what they say whenever the suite happens to run.
    private var noonToday: Date {
        Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date()) ?? Date()
    }
    // MARK: - Inputs / fallbacks

    func testNoSessionAndNoMetricsCollapsesToInputScore() {
        // Caller passes a recovery score with no session or metrics — the
        // hero should still render that number honestly rather than show
        // nothing.
        let r = LiveReadiness.compute(recoveryScore: 78, morningSession: nil, liveMetrics: nil)
        XCTAssertEqual(r.score, 78, accuracy: 0.01)
        XCTAssertEqual(r.morningRecovery, 78, accuracy: 0.01)
        XCTAssertFalse(r.pulledDownByTodaysTraining)
    }

    func testNoLiveMetricsCollapsesToInputScore() {
        let session = makeSession(recoveryScore: 8.5)
        let r = LiveReadiness.compute(recoveryScore: 85, morningSession: session, liveMetrics: nil)
        XCTAssertEqual(r.score, 85, accuracy: 0.01,
                       "Without training metrics, readiness must mirror the morning score so the hero stays honest")
        XCTAssertEqual(r.morningRecovery, 85, accuracy: 0.01)
    }

    func testRestDayReadinessIsTheMorningRecoveryScore() {
        // No today TRIMP, no recent workouts: nothing since the reading, so
        // readiness is the morning recovery score.
        let session = makeSession(recoveryScore: 7.5, sessionEndAgoHours: 6)
        let metrics = makeMetrics(atl: 30, ctl: 35, todayTrimp: 0, recentWorkouts: [])
        let r = LiveReadiness.compute(
            recoveryScore: 75,
            morningSession: session,
            liveMetrics: metrics,
            now: Date()
        )
        XCTAssertEqual(r.score, 75, accuracy: 0.01)
        XCTAssertEqual(r.score, r.morningReadiness, accuracy: 0.01, "a rest day has not drifted")
        XCTAssertEqual(r.todayTrimp, 0)
    }

    /// Five hard days put the 7-day load at 1.8 times the 42-day base, and
    /// the morning HRV still reads fully recovered. The load ratio is context;
    /// it does not hold readiness below the measurement, at the reading or
    /// later in a rest day.
    func testARecentLoadSpikeDoesNotHoldReadinessBelowAGoodMorning() {
        let now = noonToday
        let session = makeSession(
            recoveryScore: 9.8, sessionEndAgoHours: 2,
            trainingSnapshot: makeContext(atl: 52.3, ctl: 29.3), now: now
        )
        let metrics = makeMetrics(atl: 51.9, ctl: 29.8, todayTrimp: 0, recentWorkouts: [])
        let r = LiveReadiness.compute(recoveryScore: 98, morningSession: session, liveMetrics: metrics, now: now)
        XCTAssertEqual(r.acuteChronicRatio ?? 0, 1.78, accuracy: 0.01, "precondition: a sharp load increase")
        XCTAssertEqual(r.score, 98, accuracy: 0.01)
        XCTAssertEqual(r.morningReadiness, 98, accuracy: 0.01)
        XCTAssertFalse(r.pulledDownByTodaysTraining)
    }

    /// A morning session whose training snapshot did not persist anchors on
    /// the live load, as a snapshot at that load would. A zero anchor read a
    /// trained athlete (CTL 80, ATL 70) as untrained in the morning and
    /// ramped the load up from nothing, so a run after waking read Fatigued.
    func testAMissingMorningLoadAnchorsOnTheLiveLoad() {
        let now = noonToday
        let workout = makeWorkout(hoursAgo: 1, durationMinutes: 60, avgHR: 160, now: now)
        let metrics = makeMetrics(atl: 70, ctl: 80, todayTrimp: 100, recentWorkouts: [workout])
        let withoutSnapshot = LiveReadiness.compute(
            recoveryScore: 75, morningSession: makeSession(recoveryScore: 7.5, sessionEndAgoHours: 4, now: now),
            liveMetrics: metrics, now: now
        )
        let withSnapshotAtLiveLoad = LiveReadiness.compute(
            recoveryScore: 75,
            morningSession: makeSession(recoveryScore: 7.5, sessionEndAgoHours: 4, trainingSnapshot: makeContext(atl: 70, ctl: 80), now: now),
            liveMetrics: metrics, now: now
        )
        XCTAssertEqual(withoutSnapshot.score, withSnapshotAtLiveLoad.score, accuracy: 0.01)
        XCTAssertEqual(withoutSnapshot.morningReadiness, withSnapshotAtLiveLoad.morningReadiness, accuracy: 0.01)
        XCTAssertEqual(withoutSnapshot.acuteChronicRatio ?? 0, 70.0 / 80.0, accuracy: 0.001)
    }

    // MARK: - Drift flags

    func testHardWorkoutPullsReadinessBelowMorning() {
        // Morning was Excellent (90); a hard workout earlier today.
        let now = noonToday
        let session = makeSession(recoveryScore: 9.0, sessionEndAgoHours: 8, now: now)
        let workout = makeWorkout(hoursAgo: 3, durationMinutes: 60, avgHR: 165, now: now)
        let metrics = makeMetrics(atl: 40, ctl: 35, todayTrimp: 120, recentWorkouts: [workout])
        let r = LiveReadiness.compute(recoveryScore: 90, morningSession: session, liveMetrics: metrics, now: now)
        XCTAssertLessThan(r.score, r.morningRecovery,
                          "Hard workout should pull readiness below morning")
        XCTAssertTrue(r.pulledDownByTodaysTraining,
                      "≥3pt drop from morning is the signal that today's training is felt")
        XCTAssertNotNil(r.todayPrimaryWorkout, "A hard workout today must be named so the panel can describe it")
        XCTAssertEqual(r.todayPrimaryWorkout?.typeLabel, "run")
    }

    /// A drift under 3 points is noise, not a story to tell: the flag fires
    /// exactly when the drop from the morning anchor reaches 3.
    func testTheFlagFiresOnlyAtAThreePointDrop() {
        let now = noonToday
        let session = makeSession(recoveryScore: 8.0, sessionEndAgoHours: 6, now: now)
        for avgHR in [100.0, 120, 140, 160] {
            let workout = makeWorkout(hoursAgo: 2, durationMinutes: 20, avgHR: avgHR, now: now)
            let metrics = makeMetrics(atl: 30, ctl: 32, todayTrimp: 0, recentWorkouts: [workout])
            let r = LiveReadiness.compute(recoveryScore: 80, morningSession: session, liveMetrics: metrics, now: now)
            XCTAssertEqual(r.pulledDownByTodaysTraining, r.morningReadiness - r.score >= 3, "avg HR \(avgHR)")
            XCTAssertLessThanOrEqual(r.score, r.morningReadiness, "training never lifts readiness above the morning")
        }
    }

    /// The pull of a workout since the reading fades through the day back
    /// toward the morning score, on the 24 h acute-fatigue decay.
    func testTodaysWorkoutPullFadesBackTowardTheMorningScore() {
        let now = noonToday
        let session = makeSession(recoveryScore: 9.0, sessionEndAgoHours: 5, now: now)
        let workout = makeWorkout(hoursAgo: 1, durationMinutes: 60, avgHR: 160, now: now)
        let metrics = makeMetrics(atl: 40, ctl: 35, todayTrimp: 100, recentWorkouts: [workout])
        let soon = LiveReadiness.compute(recoveryScore: 90, morningSession: session, liveMetrics: metrics, now: now)
        let later = LiveReadiness.compute(
            recoveryScore: 90, morningSession: session, liveMetrics: metrics, now: now.addingTimeInterval(10 * 3600)
        )
        XCTAssertLessThan(soon.score, later.score)
        XCTAssertLessThan(later.score, 90)
        XCTAssertEqual(later.acuteFatigueLoad / soon.acuteFatigueLoad, exp(-10.0 / 24), accuracy: 1e-6)
    }

    // MARK: - Day fraction interpolation

    /// The gate's load follows the frozen morning snapshot at the reading
    /// and the live load a day later; the score does not move with either.
    func testTheAdviceLoadIsInterpolatedAndTheScoreIsNot() {
        let now = noonToday
        let session = makeSession(
            recoveryScore: 8.0, sessionEndAgoHours: 0, trainingSnapshot: makeContext(atl: 40, ctl: 50), now: now
        )
        let metrics = makeMetrics(atl: 34, ctl: 50, todayTrimp: 0, recentWorkouts: [])
        let fresh = LiveReadiness.compute(recoveryScore: 80, morningSession: session, liveMetrics: metrics, now: now)
        let later = LiveReadiness.compute(
            recoveryScore: 80, morningSession: session, liveMetrics: metrics, now: now.addingTimeInterval(24 * 3600)
        )
        XCTAssertEqual(fresh.acuteChronicRatio ?? 0, 40.0 / 50.0, accuracy: 0.001)
        XCTAssertEqual(later.acuteChronicRatio ?? 0, 34.0 / 50.0, accuracy: 0.001)
        XCTAssertEqual(fresh.score, 80, accuracy: 0.01)
        XCTAssertEqual(later.score, 80, accuracy: 0.01)
    }

    func testAStaleSessionReadsItsRecoveryScore() {
        // Session is from yesterday (>24h) with a high ATL in its snapshot.
        let now = noonToday
        let session = makeSession(
            recoveryScore: 7.0, sessionEndAgoHours: 36, trainingSnapshot: makeContext(atl: 60, ctl: 40), now: now
        )
        let metrics = makeMetrics(atl: 35, ctl: 40, todayTrimp: 0, recentWorkouts: [])
        let r = LiveReadiness.compute(recoveryScore: 70, morningSession: session, liveMetrics: metrics, now: now)
        XCTAssertGreaterThan(r.hoursSinceMorning, 24)
        XCTAssertEqual(r.score, 70, accuracy: 0.01)
    }

    // MARK: - Acute fatigue gating

    func testRestDayDoesNotDoubleCountYesterdayWorkout() {
        // Yesterday hard workout (still in recentWorkouts at -20h), no
        // training today. The workout is before the start of the morning
        // reading's day (the anchor), so the frozen morning ATL already
        // carries it and the 24h-decayed acute-fatigue term leaves it out —
        // double-counting would crush readiness on a rest day.
        let now = noonToday
        let session = makeSession(recoveryScore: 8.0, sessionEndAgoHours: 6, now: now)
        let yesterdayWorkout = makeWorkout(hoursAgo: 20, durationMinutes: 60, avgHR: 165, now: now)
        let metricsRestDay = makeMetrics(atl: 35, ctl: 35, todayTrimp: 0, recentWorkouts: [yesterdayWorkout])
        let metricsActiveDay = makeMetrics(atl: 35, ctl: 35, todayTrimp: 50, recentWorkouts: [yesterdayWorkout])
        let rRest = LiveReadiness.compute(recoveryScore: 80, morningSession: session, liveMetrics: metricsRestDay, now: now)
        let rActive = LiveReadiness.compute(recoveryScore: 80, morningSession: session, liveMetrics: metricsActiveDay, now: now)
        XCTAssertGreaterThanOrEqual(
            rRest.score, rActive.score - 1,
            "Rest day must not be penalised more than an active day with the same lingering yesterday-workout fatigue"
        )
    }

    /// On a training day too, only workouts since the morning anchor feed the
    /// acute-fatigue load: yesterday's run is in the morning ATL already.
    func testTrainingDayAcuteFatigueLeavesOutYesterdayWorkout() {
        let now = noonToday
        let session = makeSession(recoveryScore: 8.0, sessionEndAgoHours: 6, now: now)
        let yesterdayWorkout = makeWorkout(hoursAgo: 20, durationMinutes: 60, avgHR: 165, now: now)
        let todayWorkout = makeWorkout(hoursAgo: 2, durationMinutes: 40, avgHR: 150, now: now)
        let metrics = makeMetrics(atl: 35, ctl: 35, todayTrimp: 50, recentWorkouts: [yesterdayWorkout, todayWorkout])
        let r = LiveReadiness.compute(recoveryScore: 80, morningSession: session, liveMetrics: metrics, now: now)
        let todayOnly = todayWorkout.userScaledLoad * exp(-2.0 / RecoveryScoreConstants.Readiness.acuteFatigueTauHours)
        XCTAssertGreaterThan(todayOnly, 0, "precondition: today's workout carries load")
        XCTAssertEqual(r.acuteFatigueLoad, todayOnly, accuracy: 0.01)
    }

    // MARK: - Recent workout loads (72h filter)

    func testRecentWorkoutLoadsExcludeOlderThan72h() {
        let now = noonToday
        let recent = makeWorkout(hoursAgo: 24, durationMinutes: 45, avgHR: 150, now: now)
        let stale = makeWorkout(hoursAgo: 96, durationMinutes: 60, avgHR: 160, now: now)
        let metrics = makeMetrics(atl: 30, ctl: 35, todayTrimp: 0, recentWorkouts: [recent, stale])
        let loads = LiveReadiness.recentWorkoutLoads(from: metrics, now: now)
        XCTAssertEqual(loads?.count, 1, "Workouts older than 72h must be filtered out")
        XCTAssertEqual(loads?.first?.hoursAgo ?? 0, 24, accuracy: 0.1)
    }

    func testRecentWorkoutLoadsExcludeFutureDated() {
        // Defensive: a clock skew or import error could land a workout in
        // the future. Skip those rather than pollute readiness with a
        // negative `hoursAgo` (the calculator's exp() would explode).
        let now = noonToday
        let future = makeWorkout(hoursAgo: -2, durationMinutes: 30, avgHR: 140, now: now)
        let metrics = makeMetrics(atl: 30, ctl: 35, todayTrimp: 0, recentWorkouts: [future])
        XCTAssertNil(LiveReadiness.recentWorkoutLoads(from: metrics, now: now),
                     "Future-dated workouts must be skipped, leaving an empty load set")
    }

    func testRecentWorkoutLoadsReturnsNilForEmpty() {
        let metrics = makeMetrics(atl: 30, ctl: 35, todayTrimp: 0, recentWorkouts: [])
        XCTAssertNil(LiveReadiness.recentWorkoutLoads(from: metrics))
    }

    // MARK: - Hours since reading

    func testHoursSinceMorningReflectsSessionEnd() {
        let now = noonToday
        let session = makeSession(recoveryScore: 8.0, sessionEndAgoHours: 5, now: now)
        let metrics = makeMetrics(atl: 30, ctl: 35, todayTrimp: 0, recentWorkouts: [])
        let r = LiveReadiness.compute(recoveryScore: 80, morningSession: session, liveMetrics: metrics, now: now)
        XCTAssertEqual(r.hoursSinceMorning, 5, accuracy: 0.01)
    }

    func testHoursSinceMorningClampedAtZero() {
        // A session with endDate slightly in the future (clock skew) must
        // not produce negative hoursSinceMorning.
        let now = noonToday
        let session = makeSession(recoveryScore: 8.0, sessionEndAgoHours: -1, now: now)
        let metrics = makeMetrics(atl: 30, ctl: 35, todayTrimp: 0, recentWorkouts: [])
        let r = LiveReadiness.compute(recoveryScore: 80, morningSession: session, liveMetrics: metrics, now: now)
        XCTAssertGreaterThanOrEqual(r.hoursSinceMorning, 0)
    }

    // MARK: - Workout descriptor

    func testWorkoutDescriptorPicksHighestTrimpToday() {
        // The intensity bucket ("hard" vs "moderate") depends on
        // calculateTrimp reading SettingsManager.shared (effectiveMaxHR,
        // biologicalSex), which we don't control in this test. Pin only
        // the invariant we actually care about: the higher-effort workout
        // wins the narrative slot regardless of the user's saved settings.
        let now = noonToday
        let easyWalk = makeWorkout(hoursAgo: 6, durationMinutes: 25, avgHR: 110, now: now, type: .walking)
        let hardRun = makeWorkout(hoursAgo: 3, durationMinutes: 50, avgHR: 165, now: now, type: .running)
        let descriptor = WorkoutDescriptor.todayPrimary(from: [easyWalk, hardRun], now: now)
        XCTAssertEqual(descriptor?.typeLabel, "run", "Highest-TRIMP today wins the narrative slot")
    }

    func testWorkoutDescriptorPhraseShape() {
        // Sanity-check the canonical phrase shape — used directly in copy.
        let descriptor = WorkoutDescriptor(
            typeLabel: "ride", durationMinutes: 60, loadLevel: .moderate, trimp: 70
        )
        XCTAssertEqual(descriptor.phrase, "60-min ride (moderate load)")
    }

    /// The descriptor names the workout's load band, never an intensity: a
    /// 55-load run is a moderate load whatever its α1 chip says.
    func testWorkoutDescriptorNamesTheLoadBand() throws {
        let now = noonToday
        let run = makeWorkout(hoursAgo: 2, durationMinutes: 40, avgHR: 150, now: now, type: .running)
        let descriptor = try XCTUnwrap(WorkoutDescriptor.todayPrimary(from: [run], now: now))
        XCTAssertTrue(descriptor.phrase.hasPrefix("40-min run ("), descriptor.phrase)
        XCTAssertEqual(TrainingLoadBands.level(of: 49), .light)
        XCTAssertEqual(TrainingLoadBands.level(of: 55), .moderate)
        XCTAssertEqual(TrainingLoadBands.level(of: 150), .heavy)
        XCTAssertEqual(TrainingLoadBands.level(of: 300), .veryHeavy)
    }

    func testWorkoutDescriptorReturnsNilOnRestDay() {
        XCTAssertNil(WorkoutDescriptor.todayPrimary(from: [], now: Date()))
    }

    func testWorkoutDescriptorRejectsAbsurdDuration() {
        // HealthKit occasionally surfaces 12+ hour "workouts" (sleep
        // tracker imported as workout, sensor that never stopped). Saying
        // "your hard 827-min run is the day's main event" reads as a bug.
        // The narrative slot must reject anything implausibly long, even
        // if it's the highest-TRIMP candidate of the day.
        let now = noonToday
        let bogusAllDay = makeWorkout(hoursAgo: 6, durationMinutes: 827, avgHR: 110, now: now, type: .running)
        let realRun = makeWorkout(hoursAgo: 3, durationMinutes: 45, avgHR: 165, now: now, type: .running)
        let descriptor = WorkoutDescriptor.todayPrimary(from: [bogusAllDay, realRun], now: now)
        XCTAssertNotNil(descriptor)
        XCTAssertLessThanOrEqual(descriptor?.durationMinutes ?? 999, 360,
                                 "Narrative slot must not feature workouts longer than 6h")
    }

    func testWorkoutDescriptorReturnsNilWhenAllCandidatesAreAbsurd() {
        // Edge case: only bogus workouts available. Better to say nothing
        // than to put "hard 827-min run" on the dashboard.
        let now = noonToday
        let onlyBogus = makeWorkout(hoursAgo: 6, durationMinutes: 800, avgHR: 110, now: now, type: .running)
        XCTAssertNil(WorkoutDescriptor.todayPrimary(from: [onlyBogus], now: now))
    }

    func testHeadlineNamesTodaysMarqueeWorkout() {
        let now = noonToday
        let workout = makeWorkout(hoursAgo: 2, durationMinutes: 45, avgHR: 165, now: now)
        let session = makeSession(recoveryScore: 9.2, sessionEndAgoHours: 6, now: now)
        let metrics = makeMetrics(atl: 40, ctl: 35, todayTrimp: 110, recentWorkouts: [workout])
        let r = LiveReadiness.compute(recoveryScore: 92, morningSession: session, liveMetrics: metrics, now: now)
        // A hard run against a model anchored at no load pulls the score far
        // below the morning anchor whatever the host's heart-rate settings.
        XCTAssertTrue(r.pulledDownByTodaysTraining, "precondition: today's run pulled readiness down")
        let headline = NarrativeLanguage.english { r.headline }
        XCTAssertTrue(headline.contains("run"),
                      "Headline must name the workout type when training pulled readiness down: got \(headline)")
        XCTAssertTrue(headline.contains("min"),
                      "Headline must include duration so the user knows which workout is being named")
    }

    func testLoopCardTextIsNilOnUnremarkableDays() {
        // No workout, no significant drift → fall through to the verdict
        // ladder's stock subverdict.
        let now = noonToday
        let session = makeSession(recoveryScore: 8.0, sessionEndAgoHours: 1, now: now)
        let metrics = makeMetrics(atl: 30, ctl: 30, todayTrimp: 0, recentWorkouts: [])
        let r = LiveReadiness.compute(recoveryScore: 80, morningSession: session, liveMetrics: metrics, now: now)
        XCTAssertFalse(r.pulledDownByTodaysTraining, "precondition: nothing trained since the reading")
        XCTAssertNil(r.loopCardText)
    }

    // MARK: - Helpers

    private func makeSession(
        recoveryScore: Double?,
        sessionEndAgoHours: Double = 6,
        trainingSnapshot: TrainingContext? = nil,
        now: Date = Date()
    ) -> HRVSession {
        let end = now.addingTimeInterval(-sessionEndAgoHours * 3600)
        let start = end.addingTimeInterval(-8 * 3600)  // 8h overnight
        var session = HRVSession(startDate: start, sessionType: .overnight)
        session.endDate = end
        session.recoveryScore = recoveryScore
        session.trainingSnapshot = trainingSnapshot
        return session
    }

    private func makeContext(atl: Double, ctl: Double) -> TrainingContext {
        TrainingContext(
            atl: atl, ctl: ctl, tsb: ctl - atl,
            yesterdayTrimp: 0, vo2Max: nil,
            daysSinceHardWorkout: nil, recentWorkouts: nil
        )
    }

    private func makeMetrics(
        atl: Double,
        ctl: Double,
        todayTrimp: Double,
        recentWorkouts: [HealthKitManager.WorkoutSummary]
    ) -> TrainingMetrics {
        TrainingMetrics(
            atl: atl, ctl: ctl, tsb: ctl - atl,
            dailyTrimp: [:],
            todayTrimp: todayTrimp,
            todayWorkouts: [],
            recentWorkouts: recentWorkouts
        )
    }

    private func makeWorkout(
        hoursAgo: Double,
        durationMinutes: Double,
        avgHR: Double,
        now: Date = Date(),
        type: HKWorkoutActivityType = .running
    ) -> HealthKitManager.WorkoutSummary {
        HealthKitManager.WorkoutSummary(
            date: now.addingTimeInterval(-hoursAgo * 3600),
            type: type,
            durationMinutes: durationMinutes,
            caloriesBurned: nil,
            averageHR: avgHR,
            maxHR: nil
        )
    }
}
