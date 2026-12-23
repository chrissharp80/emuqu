@testable import Emuqu
import XCTest

/// Tests for CauseDetector and individual detection strategies
/// Validates that probable causes are correctly identified from HRV patterns
@MainActor
final class CauseDetectorTests: XCTestCase {
    /// The copy these tests assert is English; the app's language follows
    /// the host's unless pinned.
    override func setUp() async throws {
        try await super.setUp()
        pinEnglishLanguage()
    }

    var detector = CauseDetector()

    // MARK: - Test Context Helpers

    private func createContext(
        rmssd: Double = 40.0,
        stressIndex: Double? = 150.0,
        lfHfRatio: Double? = 1.5,
        dfaAlpha1: Double? = 0.9,
        pnn50: Double? = 15.0,
        isGoodReading: Bool = false,
        isExcellentReading: Bool = false,
        tags: Set<ReadingTag> = [],
        totalSleepMinutes: Int = 420,
        sleepEfficiency: Double = 85.0,
        session: HRVSession = HRVSession(),
        recentSessions: [HRVSession] = []
    ) -> CauseDetectionContext {
        let trendStats = AnalysisSummaryGenerator.TrendStats(
            hasData: true,
            avgRMSSD: 45.0,
            baselineRMSSD: 42.0,
            avgHR: 58.0,
            baselineHR: 55.0,
            avgStress: 120.0,
            baselineStress: 110.0,
            avgReadiness: 75.0,
            sessionCount: 7,
            daySpan: 14,
            trend7Day: nil,
            trend30Day: nil
        )

        let sleepInput = AnalysisSleepInput(
            totalSleepMinutes: totalSleepMinutes,
            inBedMinutes: totalSleepMinutes + 30,
            deepSleepMinutes: totalSleepMinutes / 4,
            remSleepMinutes: totalSleepMinutes / 4,
            awakeMinutes: 15,
            sleepEfficiency: sleepEfficiency
        )

        return CauseDetectionContext(
            rmssd: rmssd,
            stressIndex: stressIndex,
            lfHfRatio: lfHfRatio,
            dfaAlpha1: dfaAlpha1,
            pnn50: pnn50,
            isGoodReading: isGoodReading,
            isExcellentReading: isExcellentReading,
            selectedTags: tags,
            trendStats: trendStats,
            sleepInput: sleepInput,
            sleepTrend: nil,
            session: session,
            recentSessions: recentSessions
        )
    }

    // MARK: - Aggregator Tests

    func testDetectorReturnsLimitedCauses() {
        let context = createContext(rmssd: 20.0, stressIndex: 300.0)

        let causes = detector.detectCauses(in: context, limit: 3)

        XCTAssertLessThanOrEqual(causes.count, 3)
    }

    func testDetectorSortsByWeight() {
        let context = createContext(rmssd: 20.0, stressIndex: 300.0)

        let causes = detector.detectCauses(in: context, limit: 10)

        // Ordering is only observable with two or more causes; this context
        // (very low RMSSD, very high stress index) produces several.
        XCTAssertGreaterThan(causes.count, 1, "Expected several causes to compare, got \(causes.count)")
        // Verify causes are sorted by weight (descending)
        for (higher, lower) in zip(causes, causes.dropFirst()) {
            XCTAssertGreaterThanOrEqual(higher.rankingWeight, lower.rankingWeight)
        }
    }

    /// A detector built with one strategy runs that strategy alone: it
    /// returns the severe detector's own causes, where the default detector
    /// finds more in the same context.
    func testDetectorWithCustomStrategies() {
        let customDetector = CauseDetector(strategies: [SevereCauseDetector()])

        let context = createContext(rmssd: 15.0, stressIndex: 400.0)
        let causes = customDetector.detectCauses(in: context, limit: 10)

        XCTAssertEqual(causes.map(\.cause), ["Sharp HRV Drop"])
        XCTAssertEqual(causes.map(\.cause), SevereCauseDetector().detectCauses(in: context).map(\.cause))
        XCTAssertGreaterThan(CauseDetector().detectCauses(in: context, limit: 10).count, causes.count,
                             "the default detector finds no more than the one strategy, so this proves nothing")
    }

    // MARK: - Positive Cause Detector Tests

    func testPositiveDetectorOnlyTriggersForGoodReadings() {
        let positiveDetector = PositiveCauseDetector()

        let badContext = createContext(rmssd: 20.0, isGoodReading: false)
        let goodContext = createContext(rmssd: 60.0, isGoodReading: true, totalSleepMinutes: 480)

        let badCauses = positiveDetector.detectCauses(in: badContext)
        let goodCauses = positiveDetector.detectCauses(in: goodContext)

        XCTAssertTrue(badCauses.isEmpty, "Should not detect positive causes for bad readings")
        XCTAssertTrue(goodCauses.contains { $0.cause == "Solid Sleep" },
                      "Eight hours of sleep on a good reading is a positive cause: \(goodCauses.map(\.cause))")
    }

    func testPositiveDetectorDetectsSolidSleep() {
        let positiveDetector = PositiveCauseDetector()

        let context = createContext(
            rmssd: 55.0,
            isGoodReading: true,
            totalSleepMinutes: 480, // 8 hours
            sleepEfficiency: 92.0
        )

        let causes = positiveDetector.detectCauses(in: context)

        let sleepCause = causes.first { $0.cause.lowercased().contains("sleep") }
        XCTAssertNotNil(sleepCause, "Should detect solid sleep as positive factor")
    }

    // MARK: - Severe Cause Detector Tests

    func testSevereDetectorSkipsGoodReadings() {
        let severeDetector = SevereCauseDetector()

        let goodContext = createContext(rmssd: 60.0, isGoodReading: true)
        let causes = severeDetector.detectCauses(in: goodContext)

        XCTAssertTrue(causes.isEmpty, "Should not detect severe causes for good readings")
    }

    /// RMSSD 15 ms against a 45 ms average of seven sessions is 67 % below
    /// it: past the 50 % line, a sharp drop. 28 ms (38 % below) is a major
    /// drop. The session carries no heart rate, so no HR cause joins them.
    func testSevereDetectorDetectsHRVCrash() {
        let severeDetector = SevereCauseDetector()

        let crash = severeDetector.detectCauses(in: createContext(rmssd: 15.0, stressIndex: 350.0))
        XCTAssertEqual(crash.map(\.cause), ["Sharp HRV Drop"])
        XCTAssertEqual(crash.first?.confidence, .critical)

        let drop = severeDetector.detectCauses(in: createContext(rmssd: 28.0))
        XCTAssertEqual(drop.map(\.cause), ["Major HRV Drop"])
        XCTAssertEqual(drop.first?.confidence, .veryHigh)

        XCTAssertTrue(severeDetector.detectCauses(in: createContext(rmssd: 40.0)).isEmpty,
                      "11 % below the average is no severe drop")
    }

    // MARK: - Tag-Based Cause Detector Tests

    func testTagDetectorDetectsAlcohol() {
        let tagDetector = TagBasedCauseDetector()

        let alcoholTag = ReadingTag(name: "Alcohol", colorHex: "#FF0000", isSystem: true)
        let context = createContext(rmssd: 25.0, tags: [alcoholTag])

        let causes = tagDetector.detectCauses(in: context)

        let alcoholCause = causes.first { $0.cause.lowercased().contains("alcohol") }
        XCTAssertNotNil(alcoholCause)
        XCTAssertTrue(alcoholCause?.confidence == .veryHigh || alcoholCause?.confidence == .high)
    }

    func testTagDetectorDetectsPoorSleep() {
        let tagDetector = TagBasedCauseDetector()

        let poorSleepTag = ReadingTag(name: "Poor Sleep", colorHex: "#888888", isSystem: true)
        let context = createContext(rmssd: 25.0, dfaAlpha1: 1.2, tags: [poorSleepTag])

        let causes = tagDetector.detectCauses(in: context)

        let sleepCause = causes.first { $0.cause.lowercased().contains("sleep") }
        XCTAssertNotNil(sleepCause)
    }

    func testTagDetectorDetectsStress() {
        let tagDetector = TagBasedCauseDetector()

        let stressTag = ReadingTag(name: "Stressed", colorHex: "#FFA500", isSystem: true)
        let context = createContext(rmssd: 25.0, lfHfRatio: 4.0, tags: [stressTag])

        let causes = tagDetector.detectCauses(in: context)

        let stressCause = causes.first { $0.cause.lowercased().contains("stress") }
        XCTAssertNotNil(stressCause)
    }

    func testTagDetectorDetectsIllness() {
        let tagDetector = TagBasedCauseDetector()

        let illnessTag = ReadingTag(name: "Illness", colorHex: "#00FF00", isSystem: true)
        let context = createContext(rmssd: 15.0, tags: [illnessTag])

        let causes = tagDetector.detectCauses(in: context)

        let illnessCause = causes.first { $0.cause.lowercased().contains("illness") }
        XCTAssertNotNil(illnessCause)
        XCTAssertEqual(illnessCause?.confidence, .veryHigh)
    }

    func testTagDetectorSkipsGoodReadings() {
        let tagDetector = TagBasedCauseDetector()

        let alcoholTag = ReadingTag(name: "Alcohol", colorHex: "#FF0000", isSystem: true)
        let context = createContext(rmssd: 60.0, isGoodReading: true, tags: [alcoholTag])

        let causes = tagDetector.detectCauses(in: context)

        XCTAssertTrue(causes.isEmpty, "Should not report negative causes for good readings")
    }

    // MARK: - Sleep Cause Detector Tests

    func testSleepDetectorDetectsInsufficientSleep() {
        let sleepDetector = SleepCauseDetector()

        let context = createContext(
            rmssd: 25.0,
            totalSleepMinutes: 300, // 5 hours
            sleepEfficiency: 85.0
        )

        let causes = sleepDetector.detectCauses(in: context)

        let sleepCause = causes.first { $0.cause.lowercased().contains("insufficient") || $0.cause.lowercased().contains("sleep") }
        XCTAssertNotNil(sleepCause)
    }

    func testSleepDetectorDetectsFragmentedSleep() {
        let sleepDetector = SleepCauseDetector()

        let context = createContext(
            rmssd: 25.0,
            totalSleepMinutes: 420,
            sleepEfficiency: 70.0 // Low efficiency with adequate time = fragmented
        )

        let causes = sleepDetector.detectCauses(in: context)

        let fragmentedCause = causes.first { $0.cause.lowercased().contains("fragment") }
        XCTAssertNotNil(fragmentedCause)
    }

    func testSleepDetectorSkipsGoodReadings() {
        let sleepDetector = SleepCauseDetector()

        let context = createContext(
            rmssd: 60.0,
            isGoodReading: true,
            totalSleepMinutes: 300 // Short sleep but good reading
        )

        let causes = sleepDetector.detectCauses(in: context)

        // For good readings, sleep detector returns positive causes or none
        let negativeCause = causes.first { $0.cause.lowercased().contains("insufficient") }
        XCTAssertNil(negativeCause)
    }

    // MARK: - Metric-Based Cause Detector Tests

    func testMetricDetectorSkipsGoodReadings() {
        let metricDetector = MetricBasedCauseDetector()

        let context = createContext(rmssd: 60.0, isGoodReading: true)
        let causes = metricDetector.detectCauses(in: context)

        XCTAssertTrue(causes.isEmpty)
    }

    func testMetricDetectorDetectsUntaggedStress() {
        let metricDetector = MetricBasedCauseDetector()

        let context = createContext(
            rmssd: 25.0,
            stressIndex: 250.0,
            lfHfRatio: 4.0 // High sympathetic
        )

        let causes = metricDetector.detectCauses(in: context)

        let stressCause = causes.first { $0.cause.lowercased().contains("stress") }
        XCTAssertNotNil(stressCause)
    }

    func testMetricDetectorSkipsWhenTagged() {
        let metricDetector = MetricBasedCauseDetector()

        let stressTag = ReadingTag(name: "Stressed", colorHex: "#FFA500", isSystem: true)
        let context = createContext(
            rmssd: 25.0,
            stressIndex: 250.0,
            lfHfRatio: 4.0,
            tags: [stressTag]
        )

        let causes = metricDetector.detectCauses(in: context)

        // Should not duplicate - stress is already tagged
        let untaggedStressCause = causes.first { $0.cause == "Unidentified Stress" }
        XCTAssertNil(untaggedStressCause)
    }

    func testTrainingLoadRuleReadsOnlyAMeasuredPNN50() {
        let metricDetector = MetricBasedCauseDetector()
        let isTrainingLoad: (DetectedCause) -> Bool = { $0.cause == "Accumulated Training Load" }

        let measured = metricDetector.detectCauses(in: createContext(rmssd: 25.0, dfaAlpha1: 1.2, pnn50: 5.0))
        let estimated = metricDetector.detectCauses(in: createContext(rmssd: 25.0, dfaAlpha1: 1.2, pnn50: nil))

        XCTAssertTrue(measured.contains(where: isTrainingLoad))
        XCTAssertFalse(estimated.contains(where: isTrainingLoad), "An estimated pNN50 goes in as nil and fires nothing")
    }

    // MARK: - Pattern Cause Detector Tests

    func testPatternDetectorSkipsGoodReadings() {
        let patternDetector = PatternCauseDetector()

        let context = createContext(rmssd: 60.0, isGoodReading: true)
        let causes = patternDetector.detectCauses(in: context)

        XCTAssertTrue(causes.isEmpty)
    }

    func testPatternDetectorRequiresSufficientHistory() {
        let patternDetector = PatternCauseDetector()

        // Context with empty recent sessions
        let context = createContext(rmssd: 25.0)
        let causes = patternDetector.detectCauses(in: context)

        // Without history, no day-of-week patterns can be detected
        XCTAssertTrue(causes.isEmpty)
    }

    // MARK: - Detected Cause Conversion Tests

    func testDetectedCauseToProbableCause() {
        let cause = DetectedCause(
            cause: "Test Cause",
            confidence: .high,
            explanation: "Test explanation",
            rankingWeight: 0.8
        )

        let probableCause = cause.toProbableCause()

        XCTAssertEqual(probableCause.cause, "Test Cause")
        XCTAssertEqual(probableCause.confidence, "Clear pattern match")
        XCTAssertEqual(probableCause.explanation, "Test explanation")
    }

    // MARK: - Confidence Level Tests

    /// The labels describe how completely the pattern matched, not confidence
    /// that the cause is true.
    ///
    /// A scale like "Critical", "Very High", "High", "Moderate", "Low",
    /// printed beside a sentence about illness, reads as a
    /// probability, and none of these rules has an outcome dataset behind it.
    /// This test pins the register: no label may state how
    /// likely the CAUSE is, only how completely the DATA matched.
    func testConfidenceLabelsDescribeMatchStrengthNotLikelihood() {
        XCTAssertEqual(DetectedCause.CauseConfidence.critical.rawValue, "Full pattern match")
        XCTAssertEqual(DetectedCause.CauseConfidence.veryHigh.rawValue, "Strong pattern match")
        XCTAssertEqual(DetectedCause.CauseConfidence.high.rawValue, "Clear pattern match")
        XCTAssertEqual(DetectedCause.CauseConfidence.moderate.rawValue, "Partial match")
        XCTAssertEqual(DetectedCause.CauseConfidence.low.rawValue, "Faint match")

        let probabilityWords = ["likely", "probable", "confidence", "certain", "chance"]
        for level in [DetectedCause.CauseConfidence.critical, .veryHigh, .high,
                      .moderateHigh, .moderate, .lowModerate, .low] {
            for word in probabilityWords {
                XCTAssertFalse(level.rawValue.lowercased().contains(word),
                               "\(level.rawValue) reads as a likelihood claim")
            }
        }
    }

    // MARK: - Illness Framing

    /// The biggest-deviation rules describe physiology; they never name,
    /// forecast or presume an illness (App Store 1.4.1).
    ///
    /// The thresholds were never evaluated against illness outcomes, so the
    /// titles name the pattern and the explanations list common causes with
    /// illness last. The copy linter forbids illness phrasings such as
    /// "likely acute illness" or "Possible Immune Response" in source; this
    /// pins what the two detectors actually emit.
    func testSevereAndMetricCausesDescribePhysiologyNotIllness() {
        let context = createContext(rmssd: 15.0, stressIndex: 300.0)
        let causes = SevereCauseDetector().detectCauses(in: context)
            + MetricBasedCauseDetector().detectCauses(in: context)
        let titles = causes.map(\.cause)

        XCTAssertTrue(titles.contains("Sharp HRV Drop"), "Got \(titles)")
        XCTAssertTrue(titles.contains("Very Low HRV with High Stress Index"), "Got \(titles)")

        let forbidden = [
            "possible illness", "immune", "likely acute illness", "coming on",
            "monitor", "stay home", "staying home", "cold/flu", "fighting something"
        ]
        for cause in causes {
            let text = (cause.cause + " " + cause.explanation).lowercased()
            for phrase in forbidden {
                XCTAssertFalse(text.contains(phrase), "\(cause.cause): contains '\(phrase)'")
            }
        }
    }

    /// HRV cannot tell anyone their blood sugar, and Guideline 1.4.1 names
    /// blood glucose among the measurements an app may not claim. The
    /// fluid-and-food cause says what tends to precede the pattern and names
    /// no condition.
    func testFluidAndFoodCauseNamesNoBloodSugarCondition() {
        let context = createContext(rmssd: 25.0, stressIndex: 200.0, lfHfRatio: 1.0)
        let causes = MetricBasedCauseDetector().detectCauses(in: context)
        let cause = causes.first { $0.cause == "Dehydration or Fasting" }
        XCTAssertNotNil(cause, "Got \(causes.map(\.cause))")
        for detected in causes {
            let text = detected.explanation.lowercased()
            XCTAssertFalse(text.contains("blood sugar"), detected.explanation)
            XCTAssertFalse(text.contains("glucose"), detected.explanation)
        }
    }

    /// A reading with no LF/HF measured is no evidence the ratio was low:
    /// the rule needs a measured ratio under 2.0, so it stays quiet.
    func testDehydrationNeedsAMeasuredLFHF() {
        let context = createContext(rmssd: 25.0, stressIndex: 210.0, lfHfRatio: nil)
        let causes = MetricBasedCauseDetector().detectCauses(in: context)
        XCTAssertFalse(causes.contains { $0.cause == "Dehydration or Fasting" }, "Got \(causes.map(\.cause))")
    }

    func testDehydrationStillFiresWithAMeasuredLowLFHF() {
        let context = createContext(rmssd: 25.0, stressIndex: 210.0, lfHfRatio: 1.2)
        let causes = MetricBasedCauseDetector().detectCauses(in: context)
        XCTAssertTrue(causes.contains { $0.cause == "Dehydration or Fasting" }, "Got \(causes.map(\.cause))")
    }

    /// No stress index measured: none of the illness or stress rules that
    /// read it fires, however low the RMSSD.
    func testAMissingStressIndexFiresNoStressRule() {
        let context = createContext(rmssd: 15.0, stressIndex: nil, lfHfRatio: 4.0)
        let causes = MetricBasedCauseDetector().detectCauses(in: context)
        let stressCauses = ["Very Low HRV with High Stress Index", "Low HRV with Elevated Stress Index", "Unidentified Stress", "Dehydration or Fasting"]
        XCTAssertFalse(causes.contains { stressCauses.contains($0.cause) }, "Got \(causes.map(\.cause))")
    }

    // MARK: - Integration Tests

    func testFullCauseDetectionPipeline() {
        let alcoholTag = ReadingTag(name: "Alcohol", colorHex: "#FF0000", isSystem: true)

        let context = createContext(
            rmssd: 20.0,
            stressIndex: 300.0,
            lfHfRatio: 3.5,
            dfaAlpha1: 1.2,
            tags: [alcoholTag],
            totalSleepMinutes: 300,
            sleepEfficiency: 75.0
        )

        let causes = detector.detectCauses(in: context, limit: 5)

        // Should detect multiple causes
        XCTAssertGreaterThan(causes.count, 0)

        // Alcohol should be high priority
        let alcoholCause = causes.first { $0.cause.lowercased().contains("alcohol") }
        XCTAssertNotNil(alcoholCause)
    }

    func testGoodReadingOnlyGetsPositiveCauses() {
        let context = createContext(
            rmssd: 65.0,
            stressIndex: 80.0,
            lfHfRatio: 1.2,
            dfaAlpha1: 0.85,
            isGoodReading: true,
            isExcellentReading: true,
            totalSleepMinutes: 480,
            sleepEfficiency: 92.0
        )

        let causes = detector.detectCauses(in: context)

        // All causes for good readings should be positive
        for cause in causes {
            XCTAssertTrue(
                cause.confidence == .goodSign ||
                    cause.confidence == .excellent ||
                    cause.confidence == .contributingFactor ||
                    cause.confidence == .high ||
                    cause.confidence == .moderateHigh ||
                    cause.confidence == .pattern,
                "Good reading should only have positive causes, got \(cause.confidence)"
            )
        }
    }

    // MARK: - A split night is one step of the decline walk

    /// An overnight from `start` lasting `hours`, with an analysed RMSSD.
    private func overnight(start: Date, hours: Double, rmssd: Double) -> HRVSession {
        let result = HRVAnalysisResult(
            windowStart: 0, windowEnd: 500,
            timeDomain: TimeDomainMetrics(
                meanRR: 1_000, sdnn: rmssd * 1.2, rmssd: rmssd, pnn50: 20,
                sdsd: rmssd * 0.9, meanHR: 58, sdHR: 5, triangularIndex: nil
            ),
            frequencyDomain: nil,
            nonlinear: NonlinearMetrics(
                sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5,
                approxEntropy: 1.3, dfaAlpha1: 0.9, dfaAlpha2: nil, dfaAlpha1R2: 0.95
            ),
            ansMetrics: nil, artifactPercentage: 2, cleanBeatCount: 500, analysisDate: start
        )
        return HRVSession(
            id: UUID(), startDate: start, endDate: start.addingTimeInterval(hours * 3_600),
            state: .complete, sessionType: .overnight, rrSeries: nil,
            analysisResult: result, artifactFlags: nil
        )
    }

    /// Before, the two recordings of last night were two steps of the walk,
    /// so two nights of falling HRV read as three consecutive days.
    func testASplitNightIsOneStepOfTheDeclineWalk() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_790_000_000))
        func evening(_ daysBack: Int) -> Date {
            calendar.date(byAdding: .hour, value: 22 - 24 * daysBack, to: today) ?? today
        }
        let lastNightLonger = overnight(start: evening(1), hours: 6, rmssd: 40)
        let lastNightShorter = overnight(start: evening(1).addingTimeInterval(6.5 * 3_600), hours: 2, rmssd: 30)
        let context = createContext(
            rmssd: 20, stressIndex: 250,
            session: overnight(start: evening(0), hours: 8, rmssd: 20),
            recentSessions: [lastNightShorter, lastNightLonger, overnight(start: evening(2), hours: 8, rmssd: 50)]
        )
        let causes = MetricBasedCauseDetector().detectCauses(in: context)
        XCTAssertFalse(causes.contains { $0.cause == "Sustained HRV Decline" }, "Two nights are not three days")
        let decline = try XCTUnwrap(causes.first { $0.explanation.contains("in a row") })
        XCTAssertTrue(decline.explanation.contains("2 days"), decline.explanation)
    }

    /// Three mornings falling 80 → 50 → 30 → 20 ms are a 75 % drop from the
    /// first: the daily drops (37.5 %, 40 %, 33 %) compound, and adding them
    /// gave 111 %, more than all of it.
    func testTheTotalDropIsTheChangeFromTheFirstMorning() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_790_000_000))
        func evening(_ daysBack: Int) -> Date {
            calendar.date(byAdding: .hour, value: 22 - 24 * daysBack, to: today) ?? today
        }
        let context = createContext(
            rmssd: 20, stressIndex: 250,
            session: overnight(start: evening(0), hours: 8, rmssd: 20),
            recentSessions: [
                overnight(start: evening(1), hours: 8, rmssd: 30),
                overnight(start: evening(2), hours: 8, rmssd: 50),
                overnight(start: evening(3), hours: 8, rmssd: 80)
            ]
        )
        let decline = try XCTUnwrap(MetricBasedCauseDetector().detectCauses(in: context).first { $0.explanation.contains("total drop") })
        XCTAssertTrue(decline.explanation.contains("(75% total drop)"), decline.explanation)
    }

    // MARK: - Sleep Shortfalls on a Good Reading

    /// The reported night: 5 h 25 m asleep at 96% efficiency on a good
    /// reading. "Excellent Sleep Quality" alone read as the night's story
    /// while the sleep section said sleep debt was building.
    func testAShortNightOnAGoodReadingKeepsItsShortfallBesideThePositives() {
        let context = createContext(rmssd: 60.0, isGoodReading: true, totalSleepMinutes: 325, sleepEfficiency: 96.0)
        let causes = CauseDetector().detectCauses(in: context, limit: 3).map(\.cause)
        XCTAssertTrue(causes.contains("Excellent Sleep Quality"), "\(causes)")
        XCTAssertTrue(causes.contains("Short Sleep"), "\(causes)")
        XCTAssertLessThanOrEqual(causes.count, 3)
    }

    func testTheShortfallKeepsItsPlaceWhenThePositivesFillTheLimit() {
        let context = createContext(rmssd: 60.0, isGoodReading: true, totalSleepMinutes: 325, sleepEfficiency: 96.0)
        XCTAssertEqual(CauseDetector().detectCauses(in: context, limit: 1).map(\.cause), ["Short Sleep"])
    }

    func testTheShortfallLeadsTheGoodReadingsCauses() {
        let context = createContext(rmssd: 60.0, isGoodReading: true, totalSleepMinutes: 325, sleepEfficiency: 96.0)
        XCTAssertEqual(CauseDetector().detectCauses(in: context).first?.cause, "Short Sleep")
    }

    func testADetectorWithoutTheSleepStrategyAddsNoShortfall() {
        let context = createContext(rmssd: 60.0, isGoodReading: true, totalSleepMinutes: 325, sleepEfficiency: 96.0)
        let causes = CauseDetector(strategies: [PositiveCauseDetector()]).detectCauses(in: context).map(\.cause)
        XCTAssertFalse(causes.contains("Short Sleep"), "\(causes)")
    }

    func testAFullNightOnAGoodReadingHasNoShortfall() {
        let context = createContext(rmssd: 60.0, isGoodReading: true, totalSleepMinutes: 480, sleepEfficiency: 92.0)
        let causes = CauseDetector().detectCauses(in: context).map(\.cause)
        XCTAssertFalse(causes.contains("Short Sleep"), "\(causes)")
        XCTAssertFalse(causes.contains("Broken Sleep"), "\(causes)")
    }

    func testBrokenSleepIsAShortfallOnTheSleepSectionsEightyPercentLine() {
        let broken = AnalysisSleepInput(totalSleepMinutes: 380, inBedMinutes: 500, deepSleepMinutes: 60,
                                        remSleepMinutes: 80, awakeMinutes: 120, sleepEfficiency: 76)
        XCTAssertEqual(SleepCauseDetector.goodReadingSleepLimits(broken).map(\.cause), ["Broken Sleep"])
        let fair = AnalysisSleepInput(totalSleepMinutes: 400, inBedMinutes: 500, deepSleepMinutes: 60,
                                      remSleepMinutes: 80, awakeMinutes: 100, sleepEfficiency: 80)
        XCTAssertTrue(SleepCauseDetector.goodReadingSleepLimits(fair).isEmpty)
    }
}
