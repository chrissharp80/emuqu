@testable import Emuqu
import XCTest

/// Tests for `DashboardSessionPolicy` — the pure session-selection rules
/// extracted from `DashboardV2View`.
///
/// The two headline regressions:
///   - A 22-minute partial-backup recovery re-archived AFTER
///     the real 8-hour overnight of the same night displaced it on the
///     dashboard (naive `.first { … }` selection).
///   - A daytime quick reading (depressed mid-effort RMSSD)
///     taken after the morning overnight dominated the HRV chip all day.
final class DashboardSessionPolicyTests: XCTestCase {
    // MARK: - Helpers

    private let calendar = Calendar.current

    /// Fixed 2026 date in the test runner's timezone, so day-attribution
    /// assertions don't depend on when or where the suite runs.
    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        return TestDate.from(comps, calendar: calendar)
    }

    private func makeAnalysisResult(analysisDate: Date, readinessScore: Double?) -> HRVAnalysisResult {
        let timeDomain = TimeDomainMetrics(
            meanRR: 1000,
            sdnn: 55,
            rmssd: 45,
            pnn50: 20,
            sdsd: 40,
            meanHR: 60,
            sdHR: 5,
            triangularIndex: nil
        )
        let nonlinear = NonlinearMetrics(
            sd1: 30,
            sd2: 60,
            sd1Sd2Ratio: 0.5,
            sampleEntropy: 1.5,
            approxEntropy: 1.3,
            dfaAlpha1: 0.9,
            dfaAlpha2: nil,
            dfaAlpha1R2: 0.95
        )
        let ansMetrics = readinessScore.map {
            ANSMetrics(
                stressIndex: 120,
                pnsIndex: 0.5,
                snsIndex: -0.3,
                readinessScore: $0,
                respirationRate: 14.0,
                nocturnalHRDip: 12.0,
                daytimeRestingHR: 65.0,
                nocturnalMedianHR: 57.0
            )
        }
        return HRVAnalysisResult(
            windowStart: 0,
            windowEnd: 400,
            timeDomain: timeDomain,
            frequencyDomain: nil,
            nonlinear: nonlinear,
            ansMetrics: ansMetrics,
            artifactPercentage: 1.0,
            cleanBeatCount: 400,
            analysisDate: analysisDate
        )
    }

    /// Minimal session fixture in the ArchiveIntegrityTests / TrendAnalysisTests
    /// style: full memberwise init, no RR series (the policy never reads it).
    private func makeSession(
        start: Date,
        durationMinutes: Double,
        type: SessionType = .overnight,
        analyzed: Bool = true,
        recoveryScore: Double? = 7.0,
        readinessScore: Double? = nil,
        sleepEnd: Date? = nil,
        sleepEndMs: Int64? = nil,
        hrvDataQuality: HRVDataQuality? = nil
    ) -> HRVSession {
        var session = HRVSession(
            id: UUID(),
            startDate: start,
            endDate: start.addingTimeInterval(durationMinutes * 60),
            state: .complete,
            sessionType: type,
            rrSeries: nil,
            analysisResult: analyzed
                ? makeAnalysisResult(analysisDate: start, readinessScore: readinessScore)
                : nil,
            artifactFlags: nil,
            recoveryScore: recoveryScore,
            sleepEndMs: sleepEndMs
        )
        session.hrvDataQuality = hrvDataQuality
        if let sleepEnd {
            let minutes = Int(sleepEnd.timeIntervalSince(start) / 60)
            session.sleepSnapshot = SleepData(
                date: calendar.startOfDay(for: start),
                sleepStart: start,
                sleepEnd: sleepEnd,
                totalSleepMinutes: minutes,
                inBedMinutes: minutes,
                awakeMinutes: 0,
                sleepEfficiency: 95,
                boundarySource: .healthKit
            )
        }
        return session
    }

    private var emptyVitals: RecoveryVitals {
        RecoveryVitals(
            respiratoryRate: nil,
            respiratoryRateBaseline: nil,
            oxygenSaturation: nil,
            oxygenSaturationMin: nil,
            wristTemperature: nil,
            wristTemperatureBaseline: nil,
            restingHeartRate: nil
        )
    }

    private var populatedVitals: RecoveryVitals {
        RecoveryVitals(
            respiratoryRate: 14.5,
            respiratoryRateBaseline: 14.0,
            oxygenSaturation: 97.0,
            oxygenSaturationMin: 96.0,
            wristTemperature: 0.1,
            wristTemperatureBaseline: 0.0,
            restingHeartRate: 57.0
        )
    }

    // MARK: - latestOvernightComplete

    /// A 22-minute partial-backup recovery re-archived AFTER the real 8-hour
    /// overnight of the same night sorts first, so a naive `.first { … }`
    /// would pick it. The policy must pick the longest-duration session
    /// within the most recent night.
    func testLatestOvernightCompletePicksLongestWithinSameNight() {
        // Same night: with no sleep snapshot a night is keyed on the end
        // day, and both end the morning of Tuesday May 19. The partial sorts
        // first and starts later, so `.first` or a latest-start pick would
        // return it.
        let partial = makeSession(start: date(5, 19, 3), durationMinutes: 22)
        let realOvernight = makeSession(start: date(5, 18, 22), durationMinutes: 480)
        let sessions = [partial, realOvernight]

        let picked = DashboardSessionPolicy.latestOvernightComplete(in: sessions, calendar: calendar)

        XCTAssertEqual(picked?.id, realOvernight.id)
    }

    /// A daytime quick reading newer than the
    /// overnight (3 ms RMSSD mid-workout) must not displace the morning
    /// overnight as "today's recovery HRV".
    func testLatestOvernightCompleteIgnoresNewerDaytimeQuickReading() {
        let overnight = makeSession(start: date(5, 18, 22), durationMinutes: 480)
        let middayQuick = makeSession(start: date(5, 19, 14), durationMinutes: 4, type: .quick)
        let sessions = [middayQuick, overnight] // newest first

        let picked = DashboardSessionPolicy.latestOvernightComplete(in: sessions, calendar: calendar)

        XCTAssertEqual(picked?.id, overnight.id)
    }

    /// Across DIFFERENT nights the most recent night wins, even when its
    /// session is shorter — duration only breaks ties WITHIN a night.
    func testLatestOvernightCompleteMostRecentNightWinsAcrossNights() {
        let longOlder = makeSession(start: date(5, 17, 22), durationMinutes: 480)
        let shortNewer = makeSession(start: date(5, 18, 23), durationMinutes: 180)
        let sessions = [shortNewer, longOlder]

        let picked = DashboardSessionPolicy.latestOvernightComplete(in: sessions, calendar: calendar)

        XCTAssertEqual(picked?.id, shortNewer.id)
    }

    /// A night that starts after midnight belongs to the morning it ends,
    /// not to the following night that starts the same evening — keying on
    /// the start day put both in one group and the longer, older one won.
    func testLatestOvernightCompleteKeysNightsOnWakeDay() {
        let mondayNight = makeSession(start: date(5, 19, 0, 30), durationMinutes: 480)
        let tuesdayNight = makeSession(start: date(5, 19, 23), durationMinutes: 420)
        let sessions = [tuesdayNight, mondayNight]

        let picked = DashboardSessionPolicy.latestOvernightComplete(in: sessions, calendar: calendar)

        XCTAssertEqual(picked?.id, tuesdayNight.id)
    }

    // MARK: - `.insufficient` exclusion

    /// Pausing a pre-sleep recording while still awake archives a 12-min
    /// partial as an `.insufficient` overnight with a baseline-derived
    /// score. It must NOT headline the HRV chip: the newer
    /// insufficient partial should be skipped in favor of the real overnight.
    ///
    /// The partial ends after midnight, so it is the more recent night
    /// (the real overnight ends 7/31, the partial 8/1): only the reliability
    /// gate keeps it off the chip, as the control without the flag shows.
    func testLatestOvernightCompleteExcludesInsufficient() {
        let realOvernight = makeSession(start: date(7, 30, 22), durationMinutes: 480)
        let insufficientPartial = makeSession(
            start: date(8, 1, 0, 10), durationMinutes: 13, recoveryScore: 4.8,
            hrvDataQuality: .insufficient
        )
        let reliablePartial = makeSession(start: date(8, 1, 0, 10), durationMinutes: 13, recoveryScore: 4.8)

        let picked = DashboardSessionPolicy.latestOvernightComplete(
            in: [insufficientPartial, realOvernight], calendar: calendar
        )
        let control = DashboardSessionPolicy.latestOvernightComplete(
            in: [reliablePartial, realOvernight], calendar: calendar
        )

        XCTAssertEqual(picked?.id, realOvernight.id)
        XCTAssertEqual(control?.id, reliablePartial.id, "Control: the same partial without the flag is the newer night and wins")
    }

    /// The recent-days strip must leave a day EMPTY when its only reading is
    /// `.insufficient` — otherwise a paused pre-sleep partial fills the
    /// (dead-strap) slot with a bogus low score, and lands on the wrong day.
    func testSessionForDayExcludesInsufficient() {
        let day = date(7, 31, 21, 45)
        let insufficientPartial = makeSession(
            start: day, durationMinutes: 13, recoveryScore: 4.8, hrvDataQuality: .insufficient
        )

        let picked = DashboardSessionPolicy.sessionForDay(day, in: [insufficientPartial], calendar: calendar)

        XCTAssertNil(picked, "A day whose only reading is .insufficient must render empty")
    }

    /// `.preSleep` (recording ended before sleep → awake RMSSD) is excluded
    /// from the HRV chip too — same reliability gate as `.insufficient`.
    /// As there, the pre-sleep reading is the more recent night (it ends 8/1),
    /// so without the gate it would win.
    func testLatestOvernightCompleteExcludesPreSleep() {
        let realOvernight = makeSession(start: date(7, 30, 22), durationMinutes: 480)
        let preSleep = makeSession(
            start: date(7, 31, 23, 50), durationMinutes: 40, recoveryScore: 5.0,
            hrvDataQuality: .preSleep
        )
        let reliableTwin = makeSession(start: date(7, 31, 23, 50), durationMinutes: 40, recoveryScore: 5.0)
        let picked = DashboardSessionPolicy.latestOvernightComplete(
            in: [preSleep, realOvernight], calendar: calendar
        )
        let control = DashboardSessionPolicy.latestOvernightComplete(
            in: [reliableTwin, realOvernight], calendar: calendar
        )
        XCTAssertEqual(picked?.id, realOvernight.id)
        XCTAssertEqual(control?.id, reliableTwin.id, "Control: the same reading without the flag is the newer night and wins")
    }

    /// A good reading on the same day still wins — the exclusion is scoped to
    /// `.insufficient`/`.preSleep`, not "any short session".
    func testSessionForDayKeepsGoodOverInsufficientSameDay() {
        let good = makeSession(start: date(7, 31, 3), durationMinutes: 420, recoveryScore: 7.0)
        let insufficientPartial = makeSession(
            start: date(7, 31, 21, 45), durationMinutes: 13, recoveryScore: 4.8,
            hrvDataQuality: .insufficient
        )

        let picked = DashboardSessionPolicy.sessionForDay(
            date(7, 31, 12), in: [insufficientPartial, good], calendar: calendar
        )

        XCTAssertEqual(picked?.id, good.id)
    }

    func testLatestOvernightCompleteReturnsNilWithoutAnalyzedOvernights() {
        XCTAssertNil(DashboardSessionPolicy.latestOvernightComplete(in: [], calendar: calendar))

        let unanalyzed = makeSession(start: date(5, 18, 22), durationMinutes: 480, analyzed: false)
        let quick = makeSession(start: date(5, 19, 8), durationMinutes: 5, type: .quick)
        let workout = makeSession(start: date(5, 19, 17), durationMinutes: 45, type: .workout)
        let sessions = [workout, quick, unanalyzed]

        XCTAssertNil(DashboardSessionPolicy.latestOvernightComplete(in: sessions, calendar: calendar))
    }

    // MARK: - latestWithSleep / latestWithVitals

    func testLatestWithSleepReturnsFirstSessionCarryingSnapshot() {
        let newestNoSleep = makeSession(start: date(6, 9, 22), durationMinutes: 480)
        let withSleep = makeSession(
            start: date(6, 8, 22),
            durationMinutes: 480,
            sleepEnd: date(6, 9, 6)
        )
        let sessions = [newestNoSleep, withSleep]

        XCTAssertEqual(DashboardSessionPolicy.latestWithSleep(in: sessions)?.id, withSleep.id)
        XCTAssertNil(DashboardSessionPolicy.latestWithSleep(in: [newestNoSleep]))
    }

    /// An all-nil vitals snapshot means "Watch hasn't synced yet", not
    /// "vitals exist" — the policy must skip it (matches the dashboard's
    /// live-refetch trigger).
    func testLatestWithVitalsSkipsEmptySnapshot() {
        var newestEmpty = makeSession(start: date(6, 9, 22), durationMinutes: 480)
        newestEmpty.vitalsSnapshot = emptyVitals
        var olderPopulated = makeSession(start: date(6, 8, 22), durationMinutes: 480)
        olderPopulated.vitalsSnapshot = populatedVitals
        let sessions = [newestEmpty, olderPopulated]

        XCTAssertEqual(DashboardSessionPolicy.latestWithVitals(in: sessions)?.id, olderPopulated.id)
        XCTAssertNil(DashboardSessionPolicy.latestWithVitals(in: [newestEmpty]))
    }

    // MARK: - sessionForDay

    /// Wake-date rule — an overnight that started last night and ended this
    /// morning belongs to TODAY (its wake day), keyed on the sleep
    /// snapshot's `sleepEnd`. The recording's `endDate` may be hours (here
    /// a full day — strap left on) past wake and must NOT decide the day.
    func testSessionForDayAttributesOvernightToWakeDayViaSleepSnapshot() {
        let overnight = makeSession(
            start: date(6, 9, 22),
            durationMinutes: 35 * 60, // endDate lands June 11 — forgot to stop the strap
            sleepEnd: date(6, 10, 6, 30)
        )

        let pickedToday = DashboardSessionPolicy.sessionForDay(date(6, 10, 9), in: [overnight], calendar: calendar)
        XCTAssertEqual(pickedToday?.id, overnight.id)

        XCTAssertNil(DashboardSessionPolicy.sessionForDay(date(6, 9, 9), in: [overnight], calendar: calendar))
        XCTAssertNil(DashboardSessionPolicy.sessionForDay(date(6, 11, 9), in: [overnight], calendar: calendar))
    }

    /// Same wake-date rule via the `sleepEndMs` fallback when no sleep
    /// snapshot was frozen.
    func testSessionForDayAttributesOvernightToWakeDayViaSleepEndMs() {
        let overnight = makeSession(
            start: date(6, 9, 22),
            durationMinutes: 36 * 60, // endDate lands June 11
            sleepEndMs: 8 * 3_600_000 // wake at 06:00 June 10
        )

        let pickedToday = DashboardSessionPolicy.sessionForDay(date(6, 10, 9), in: [overnight], calendar: calendar)
        XCTAssertEqual(pickedToday?.id, overnight.id)

        XCTAssertNil(DashboardSessionPolicy.sessionForDay(date(6, 11, 9), in: [overnight], calendar: calendar))
    }

    /// `.workout` captures never count as the day's reading (mid-effort
    /// physiology would put noisy 3 ms RMSSD readings on the streak).
    func testSessionForDayExcludesWorkoutSessions() {
        let workout = makeSession(start: date(6, 10, 17), durationMinutes: 45, type: .workout)
        XCTAssertNil(DashboardSessionPolicy.sessionForDay(date(6, 10, 9), in: [workout], calendar: calendar))

        // A legitimate quick spot-check on the same day still counts
        // (the rule is exclude-.workout, NOT overnight-only).
        let quick = makeSession(start: date(6, 10, 7), durationMinutes: 5, type: .quick)
        let picked = DashboardSessionPolicy.sessionForDay(date(6, 10, 9), in: [workout, quick], calendar: calendar)
        XCTAssertEqual(picked?.id, quick.id)
    }

    /// Day-attribution side: when a 22-minute
    /// partial-backup recovery shares a day with the real overnight, the
    /// longest-duration overnight wins regardless of array order.
    func testSessionForDayDurationTieBreakPrefersLongestOvernight() {
        let partial = makeSession(start: date(6, 10, 4), durationMinutes: 22)
        let realOvernight = makeSession(
            start: date(6, 9, 22),
            durationMinutes: 480,
            sleepEnd: date(6, 10, 6)
        )

        for ordering in [[partial, realOvernight], [realOvernight, partial]] {
            let picked = DashboardSessionPolicy.sessionForDay(date(6, 10, 9), in: ordering, calendar: calendar)
            XCTAssertEqual(picked?.id, realOvernight.id)
        }
    }

    /// Overnight is the canonical morning reading — it beats a quick
    /// spot-check on the same day even when the quick sorts first.
    func testSessionForDayPrefersOvernightOverQuickSameDay() {
        let quick = makeSession(start: date(6, 10, 8), durationMinutes: 5, type: .quick)
        let overnight = makeSession(
            start: date(6, 9, 22),
            durationMinutes: 480,
            sleepEnd: date(6, 10, 6)
        )

        let picked = DashboardSessionPolicy.sessionForDay(date(6, 10, 9), in: [quick, overnight], calendar: calendar)
        XCTAssertEqual(picked?.id, overnight.id)
    }

    /// With no overnight on the day, the longest non-workout reading wins.
    func testSessionForDayPicksLongestQuickWhenNoOvernight() {
        let shortQuick = makeSession(start: date(6, 10, 7), durationMinutes: 2, type: .quick)
        let longQuick = makeSession(start: date(6, 10, 8), durationMinutes: 5, type: .quick)

        let picked = DashboardSessionPolicy.sessionForDay(date(6, 10, 9), in: [shortQuick, longQuick], calendar: calendar)
        XCTAssertEqual(picked?.id, longQuick.id)
    }

    // MARK: - recentDays

    func testRecentDaysReturnsSevenDaysEndingTodayOldestFirst() {
        let today = date(6, 10, 9)
        let days = DashboardSessionPolicy.recentDays(from: [], today: today, calendar: calendar)

        XCTAssertEqual(days.count, 7)
        XCTAssertEqual(days.last?.date, calendar.startOfDay(for: today))
        XCTAssertEqual(days.first?.date, calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: today)))
        XCTAssertTrue(days.allSatisfy { $0.score == nil && $0.verdict == nil })
    }

    func testRecentDaysScoresFromRecoveryScoreWithVerdict() {
        let today = date(6, 10, 9)
        // Overnight waking this morning — must land in TODAY's cell.
        let overnight = makeSession(
            start: date(6, 9, 22),
            durationMinutes: 480,
            recoveryScore: 7.2,
            sleepEnd: date(6, 10, 6)
        )

        let days = DashboardSessionPolicy.recentDays(from: [overnight], today: today, calendar: calendar)

        XCTAssertEqual(days.last?.score, 72) // 0-10 → 0-100
        XCTAssertEqual(days.last?.verdict, .fair)
        XCTAssertTrue(days.dropLast().allSatisfy { $0.score == nil })
    }

    /// Legacy sessions where `recoveryScore` was never populated fall back
    /// to the HRV-only readiness score rather than rendering "—".
    func testRecentDaysFallsBackToReadinessScoreForLegacySessions() {
        let today = date(6, 10, 9)
        let legacy = makeSession(
            start: date(6, 9, 22),
            durationMinutes: 480,
            recoveryScore: nil,
            readinessScore: 8.0,
            sleepEnd: date(6, 10, 6)
        )

        let days = DashboardSessionPolicy.recentDays(from: [legacy], today: today, calendar: calendar)

        XCTAssertEqual(days.last?.score, 80)
        XCTAssertEqual(days.last?.verdict, .good)
    }
}

// MARK: - The assistant's "today" night

/// The dashboard, the voice shortcut and the model's context name the same
/// recording as "today", and the same pace as the workout card.
@MainActor
final class AssistantTodayNightTests: XCTestCase {
    private let calendar = Calendar.current

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        TestDate.from(DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute), calendar: calendar)
    }

    private func night(start: Date, hours: Double) -> HRVSession {
        var session = HRVSession(startDate: start, tags: [], sessionType: .overnight)
        session.endDate = start.addingTimeInterval(hours * 3600)
        session.state = .complete
        session.recoveryScore = 7
        session.analysisResult = HRVAnalysisResult(
            windowStart: 0, windowEnd: 400,
            timeDomain: TimeDomainMetrics(meanRR: 1000, sdnn: 55, rmssd: 45, pnn50: 20, sdsd: 40, meanHR: 60, sdHR: 5, triangularIndex: nil),
            frequencyDomain: nil,
            nonlinear: NonlinearMetrics(sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5, approxEntropy: 1.3, dfaAlpha1: 0.9, dfaAlpha2: nil, dfaAlpha1R2: 0.95),
            ansMetrics: nil, artifactPercentage: 1, cleanBeatCount: 400, analysisDate: start
        )
        return session
    }

    private func entry(for session: HRVSession) -> SessionArchiveEntry {
        SessionArchiveEntry(
            sessionId: session.id, date: session.startDate, endDate: session.endDate, fileHash: "", filePath: "",
            recoveryScore: session.recoveryScore, meanRMSSD: 45, sessionType: .overnight
        )
    }

    /// A night split by a strap restart: the long first half, then a short
    /// second half that is newer. The dashboard headlines the long half; the
    /// voice answer and the model's "today" must too, and the model's
    /// "yesterday" is the night before, not the other half of tonight.
    func testASplitNightIsTheSameNightOnTheDashboardAndInTheAssistant() throws {
        let previous = night(start: date(24, 22), hours: 8)
        let longHalf = night(start: date(25, 22), hours: 6)
        let shortHalf = night(start: date(26, 4, 30), hours: 2.5)
        let newestFirst = [shortHalf, longHalf, previous]

        let dashboard = try XCTUnwrap(DashboardSessionPolicy.latestOvernightComplete(in: newestFirst, calendar: calendar))
        let assistant = AssistantContextSource.anchorSessions(in: newestFirst, calendar: calendar)
        let voice = DeterministicIntent.todaysOvernightEntry(now: date(26, 9), entries: newestFirst.map(entry(for:)), calendar: calendar)

        XCTAssertEqual(dashboard.id, longHalf.id)
        XCTAssertEqual(assistant.latest?.id, dashboard.id, "the model's today is not the dashboard's")
        XCTAssertEqual(voice?.sessionId, dashboard.id, "the voice answer's today is not the dashboard's")
        XCTAssertEqual(assistant.yesterday?.id, previous.id, "yesterday is the other half of tonight")
    }

    /// A paused run: 50 minutes start to stop, 40 of them running. The
    /// workout record the model reads gives the card's active time, so the
    /// pace worked out from it is the card's pace.
    func testAPausedWorkoutsRecordGivesTheCardsTimeAndPace() throws {
        let start = date(26, 7)
        var run = HRVSession(startDate: start, tags: [], sessionType: .workout)
        run.endDate = start.addingTimeInterval(50 * 60)
        run.state = .complete
        var meta = WorkoutMetadata(sport: .run)
        meta.distanceMeters = 8_000
        meta.samples = stride(from: 0, through: 2_400, by: 60).map {
            WorkoutSample(offsetSec: $0, heartRate: 150, distanceMeters: Double($0) * 8_000 / 2_400, mets: nil)
        }
        run.workoutMetadata = meta
        let settings = SettingsManager(settingsURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("DashboardSessionPolicyTests-\(UUID().uuidString)/user_settings.json"))
        let card = WorkoutStatsCards(session: run, settingsManager: settings, track: [])

        guard case let .record(record) = SessionNamespace.fullRecord(for: run, ftp: .none),
              case let .integer(durationSec)? = record["duration_sec"] else {
            return XCTFail("the workout record has no duration")
        }

        XCTAssertEqual(durationSec, Int(try XCTUnwrap(card.activeDuration)), "the record's duration is not the card's active time")
        XCTAssertEqual(card.units.formatPace(elapsedSec: durationSec, distanceMeters: 8_000), card.avgPaceDisplay)
        guard case let .integer(elapsedSec)? = record["elapsed_sec"] else { return XCTFail("the workout record has no elapsed time") }
        XCTAssertEqual(elapsedSec, 3_000)
    }
}

// MARK: - When the score appears

extension DashboardSessionPolicyTests {
    func testScoreIsShownFromTheFirstNight() {
        XCTAssertFalse(ScoreAppearancePolicy.showsScore(baselineNights: 0))
        for nights in [1, 2, 3, 4, 13, 14, 27, 28, 60] {
            XCTAssertTrue(ScoreAppearancePolicy.showsScore(baselineNights: nights), "night \(nights) holds the score back")
        }
    }

    func testConfidenceStagesFollowTheBaseline() {
        XCTAssertEqual(ScoreAppearancePolicy.stage(baselineNights: 1), .building)
        XCTAssertEqual(ScoreAppearancePolicy.stage(baselineNights: 13), .building)
        XCTAssertEqual(ScoreAppearancePolicy.stage(baselineNights: 14), .provisional)
        XCTAssertEqual(ScoreAppearancePolicy.stage(baselineNights: 27), .provisional)
        XCTAssertEqual(ScoreAppearancePolicy.stage(baselineNights: 28), .full)
    }

    /// Before night 4 there is no personal baseline, so the line under the
    /// verdict must not compare the night with "your usual range".
    func testNoUsualRangeLineBeforeTheBaselineExists() {
        XCTAssertEqual(ScoreAppearancePolicy.personalBaselineNights, 4)
        for verdict in ScoreVerdict.allCases {
            for nights in 0 ..< ScoreAppearancePolicy.personalBaselineNights {
                let line = ScoreAppearancePolicy.subverdict(verdict, baselineNights: nights, pushAllowed: true)
                XCTAssertNotEqual(line, verdict.localizedSubverdict(pushAllowed: true), "\(verdict) on night \(nights)")
                XCTAssertFalse(line.localizedCaseInsensitiveContains("usual range"), "\(verdict) on night \(nights): \(line)")
            }
            XCTAssertEqual(
                ScoreAppearancePolicy.subverdict(verdict, baselineNights: ScoreAppearancePolicy.personalBaselineNights, pushAllowed: true),
                verdict.localizedSubverdict(pushAllowed: true)
            )
            XCTAssertEqual(ScoreAppearancePolicy.subverdict(verdict, baselineNights: nil, pushAllowed: true), verdict.localizedSubverdict(pushAllowed: true))
        }
    }

    /// The line under the verdict places the score, not HRV, against the
    /// usual range, and names it: an 83 carried by sleep and vitals with HRV
    /// in its band must not read as "above your usual range" beside the
    /// score detail's "Within your usual range" for HRV.
    @MainActor
    func testTheVerdictLineNamesTheScore() {
        pinEnglishLanguage()
        let lines = ScoreVerdict.allCases.map { $0.localizedSubverdict(pushAllowed: true) }
        XCTAssertEqual(Set(lines).count, lines.count)
        for line in lines {
            XCTAssertNotNil(line.range(of: "^Score (well above|above|in|below|well below|far below) your (usual|normal) range\\.", options: .regularExpression), line)
        }
    }

    /// An Excellent score offers a hard day only when the advice gate allows
    /// one; held back, its line offers normal training.
    func testTheExcellentLineOffersAHardDayOnlyWhenThePushIsAllowed() {
        let full = ScoreAppearancePolicy.personalBaselineNights
        let allowed = ScoreAppearancePolicy.subverdict(.excellent, baselineNights: full, pushAllowed: true)
        let held = ScoreAppearancePolicy.subverdict(.excellent, baselineNights: full, pushAllowed: false)
        XCTAssertEqual(allowed, ScoreVerdict.excellent.localizedSubverdict(pushAllowed: true))
        XCTAssertNotEqual(held, allowed)
        XCTAssertEqual(held, ScoreVerdict.excellent.localizedSubverdict(pushAllowed: false))
        for verdict in ScoreVerdict.allCases where verdict != .excellent {
            XCTAssertEqual(verdict.localizedSubverdict(pushAllowed: false), verdict.localizedSubverdict(pushAllowed: true), "\(verdict)")
        }
    }
}
