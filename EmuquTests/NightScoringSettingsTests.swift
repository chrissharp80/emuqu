@testable import Emuqu
import XCTest

/// A night is scored with its own age and Comeback status, read on the
/// night's end and frozen on the breakdown, never with today's.
extension RecoveryScoreCalculatorTests {
    private var calendar: Calendar { Calendar.current }

    private func daysAgo(_ days: Int) -> Date {
        calendar.date(byAdding: .day, value: -days, to: Date()) ?? Date()
    }

    /// A Tier 3 night: HRV, sleep and vitals all present, so the Comeback
    /// weights show in the HRV factor's weight.
    private func tierThreeHRVWeight(config: RecoveryScoreCalculator.ScoringConfiguration, night: Date) -> Double? {
        let sleep = makeSleepData(
            totalSleepMinutes: 440, inBedMinutes: 470, deepSleepMinutes: 75, remSleepMinutes: 95,
            awakeMinutes: 30, sleepEfficiency: 93.6
        )
        let vitals = RecoveryVitals(
            respiratoryRate: 14.5, respiratoryRateBaseline: 14.5,
            oxygenSaturation: 97.0, oxygenSaturationMin: 96.0,
            wristTemperature: 0.1, wristTemperatureBaseline: 0.0,
            restingHeartRate: 57.0
        )
        let breakdown = RecoveryScoreCalculator.calculateWithBreakdown(
            RecoveryScoreCalculator.ScoreInputs(
                hrvReadiness: nil, rmssd: 44.0, meanHR: 57.0, dfaAlpha1: 0.85, baselineStats: baselineStats,
                sleepData: sleep, vitals: vitals, typicalSleepHours: 7.5
            ),
            trainingContext: nil, config: config, referenceDate: night
        ).scoredForTest
        return breakdown.factors.first { $0.label == RecoveryScoreCalculator.ScoreFactor.Label.hrv }?.weight
    }

    /// Comeback switched on today does not cover a night a month ago.
    func testAPastNightIsNotScoredWithTodaysComebackMode() throws {
        var settings = UserSettings()
        settings.enableSleepIntegration = true
        settings.comebackModeStartDate = Date()
        let weight = try XCTUnwrap(tierThreeHRVWeight(
            config: RecoveryScoreCalculator.ScoringConfiguration(from: settings), night: daysAgo(30)
        ))
        XCTAssertEqual(weight, 0.60, accuracy: 0.0001)
    }

    /// Comeback switched on 40 days ago covered a night 35 days ago, though
    /// it has since run out.
    func testAPastNightInsideItsComebackWindowKeepsTheComebackWeights() throws {
        var settings = UserSettings()
        settings.enableSleepIntegration = true
        settings.comebackModeStartDate = daysAgo(40)
        let weight = try XCTUnwrap(tierThreeHRVWeight(
            config: RecoveryScoreCalculator.ScoringConfiguration(from: settings), night: daysAgo(35)
        ))
        XCTAssertEqual(weight, 0.80, accuracy: 0.0001)
    }

    func testTheBreakdownFreezesTheNightsAgeAndComebackStatus() {
        var settings = UserSettings()
        settings.birthday = calendar.date(byAdding: .year, value: -41, to: daysAgo(10))
        settings.comebackModeStartDate = daysAgo(12)
        let breakdown = RecoveryScoreCalculator.calculateWithBreakdown(
            RecoveryScoreCalculator.ScoreInputs(
                hrvReadiness: nil, rmssd: 44.0, meanHR: 57.0, dfaAlpha1: 0.85, baselineStats: baselineStats,
                sleepData: nil, vitals: nil, typicalSleepHours: 7.5
            ),
            trainingContext: nil, config: RecoveryScoreCalculator.ScoringConfiguration(from: settings),
            referenceDate: daysAgo(11)
        ).scoredForTest
        XCTAssertEqual(breakdown.scoredWith, RecoveryScoreCalculator.NightScoringSettings(isComebackModeActive: true, userAge: 40))
    }

    /// A re-score reads the Comeback status frozen with the night, even after
    /// the user switched Comeback off (which clears its start date).
    func testARescoreReadsTheComebackStatusFrozenOnTheBreakdown() {
        var settings = UserSettings()
        settings.comebackModeStartDate = nil
        var session = HRVSession(
            id: UUID(), startDate: daysAgo(3).addingTimeInterval(-8 * 3600), endDate: daysAgo(3),
            state: .complete, rrSeries: nil, analysisResult: nil, artifactFlags: nil
        )
        session.scoreBreakdown = RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: 70, tier: 3, factors: [], penalties: [],
            scoredWith: RecoveryScoreCalculator.NightScoringSettings(isComebackModeActive: true, userAge: 40)
        )
        let config = RecoveryScoreCalculator.ScoringConfiguration(for: session, settings: settings)
        XCTAssertTrue(config.isComebackModeActive)
        XCTAssertEqual(config.userAge, 40)
        XCTAssertTrue(config.onNight(Date()).isComebackModeActive, "A frozen value is not read again on another date")
    }

    /// A night restored from iCloud carries its Comeback status without the
    /// age: the re-score keeps that status, even after Comeback was switched
    /// off, and reads the age from the birthday as of the night.
    func testARestoredNightTakesItsAgeFromTheBirthdayAndKeepsItsComeback() throws {
        var settings = UserSettings()
        settings.comebackModeStartDate = nil
        let night = daysAgo(3)
        settings.birthday = calendar.date(byAdding: .year, value: -41, to: calendar.date(byAdding: .day, value: 1, to: night) ?? night)
        var session = HRVSession(
            id: UUID(), startDate: night.addingTimeInterval(-8 * 3600), endDate: night,
            state: .complete, rrSeries: nil, analysisResult: nil, artifactFlags: nil
        )
        session.scoreBreakdown = RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: 70, tier: 3, factors: [], penalties: [],
            scoredWith: RecoveryScoreCalculator.NightScoringSettings(isComebackModeActive: true, userAge: nil)
        )
        let config = RecoveryScoreCalculator.ScoringConfiguration(for: session, settings: settings).onNight(night)
        XCTAssertTrue(config.isComebackModeActive)
        XCTAssertEqual(config.userAge, 40, "the age is the night's, from the birthday")
    }

    func testAgeIsTakenOnTheNightNotToday() throws {
        var settings = UserSettings()
        let birthday = try XCTUnwrap(calendar.date(from: DateComponents(year: 1986, month: 12, day: 25)))
        settings.birthday = birthday
        let dayBefore = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 7)))
        let dayAfter = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 7)))
        XCTAssertEqual(settings.age(on: dayBefore), 39)
        XCTAssertEqual(settings.age(on: dayAfter), 40)
    }

    func testABreakdownStoredWithoutNightSettingsDecodesWithNone() throws {
        let json = Data(#"{"compositeScore":70,"tier":1,"factors":[],"penalties":[],"scoringVersion":"v3.38.dec2026"}"#.utf8)
        let decoded = try JSONDecoder().decode(RecoveryScoreCalculator.ScoreBreakdown.self, from: json)
        XCTAssertNil(decoded.scoredWith)
        let frozen = RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: 70, tier: 1, factors: [], penalties: [],
            scoredWith: RecoveryScoreCalculator.NightScoringSettings(isComebackModeActive: false, userAge: 52)
        )
        let roundTrip = try JSONDecoder().decode(
            RecoveryScoreCalculator.ScoreBreakdown.self, from: JSONEncoder().encode(frozen)
        )
        XCTAssertEqual(roundTrip.scoredWith, frozen.scoredWith)
    }
}
