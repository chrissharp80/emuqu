@testable import Emuqu
import XCTest

// MARK: - HallucinationFeedbackTests
//
// Covers the cross-turn corrections buffer added to
// MetricsVerifier in response to a real-user log showing the AI
// fabricating HR (72 vs actual 91, then 71 vs actual 88) on
// consecutive turns. The TTS-side guard substituted the right
// number, but the model kept fabricating because nothing fed the
// correction back.
//
// `recordCorrections` accumulates discrepancies; `pendingCorrectionsBlock`
// renders them as a single short reminder for the next turn's system
// prompt, and `acknowledgeDeliveredCorrections` retires them once a reply
// comes back, so subsequent turns aren't perpetually scolded.

final class HallucinationFeedbackTests: XCTestCase {

    override func setUp() {
        super.setUp()
        MetricsVerifier.clearCorrections()
    }

    override func tearDown() {
        MetricsVerifier.clearCorrections()
        super.tearDown()
    }

    /// No corrections recorded → nil block (no system prompt clutter
    /// when the model behaved).
    func testEmptyBufferReturnsNil() {
        XCTAssertNil(MetricsVerifier.pendingCorrectionsBlock(for: .anthropic),
            "no recorded corrections should produce no block")
    }

    /// Recording one discrepancy yields a block containing the rule, the
    /// metric and both numbers; the reply to that prompt retires it.
    func testRecordOneCorrectionThenAReplyRetiresIt() {
        let d = MetricsVerifier.Discrepancy(
            metric: "HR",
            claimed: "72",
            actual: "91",
            absoluteDelta: 19,
            range: wholeRange("72")
        )
        MetricsVerifier.recordCorrections([d])

        let block = MetricsVerifier.pendingCorrectionsBlock(for: .anthropic)
        XCTAssertNotNil(block)
        XCTAssertTrue(block?.contains("DO NOT FABRICATE") ?? false,
            "block should lead with the don't-fabricate rule")
        XCTAssertTrue(block?.contains("HR=72") ?? false,
            "block should include claimed value")
        XCTAssertTrue(block?.contains("actual was 91") ?? false,
            "block should include actual value")

        XCTAssertNotNil(MetricsVerifier.pendingCorrectionsBlock(for: .anthropic), "a re-composed prompt carries the same reminder")
        MetricsVerifier.acknowledgeDeliveredCorrections()
        XCTAssertNil(MetricsVerifier.pendingCorrectionsBlock(for: .anthropic),
            "the reply to the prompt that carried it retires the correction")
    }

    /// Clearing the conversation drops every correction, pending or already
    /// put in a prompt: the next conversation's first prompt must not tell
    /// the model about a number it said in the one the user cleared. Driven
    /// through the assistant's own Clear, on stores in a temporary directory.
    @MainActor
    func testClearingDropsPendingAndDeliveredCorrections() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HallucinationFeedbackTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let viewModel = AssistantViewModel(
            services: ChatServices(.current),
            store: ConversationStore(fileURL: dir.appendingPathComponent("conversation.json")),
            factsStore: UserFactsStore(fileURL: dir.appendingPathComponent("user_facts.json"))
        )
        let delivered = MetricsVerifier.Discrepancy(
            metric: "TSB", claimed: "-29", actual: "-15", absoluteDelta: 14, range: wholeRange("x")
        )
        MetricsVerifier.recordCorrections([delivered])
        XCTAssertNotNil(MetricsVerifier.pendingCorrectionsBlock(for: .anthropic), "Sanity: the correction is delivered")
        let pending = MetricsVerifier.Discrepancy(
            metric: "HR", claimed: "72", actual: "91", absoluteDelta: 19, range: wholeRange("x")
        )
        MetricsVerifier.recordCorrections([pending])

        viewModel.clearConversation()

        XCTAssertNil(viewModel.errorMessage, "the conversation was not cleared")
        XCTAssertNil(MetricsVerifier.pendingCorrectionsBlock(for: .anthropic))
    }

    /// Recording several discrepancies in one batch produces one
    /// block with all of them.
    func testRecordMultipleInOneBatch() {
        let hrD = MetricsVerifier.Discrepancy(
            metric: "HR", claimed: "72", actual: "91",
            absoluteDelta: 19, range: wholeRange("x")
        )
        let paceD = MetricsVerifier.Discrepancy(
            metric: "pace", claimed: "8:30", actual: "9:15",
            absoluteDelta: 45, range: wholeRange("x")
        )
        MetricsVerifier.recordCorrections([hrD, paceD])

        let block = MetricsVerifier.pendingCorrectionsBlock(for: .anthropic)
        XCTAssertNotNil(block)
        XCTAssertTrue(block?.contains("HR=72") ?? false)
        XCTAssertTrue(block?.contains("pace=8:30") ?? false)
        XCTAssertTrue(block?.contains("actual was 91") ?? false)
        XCTAssertTrue(block?.contains("actual was 9:15") ?? false)
    }

    /// Buffer caps at 4 entries — a model fabricating 6 numbers in
    /// one turn doesn't grow the reminder unboundedly. Most-recent
    /// entries win (suffix(4)).
    func testBufferCapsAtFour() {
        for i in 0..<6 {
            let d = MetricsVerifier.Discrepancy(
                metric: "metric\(i)",
                claimed: "claimed\(i)",
                actual: "actual\(i)",
                absoluteDelta: Double(i),
                range: wholeRange("x")
            )
            MetricsVerifier.recordCorrections([d])
        }
        let block = MetricsVerifier.pendingCorrectionsBlock(for: .anthropic)
        XCTAssertNotNil(block)
        // The 4 most-recent entries (indices 2, 3, 4, 5) should be
        // present; 0 and 1 dropped.
        XCTAssertFalse(block?.contains("metric0") ?? true,
            "earliest entries should be dropped when cap is exceeded")
        XCTAssertFalse(block?.contains("metric1") ?? true)
        XCTAssertTrue(block?.contains("metric2") ?? false)
        XCTAssertTrue(block?.contains("metric5") ?? false)
    }

    /// Recording across multiple turns accumulates until a prompt carries
    /// them: every guard fire before then adds more entries.
    func testRecordingAcrossCallsAccumulates() {
        let d1 = MetricsVerifier.Discrepancy(
            metric: "HR", claimed: "70", actual: "85",
            absoluteDelta: 15, range: wholeRange("x")
        )
        MetricsVerifier.recordCorrections([d1])

        let d2 = MetricsVerifier.Discrepancy(
            metric: "pace", claimed: "8:00", actual: "9:30",
            absoluteDelta: 90, range: wholeRange("x")
        )
        MetricsVerifier.recordCorrections([d2])

        let block = MetricsVerifier.pendingCorrectionsBlock(for: .anthropic)
        XCTAssertTrue(block?.contains("HR=70") ?? false,
            "first batch survives until a prompt carries it")
        XCTAssertTrue(block?.contains("pace=8:00") ?? false,
            "second batch accumulates with first")
    }
}

// MARK: - Which numbers count as a claim about now

/// `verify` only corrects a number the text says is the current value. The
/// voice pipeline replaces each discrepancy's range before TTS, so a target,
/// another metric or a threshold rewritten to the live value would make the
/// coach say something false.
final class LiveClaimVerificationTests: XCTestCase {
    func testCurrentHeartRateClaimIsCorrectedWithoutItsLabel() {
        let text = "Your HR is 150 bpm, nice and steady."
        let found = MetricsVerifier.verify(text, against: context(hr: 162))
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first.map { String(text[$0.range]) }, "150 bpm", "Only the value and unit are replaced")
        XCTAssertEqual(found.first?.actual, "162 bpm")
    }

    func testTargetsOtherMetricsAndThresholdsAreNotClaims() {
        let notClaims = [
            "Keep it under 150 bpm for this block.",
            "Your resting HR was 52 bpm this morning.",
            "Hold your HR around 150 bpm or lower.",
            "Ease off if α1 drops below 0.75.",
            "Aim for 220 W on the climbs."
        ]
        let snapshot = context(hr: 162, alpha1: 1.1, watts: 260)
        for text in notClaims {
            XCTAssertTrue(MetricsVerifier.verify(text, against: snapshot).isEmpty, "Rewrote a non-claim: \(text)")
        }
    }

    /// A difference, a range or a spoken number is not read as the value
    /// now, except where it is one.
    func testDifferencesAndRangesAreNotClaims() {
        let notClaims = [
            "Your HR is 12 bpm higher than on the first rep.",
            "Your HR is 15 beats faster than last lap.",
            "Your HR is 140 to 150 bpm on this climb.",
            "Your power is 20 W down on the first rep.",
            "Your power is 30 watts lower now.",
            "Tomorrow your HR will be 140 on the easy run."
        ]
        let snapshot = context(hr: 162, alpha1: 1.1, watts: 260)
        for text in notClaims {
            XCTAssertTrue(MetricsVerifier.verify(text, against: snapshot).isEmpty, "Rewrote a non-claim: \(text)")
        }
    }

    /// Sleep, rest and a value another device showed are not the live
    /// workout's reading.
    func testAnotherStatesHeartRateIsNotTheLiveValue() {
        let notLive = [
            "Overnight, your HR is 52 bpm.",
            "At rest your HR is 55 bpm.",
            "You said your HR is 140 bpm.",
            "Your watch shows your HR is 150 bpm."
        ]
        let snapshot = context(hr: 162, alpha1: 1.1, watts: 260)
        for text in notLive {
            XCTAssertTrue(MetricsVerifier.verify(text, against: snapshot).isEmpty, "Rewrote another state: \(text)")
        }
    }

    func testCurrentClaimsAreStillCheckedAroundTheNewRules() {
        let snapshot = context(hr: 162, alpha1: 1.1, watts: 260)
        let claims = [
            "Your HR is 145 bpm up this hill.",
            "Your HR is 145 bpm, up from 140.",
            "Your heart rate is one forty-five right now.",
            "Your power is two twenty watts."
        ]
        for text in claims {
            XCTAssertEqual(MetricsVerifier.verify(text, against: snapshot).count, 1, "Missed a claim: \(text)")
        }
    }

    func testCurrentAlphaAndPowerClaimsAreStillChecked() {
        let snapshot = context(hr: nil, alpha1: 1.1, watts: 260)
        XCTAssertEqual(MetricsVerifier.verify("Your α1 is 0.62 right now.", against: snapshot).first?.metric, "alpha1")
        XCTAssertEqual(MetricsVerifier.verify("Your power is 180 W.", against: snapshot).first?.metric, "power_watts")
    }

    private func context(hr: Int?, alpha1: Double? = nil, watts: Int? = nil) -> WorkoutAIContext {
    WorkoutAIContext(
        sport: .run,
        nowAt: Date(),
        sessionStart: Date().addingTimeInterval(-600),
        elapsedSeconds: 600,
        heartRate: hr,
        peakHR: hr ?? 0,
        userMaxHR: 190,
        hrDriftPercent: nil,
        alpha1: alpha1,
        band: .unknown,
        alpha1FitQuality: nil,
        alpha1Status: .warmup(fractionReady: 0),
        distanceMeters: 2000,
        currentPaceSecPerKm: nil,
        currentSpeedMS: nil,
        cadenceStepsPerMin: nil,
        powerWatts: watts,
        footPodActive: false,
        currentMETs: nil,
        recentSplitPaces: [],
        currentLatitude: nil,
        currentLongitude: nil,
        currentAltitudeMeters: nil,
        currentHeadingDegrees: nil,
        gpsAccuracyMeters: nil,
        elevationGainMeters: 0,
        currentGradePercent: nil,
        upcomingClimb: nil,
        routeTopology: nil,
        weather: nil,
        strapConnected: false,
        strapSilentSec: nil,
        wristHeartRateLive: false,
        currentRoadName: nil,
        currentLocality: nil,
        currentAdministrativeArea: nil,
        currentCountryCode: nil,
        currentCompactAddress: nil,
        currentNearestCrossStreet: nil,
        currentNearestIntersection: nil,
        sessionAverageHR: nil,
        reverseSplitDeltaSecPerKm: nil,
        liveHRDriftPercent: nil,
        recentHRSlopeBpm: nil,
        aerobicDecouplingPercent: nil,
        cadenceDriftSpm: nil,
        gradeAdjustedPaceSecPerKm: nil,
        recentSplitGradeAdjustedPaces: [],
        projectedMinutesUntilFade: nil,
        historicalSportAvgPaceSecPerKm: nil,
        historicalSportAvgHR: nil,
        historicalSportAvgAlpha1: nil,
        historicalSportSampleCount: 0,
        todayRecoveryScore: nil,
        todayTrainingReadiness: nil,
        todayATL: nil,
        todayCTL: nil,
        todayTSB: nil,
        projectedDaysUntilFresh: nil,
        projectedTSBTomorrowSteadyState: nil,
        recoveryHoursNeeded: nil,
        zone1Sec: 0,
        zone2Sec: 0,
        zone3Sec: 0,
        zone4Sec: 0,
        zone5Sec: 0,
        dominantZone: nil,
        predictedRaceTime5KSec: nil,
        predictedRaceTime10KSec: nil,
        predictedRaceTimeHalfSec: nil,
        predictedRaceTimeMarathonSec: nil,
        userUnits: .metric,
        targetZone: nil,
        activeThresholds: [],
        thresholdBreachSec: [:]
    )
    }
}

// MARK: - Last night's sleep

/// Flo once said "You slept for 7 hours and 5 minutes, achieving a sleep
/// efficiency of 95%" while the dashboard showed 6h 55m at 93%, and nothing
/// corrected it: the verifier had no sleep checks. These pin the checks
/// and the sentences they must leave alone.
final class SleepClaimVerificationTests: XCTestCase {
    private let nightMinutes = 415   // 6h 55m
    private let efficiency = 93.2

    func testWrongDurationAndEfficiencyAreCorrected() {
        let text = "You slept for 7 hours and 5 minutes, achieving a sleep efficiency of 95%."
        let found = MetricsVerifier.sleepDiscrepancies(in: text, nightMinutes: nightMinutes, efficiency: efficiency)
        XCTAssertEqual(Set(found.map(\.metric)), ["sleep_duration", "sleep_efficiency"])
        XCTAssertEqual(
            MetricsVerifier.correctedText(from: text, applying: found),
            "You slept for 6 hours and 55 minutes, achieving a sleep efficiency of 93%."
        )
    }

    func testShortFormsAreCorrectedInTheirOwnFormat() {
        let text = "Sleep: 7h 20m, 88% efficiency."
        let found = MetricsVerifier.sleepDiscrepancies(in: text, nightMinutes: nightMinutes, efficiency: efficiency)
        XCTAssertEqual(MetricsVerifier.correctedText(from: text, applying: found), "Sleep: 6h 55m, 93% efficiency.")
    }

    func testRightOrRoundedValuesAreLeftAlone() {
        let fine = [
            "You slept 6h 55m at 93% efficiency.",
            "You slept about 7 hours last night.",
            "You got 6.9 hours of sleep with a sleep efficiency of 93%."
        ]
        for text in fine {
            let found = MetricsVerifier.sleepDiscrepancies(in: text, nightMinutes: nightMinutes, efficiency: efficiency)
            XCTAssertTrue(found.isEmpty, "Rewrote a correct claim: \(text)")
        }
    }

    func testNormsOtherNightsAndAveragesAreNotClaims() {
        let notClaims = [
            "Most adults need 7 to 9 hours of sleep.",
            "Aim for 8 hours of sleep before race day.",
            "On September 3 you slept 5 hours and 10 minutes.",
            "Over the past 3 nights you slept 6 hours on average.",
            "Two nights ago you slept 8 hours.",
            "Your running efficiency was 80% on the hills."
        ]
        for text in notClaims {
            let found = MetricsVerifier.sleepDiscrepancies(in: text, nightMinutes: nightMinutes, efficiency: efficiency)
            XCTAssertTrue(found.isEmpty, "Rewrote a non-claim: \(text)")
        }
    }

    /// Voice replies spell numbers out; the verifier normalises them first.
    func testSpelledOutDurationIsCheckedAfterNormalising() {
        let text = MetricsVerifier.normalizeSpelledNumbers("You slept seven hours and five minutes.")
        let found = MetricsVerifier.sleepDiscrepancies(in: text, nightMinutes: nightMinutes, efficiency: nil)
        XCTAssertEqual(found.first?.actual, "6 hours and 55 minutes")
    }

    /// Advice or another night in a later clause is about another number:
    /// the claim before it is still checked.
    func testAMarkerInALaterClauseDoesNotExemptTheClaim() {
        let texts = [
            "You slept 5 hours and 10 minutes, so I recommend 8 hours tonight.",
            "Last night you slept 5 hours and 10 minutes, compared with 7 hours on Monday."
        ]
        for text in texts {
            let found = MetricsVerifier.sleepDiscrepancies(in: text, nightMinutes: nightMinutes, efficiency: efficiency)
            XCTAssertEqual(found.first?.actual, "6 hours and 55 minutes", text)
        }
    }

    /// Last night is the night these checks read.
    func testLastNightClaimsAreChecked() {
        let text = "Last night you slept 5 hours and 10 minutes."
        let found = MetricsVerifier.sleepDiscrepancies(in: text, nightMinutes: nightMinutes, efficiency: efficiency)
        XCTAssertEqual(found.first?.actual, "6 hours and 55 minutes")
    }

    /// Plans, negations, differences, ranges and norms about sleep.
    func testPlansNegationsDifferencesAndNormsAreNotClaims() {
        let notClaims = [
            "Tonight you'll want 8 hours of sleep.",
            "Try to get 8 hours of sleep before the race.",
            "You didn't get 8 hours of sleep.",
            "You did not get 8 hours of sleep.",
            "You slept 1 hour longer.",
            "You slept 7 to 8 hours, which is solid.",
            "An 85% sleep efficiency is the usual cut-off."
        ]
        for text in notClaims {
            let found = MetricsVerifier.sleepDiscrepancies(in: text, nightMinutes: nightMinutes, efficiency: efficiency)
            XCTAssertTrue(found.isEmpty, "Rewrote a non-claim: \(text)")
        }
    }

    func testUnmeasuredEfficiencyIsNotChecked() {
        let text = "Your sleep efficiency was 70%."
        XCTAssertTrue(MetricsVerifier.sleepDiscrepancies(in: text, nightMinutes: nightMinutes, efficiency: nil).isEmpty)
    }

    func testDurationText() {
        XCTAssertEqual(MetricsVerifier.sleepDurationText(415, longForm: true), "6 hours and 55 minutes")
        XCTAssertEqual(MetricsVerifier.sleepDurationText(61, longForm: true), "1 hour and 1 minute")
        XCTAssertEqual(MetricsVerifier.sleepDurationText(420, longForm: true), "7 hours")
        XCTAssertEqual(MetricsVerifier.sleepDurationText(420, longForm: false), "7h")
        XCTAssertEqual(MetricsVerifier.sleepDurationText(415, longForm: false), "6h 55m")
    }
}

// MARK: - Training load and RMSSD

/// Coaching explains ranges ("TSB -10 to -30 is productive", "ACWR
/// 0.8-1.3"), log-scaled HRV and differences; none of them is today's value.
final class TrainingLoadClaimTests: XCTestCase {
    private func load(_ text: String) -> [MetricsVerifier.Discrepancy] {
        MetricsVerifier.trainingLoadClaims(in: text, tsb: 5, atl: 40, ctl: 42, acwr: 0.95)
    }

    func testRangesAndDifferencesAreNotClaims() {
        let notClaims = [
            "A TSB -10 to -30 means productive training.",
            "TSB -10–-30 is where fitness is built.",
            "An ACWR of 0.8-1.3 is the sweet spot.",
            "ACWR 0.8 to 1.3 keeps injury risk low.",
            "Your CTL is 5 points up on last month.",
            "Your ATL is 10 points higher than your CTL.",
            "Tomorrow your TSB will be 12."
        ]
        for text in notClaims {
            XCTAssertTrue(load(text).isEmpty, "Rewrote a non-claim: \(text)")
        }
    }

    func testWrongValuesAreCorrectedInEverySignForm() {
        let claims = [
            ("TSB is −17.2 today.", "TSB"),
            ("TSB minus 12 right now.", "TSB"),
            ("TSB is -8.8.", "TSB"),
            ("CTL 60.", "CTL"),
            ("ACWR is 1.6.", "ACWR")
        ]
        for (text, metric) in claims {
            XCTAssertEqual(load(text).map(\.metric), [metric], "Missed a claim: \(text)")
        }
        XCTAssertTrue(load("TSB is +5.0.").isEmpty && load("TSB is 5.").isEmpty)
    }

    func testLogRMSSDIsAnotherScale() {
        XCTAssertTrue(MetricsVerifier.rmssdClaims(in: "Your ln RMSSD is 3.9 today.", rmssd: 48).isEmpty)
        XCTAssertTrue(MetricsVerifier.rmssdClaims(in: "RMSSD 40-60 ms is common at your age.", rmssd: 48).isEmpty)
        XCTAssertEqual(MetricsVerifier.rmssdClaims(in: "Last night: RMSSD 30 ms.", rmssd: 48).first?.actual, "48 ms")
    }

    func testSpokenMinusAndSpacedHundredsAreNormalised() {
        XCTAssertEqual(MetricsVerifier.normalizeSpelledNumbers("TSB minus twelve"), "TSB -12")
        XCTAssertEqual(MetricsVerifier.normalizeSpelledNumbers("one forty-five bpm"), "145 bpm")
        XCTAssertEqual(MetricsVerifier.normalizeSpelledNumbers("one-sixty"), "160")
    }
}

/// Full range of a string literal.
///
/// These call sites read `"x".range(of: "x")!` — a string searched for itself,
/// which cannot fail. But a force-unwrap in a test target traps, and a trap
/// takes the whole test process down rather than failing one case, so the
/// provably-safe version is still the wrong shape here.
private func wholeRange(_ s: String) -> Range<String.Index> {
    s.startIndex ..< s.endIndex
}
