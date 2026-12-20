@testable import Emuqu
import XCTest

/// Tests for crediting daytime naps toward the recovery score's sleep DURATION:
/// the score effect, the pure nap-aggregation logic, the nap window, and the
/// SleepData nap plumbing / Codable back-compat.
final class NapSleepCreditTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: - Score effect

    /// A 3h night alone reads as sleep debt; the same night plus a qualifying 3h
    /// nap (6h total) must score strictly higher — nap minutes count toward the
    /// 24h duration and relax the duration-debt ceiling.
    func testNapRaisesShortNightSleepScore() throws {
        let shortNight = SleepData(
            date: baseDate, totalSleepMinutes: 180, inBedMinutes: 195,
            deepSleepMinutes: 30, remSleepMinutes: 40,
            awakeMinutes: 15, sleepEfficiency: 92, boundarySource: .healthKit
        )
        let withNap = shortNight.withNapSleepMinutes(180)

        let noNap = RecoveryScoreCalculator.calculateSleepScore(
            sleepData: shortNight, typicalSleepHours: 8.0, userAge: 40
        )
        let napped = RecoveryScoreCalculator.calculateSleepScore(
            sleepData: withNap, typicalSleepHours: 8.0, userAge: 40
        )
        let nappedScore = try XCTUnwrap(napped)
        let noNapScore = try XCTUnwrap(noNap)
        XCTAssertGreaterThan(
            nappedScore, noNapScore,
            "A qualifying nap must raise a short night's sleep score"
        )
    }

    /// The nap only affects duration: night-only architecture totals are untouched.
    func testNapLeavesNightArchitectureUntouched() {
        let night = SleepData(
            date: baseDate, totalSleepMinutes: 300, inBedMinutes: 310,
            deepSleepMinutes: 60, remSleepMinutes: 75,
            awakeMinutes: 10, sleepEfficiency: 96, boundarySource: .healthKit
        )
        let withNap = night.withNapSleepMinutes(120)
        XCTAssertEqual(withNap.nightSleepMinutes, 300)
        XCTAssertEqual(withNap.deepSleepMinutes, 60)
        XCTAssertEqual(withNap.remSleepMinutes, 75)
        XCTAssertEqual(withNap.totalSleepIncludingNapMinutes, 420)
        XCTAssertEqual(night.totalSleepIncludingNapMinutes, 300, "No nap → 24h total equals the night")
    }

    /// A non-positive nap clears the field rather than storing 0 / negatives.
    func testNonPositiveNapClearsField() {
        let night = SleepData(
            date: baseDate, totalSleepMinutes: 300, inBedMinutes: 300,
            awakeMinutes: 0, sleepEfficiency: 100, boundarySource: .healthKit
        )
        XCTAssertNil(night.withNapSleepMinutes(0).napSleepMinutes)
        XCTAssertNil(night.withNapSleepMinutes(-5).napSleepMinutes)
    }

    // MARK: - Codable back-compat

    func testCodableRoundTripPreservesNap() throws {
        let night = SleepData(
            date: baseDate, totalSleepMinutes: 200, inBedMinutes: 210,
            napSleepMinutes: 95, awakeMinutes: 10, sleepEfficiency: 95,
            boundarySource: .healthKit
        )
        let decoded = try JSONDecoder().decode(
            SleepData.self, from: JSONEncoder().encode(night)
        )
        XCTAssertEqual(decoded.napSleepMinutes, 95)
    }

    /// Data without a nap (the legacy shape — the field is absent/null) decodes
    /// to nil, and the 24h total falls back to the night alone.
    func testMissingNapDecodesToNil() throws {
        let legacy = SleepData(
            date: baseDate, totalSleepMinutes: 200, inBedMinutes: 210,
            awakeMinutes: 10, sleepEfficiency: 95, boundarySource: .healthKit
        )
        let decoded = try JSONDecoder().decode(
            SleepData.self, from: JSONEncoder().encode(legacy)
        )
        XCTAssertNil(decoded.napSleepMinutes)
        XCTAssertEqual(decoded.totalSleepIncludingNapMinutes, 200)
    }

    // MARK: - Nap aggregation (episode grouping / floor / union)

    private func iv(_ startMin: Double, _ endMin: Double) -> (start: Date, end: Date) {
        (baseDate.addingTimeInterval(startMin * 60), baseDate.addingTimeInterval(endMin * 60))
    }

    private func aggregate(_ intervals: [(start: Date, end: Date)]) -> Int {
        SleepHealthQueries.qualifyingNapMinutes(
            asleepIntervals: intervals,
            episodeGapSeconds: TimeInterval(SleepConstants.napEpisodeGapMinutes * 60),
            floorSeconds: TimeInterval(SleepConstants.napMinimumMinutesToCount * 60)
        )
    }

    func testLongNapCounts() {
        XCTAssertEqual(aggregate([iv(0, 90)]), 90)
    }

    func testShortNapBelowFloorIgnored() {
        XCTAssertEqual(aggregate([iv(0, 15)]), 0)
    }

    func testSeparateEpisodesEachGetTheFloor() {
        // A 40-min morning nap and a 10-min afternoon microsleep (>60m apart):
        // only the 40-min episode clears the floor.
        XCTAssertEqual(aggregate([iv(0, 40), iv(200, 210)]), 40)
    }

    func testOverlappingSamplesCountOnce() {
        // Overlapping stage samples in one episode union to 60, not 75.
        XCTAssertEqual(aggregate([iv(0, 45), iv(30, 60)]), 60)
    }

    func testNearbySamplesFormOneEpisode() {
        // Two 15-min samples 10 min apart (< gap) → one episode, 30 asleep min,
        // clears the 20-min floor.
        XCTAssertEqual(aggregate([iv(0, 15), iv(25, 40)]), 30)
    }

    func testEmptyIntervalsYieldZero() {
        XCTAssertEqual(aggregate([]), 0)
        XCTAssertEqual(aggregate([iv(30, 30)]), 0) // zero-length dropped
    }

    // MARK: - Nap episode times

    private func episodes(_ intervals: [(start: Date, end: Date)]) -> [DateInterval] {
        SleepHealthQueries.qualifyingNapEpisodes(
            asleepIntervals: intervals,
            episodeGapSeconds: TimeInterval(SleepConstants.napEpisodeGapMinutes * 60),
            floorSeconds: TimeInterval(SleepConstants.napMinimumMinutesToCount * 60)
        )
    }

    /// Each qualifying episode runs from its first asleep moment to its last;
    /// an episode under the floor gets no time, as it gets no minutes.
    func testEpisodesSpanFirstToLastAsleepAndSkipShortOnes() {
        let found = episodes([iv(0, 15), iv(25, 40), iv(200, 210)])
        XCTAssertEqual(found, [DateInterval(start: iv(0, 0).start, end: iv(40, 40).start)])
    }

    func testEpisodesMatchTheMinutesTheyCount() {
        XCTAssertEqual(episodes([iv(0, 40), iv(200, 260)]).count, 2)
        XCTAssertEqual(aggregate([iv(0, 40), iv(200, 260)]), 100)
        XCTAssertTrue(episodes([]).isEmpty)
    }

    /// The nap's times ride with its minutes through crediting, a later write
    /// that keeps the credit, and the archive's encoding.
    func testNapTimesTravelWithTheCredit() throws {
        let napTime = DateInterval(start: baseDate, duration: 110 * 60)
        let night = SleepData(
            date: baseDate, totalSleepMinutes: 240, inBedMinutes: 260,
            awakeMinutes: 20, sleepEfficiency: 92, boundarySource: .healthKit
        )
        let credited = night.creditingNap(NapCredit(minutes: 110, episodes: [napTime]))
        XCTAssertEqual(credited.napEpisodes, [napTime])
        XCTAssertEqual(night.keepingNapCredit(of: credited).napEpisodes, [napTime])
        let decoded = try JSONDecoder().decode(SleepData.self, from: JSONEncoder().encode(credited))
        XCTAssertEqual(decoded.napEpisodes, [napTime])
        XCTAssertNil(night.creditingNap(.none).napEpisodes)
    }

    /// The Sleep page leads with the night plus the nap and splits that total
    /// into its parts; a night with no nap leads with the night alone.
    func testCreditedFigureIsTheNightPlusTheNap() {
        let night = SleepData(
            date: baseDate, totalSleepMinutes: 253, inBedMinutes: 270,
            awakeMinutes: 17, sleepEfficiency: 94, boundarySource: .healthKit
        )
        let napped = night.withNapSleepMinutes(136, episodes: [DateInterval(start: baseDate, duration: 137 * 60)])
        XCTAssertEqual(night.creditedSleepFormatted, night.nightSleepFormatted)
        XCTAssertNil(night.nightPlusNapLine)
        XCTAssertEqual(napped.totalSleepIncludingNapMinutes, 389)
        XCTAssertNotEqual(napped.creditedSleepFormatted, napped.nightSleepFormatted)
        let parts = napped.nightPlusNapLine ?? "missing parts"
        XCTAssertTrue(parts.contains(napped.nightSleepFormatted))
        XCTAssertTrue(parts.contains(napped.napSleepFormatted ?? "missing nap"))
    }

    /// The night's own figure stays the night; the nap is named on its own
    /// line, with its time when stored and without it for older nights.
    func testNightFigureStaysTheNightAndTheNapIsNamedApart() {
        let night = SleepData(
            date: baseDate, totalSleepMinutes: 240, inBedMinutes: 260,
            awakeMinutes: 20, sleepEfficiency: 92, boundarySource: .healthKit
        )
        XCTAssertNil(night.napSourceLine)
        let timed = night.withNapSleepMinutes(110, episodes: [DateInterval(start: baseDate, duration: 110 * 60)])
        let untimed = night.withNapSleepMinutes(110)
        XCTAssertEqual(timed.nightSleepFormatted, night.nightSleepFormatted)
        XCTAssertNotNil(timed.napTimesFormatted)
        XCTAssertNil(untimed.napTimesFormatted)
        XCTAssertNotNil(timed.napSourceLine)
        XCTAssertNotNil(untimed.napSourceLine)
        XCTAssertNotEqual(timed.napSourceLine, untimed.napSourceLine)
        XCTAssertNil(night.napShortLine)
        XCTAssertNil(night.napSpokenLine(duration: "1 hour"))
        let times = timed.napTimesFormatted ?? "missing times"
        XCTAssertTrue(timed.napShortLine?.contains(times) == true)
        XCTAssertTrue(timed.napSpokenLine(duration: "1 hour")?.contains(times) == true)
        XCTAssertNotNil(untimed.napShortLine)
        XCTAssertNotNil(untimed.napSpokenLine(duration: "1 hour"))
    }

    /// The score breakdown quotes the night and names a credited nap after it.
    func testSleepSentenceNamesTheNap() {
        let napped = ScoreDetailBuilder.SleepDetailInputs(hours: 4, creditedHours: 5.8, eff: 92, target: 8)
        let plain = ScoreDetailBuilder.SleepDetailInputs(hours: 4, creditedHours: 4, eff: 92, target: 8)
        XCTAssertEqual(napped.napHoursText, NarrativeLanguage.number(1.8, decimals: 1))
        XCTAssertNil(plain.napHoursText)
        let withNap = ScoreDetailBuilder.sleepSentence(score: 50, napped)
        let without = ScoreDetailBuilder.sleepSentence(score: 50, plain)
        XCTAssertTrue(withNap.contains(NarrativeLanguage.number(1.8, decimals: 1)))
        XCTAssertFalse(without.contains(NarrativeLanguage.number(1.8, decimals: 1)))
    }

    // MARK: - Nap window

    func testNapWindowIsTheGapBetweenNights() {
        let schedule = SleepSchedule(bedtimeHour: 22, bedtimeMinute: 0, sleepHours: 8.0)
        let window = schedule.daytimeNapWindow(relativeTo: baseDate)
        // Ends exactly where this night's overnight window begins — no evening overlap.
        XCTAssertEqual(window.end, schedule.overnightWindowStart(relativeTo: baseDate))
        XCTAssertLessThan(window.start, window.end)
        // Starts at the prior night's overnight-window end (this morning's wake +
        // 4.5h), so a morning back-to-sleep can never be counted as a nap.
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: window.end)
        let wake = TestDate.settingTime(
            hour: schedule.wakeHour,
            minute: schedule.wakeMinute,
            of: dayStart,
            calendar: cal
        )
        XCTAssertEqual(window.start.timeIntervalSince(wake), 4.5 * 3600, accuracy: 1)
    }

    /// AM bedtime (2 AM sleeper) must still produce a sane daytime gap that ends
    /// at the overnight-window start and never runs into a night.
    func testNapWindowAMBedtime() {
        let schedule = SleepSchedule(bedtimeHour: 2, bedtimeMinute: 0, sleepHours: 6.0) // bed 2 AM, wake 8 AM
        let cal = Calendar.current
        let anchor = TestDate.settingTime(hour: 2, of: baseDate, calendar: cal)
        let window = schedule.daytimeNapWindow(relativeTo: anchor)
        XCTAssertEqual(window.end, schedule.overnightWindowStart(relativeTo: anchor))
        let len = window.end.timeIntervalSince(window.start)
        XCTAssertGreaterThan(len, 0)
        XCTAssertLessThanOrEqual(len, 14 * 3600) // a plausible waking-day gap, not a runaway window
    }
}
