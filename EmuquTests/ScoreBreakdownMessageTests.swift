@testable import Emuqu
import XCTest

/// `ScoreBreakdown.message` for the strong band (composite ≥ 75, the
/// "Good" and "Excellent" verdicts).
///
/// a real screenshot: HRV 71 (−19 % vs baseline), sleep 95,
/// vitals 96 → composite 81 and the headline "Everything is clicking — HRV,
/// sleep, and vitals are all dialed in. Go hard." directly above an
/// explanation titled "Below your baseline — Pay attention". The go-hard
/// wording now requires the HRV factor itself to be strong.
final class ScoreBreakdownMessageTests: XCTestCase {
    private typealias Factor = RecoveryScoreCalculator.ScoreFactor

    /// `z` is the night's reading against the baseline, as the HRV factor
    /// stores it; nil stores none.
    private func breakdown(hrv: Double, sleep: Double, vitals: Double, z: Double? = nil) -> RecoveryScoreCalculator.ScoreBreakdown {
        let factors = [
            Factor(label: "HRV", detail: "", score: hrv, weight: 0.6, impact: hrv >= 60 ? .positive : .negative, facts: hrvFacts(z: z)),
            Factor(label: "Sleep", detail: "", score: sleep, weight: 0.25, impact: .positive),
            Factor(label: "Vitals", detail: "", score: vitals, weight: 0.15, impact: .positive)
        ]
        let composite = hrv * 0.6 + sleep * 0.25 + vitals * 0.15
        return RecoveryScoreCalculator.ScoreBreakdown(compositeScore: composite, tier: 3, factors: factors, penalties: [])
    }

    /// Asked with a clear load, so only the HRV gate stands between this
    /// breakdown and the all-clear lines: the screenshot's numbers must get
    /// the "carrying the score" line, not "all in a good place".
    func testStrongCompositeWithWeakHRVDoesNotSayGoHard() {
        let b = breakdown(hrv: 71, sleep: 95, vitals: 96, z: -1)
        XCTAssertGreaterThanOrEqual(b.compositeScore, 80)
        let message = ScoreBreakdownCopy.message(for: b, advice: .init(level: .clear, reasons: []))
        XCTAssertFalse(message.contains("Go hard"), message)
        XCTAssertTrue(message.contains("carrying the score while HRV sits under its usual level"), message)
        XCTAssertFalse(message.contains("all in a good place"), message)
    }

    /// With HRV weighted light enough for an Excellent composite (≥ 90) and a
    /// clear load, everything but the HRV gate allows "Go hard"; HRV under its
    /// baseline score must still hold it back.
    func testExcellentCompositeCarriedPastWeakHRVDoesNotSayGoHard() {
        let factors = [
            Factor(label: "HRV", detail: "", score: 71, weight: 0.2, impact: .negative, facts: hrvFacts(z: -1)),
            Factor(label: "Sleep", detail: "", score: 99, weight: 0.5, impact: .positive),
            Factor(label: "Vitals", detail: "", score: 99, weight: 0.3, impact: .positive)
        ]
        let composite = 71 * 0.2 + 99 * 0.5 + 99 * 0.3
        let b = RecoveryScoreCalculator.ScoreBreakdown(compositeScore: composite, tier: 3, factors: factors, penalties: [])
        XCTAssertGreaterThanOrEqual(b.compositeScore, 90)
        let message = ScoreBreakdownCopy.message(for: b, advice: .init(level: .clear, reasons: []))
        XCTAssertFalse(message.contains("Go hard"), message)
        XCTAssertTrue(message.contains("carrying the score while HRV sits under its usual level"), message)
    }

    /// "Go hard" now also needs a clear training load, so this asks with one.
    func testExcellentCompositeWithStrongHRVStillSaysGoHard() {
        let b = breakdown(hrv: 92, sleep: 92, vitals: 95)
        XCTAssertGreaterThanOrEqual(b.compositeScore, 90)
        let message = ScoreBreakdownCopy.message(for: b, advice: .init(level: .clear, reasons: []))
        XCTAssertTrue(message.contains("Go hard"), message)
    }

    /// Without a load to read, the message cannot know the load is clear.
    func testExcellentCompositeWithoutALoadDoesNotSayGoHard() {
        let b = breakdown(hrv: 92, sleep: 92, vitals: 95)
        XCTAssertFalse(b.message.contains("Go hard"), b.message)
        XCTAssertTrue(b.message.contains("Normal training is fine"), b.message)
    }

    func testExcellentCompositeUnderAHeldLoadSaysNormalTraining() {
        let message = ScoreBreakdownCopy.message(for: breakdown(hrv: 92, sleep: 92, vitals: 95), advice: .init(level: .holdPush, reasons: []))
        XCTAssertFalse(message.contains("Go hard"), message)
        XCTAssertTrue(message.contains("Normal training is fine"), message)
    }

    /// A sharp load increase outranks every strong-band line, the
    /// "carrying the score" one included.
    func testStrongCompositeUnderAHighLoadSuggestsAnEasierSession() {
        for b in [breakdown(hrv: 92, sleep: 92, vitals: 95), breakdown(hrv: 71, sleep: 95, vitals: 96, z: -1)] {
            let message = ScoreBreakdownCopy.message(for: b, advice: .init(level: .easier, reasons: []))
            XCTAssertTrue(message.contains("an easier session helps your body absorb the work"), message)
        }
    }

    /// 89 is "Good — normal training is fine"; the message must not say more.
    func testGoodCompositeDoesNotSayGoHard() {
        let b = breakdown(hrv: 88, sleep: 90, vitals: 92)
        XCTAssertLessThan(b.compositeScore, 90)
        XCTAssertFalse(b.message.contains("Go hard"), b.message)
    }

    func testStrongCompositeWithAFactorUnderSixtyNamesIt() {
        let b = breakdown(hrv: 95, sleep: 55, vitals: 95)
        XCTAssertGreaterThanOrEqual(b.compositeScore, 80)
        XCTAssertTrue(b.message.contains("sleep is holding you back"), b.message)
    }

    // MARK: - SpO₂ flag

    /// The SpO₂ wording follows the stored flag, so a penalty line written in
    /// another language still gets it.
    func testSpO2MessageFollowsTheFlagNotThePenaltyText() {
        let factors = [Factor(label: "HRV", detail: "", score: 80, weight: 1, impact: .positive)]
        let b = RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: 70, tier: 1, factors: factors,
            penalties: ["Niedriger Blutsauerstoff (−10)"], spo2PenaltyApplied: true
        )
        XCTAssertTrue(b.message.contains("SpO₂ reading below 95%"), b.message)
    }

    /// A record scored before the flag existed wrote its lines in English;
    /// the flag is read from them.
    func testLegacyEnglishPenaltyDecodesWithTheFlagSet() throws {
        let legacy = Data("""
        {"compositeScore": 60, "tier": 1, "factors": [], "penalties": ["Low blood oxygen (−10)"]}
        """.utf8)
        let decoded = try JSONDecoder().decode(RecoveryScoreCalculator.ScoreBreakdown.self, from: legacy)
        XCTAssertTrue(decoded.spo2PenaltyApplied)
    }

    func testFlagSurvivesAnEncodeDecodeRoundTrip() throws {
        let b = RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: 60, tier: 1, factors: [], penalties: ["x"], spo2PenaltyApplied: true
        )
        let back = try JSONDecoder().decode(
            RecoveryScoreCalculator.ScoreBreakdown.self, from: JSONEncoder().encode(b)
        )
        XCTAssertTrue(back.spo2PenaltyApplied)
        XCTAssertFalse(RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: 60, tier: 1, factors: [], penalties: ["No sleep data (−10)"]
        ).spo2PenaltyApplied)
    }

    /// A weak HRV factor keeps its capitals mid-sentence.
    func testWeakHRVIsNotLowercased() {
        let factors = [Factor(label: "HRV", detail: "", score: 40, weight: 1, impact: .negative)]
        let b = RecoveryScoreCalculator.ScoreBreakdown(
            compositeScore: 30, tier: 1, factors: factors,
            penalties: ["No sleep data (−10)"], spo2PenaltyApplied: false
        )
        XCTAssertTrue(b.message.contains("weak HRV"), b.message)
    }
}

// MARK: - HRV against the baseline

/// The breakdown says HRV is under its usual level only when the night's
/// reading is below the baseline on the score's bands, as every other
/// surface says it, never because resting HR or another adjustment pulled
/// the HRV factor under the at-baseline score.
extension ScoreBreakdownMessageTests {
    private func hrvFacts(z: Double?) -> ScoreFactorFacts? {
        z.map { ScoreFactorFacts(hrv: .init(rmssd: 40, z: $0, baseScore: Int(RecoveryScoreCalculator.zToRecoveryScore($0).rounded()), adjustments: [])) }
    }

    func testAReadingAtTheBaselineIsNotCalledUnderItsUsualLevel() {
        let b = breakdown(hrv: 71, sleep: 95, vitals: 96, z: 0)
        XCTAssertEqual(ScoreBreakdownCopy.hrvBand(of: b), .within)
        let message = ScoreBreakdownCopy.message(for: b, advice: .init(level: .clear, reasons: []))
        XCTAssertFalse(message.contains("under its usual level"), message)
        XCTAssertTrue(message.contains("all in a good place"), message)
    }

    /// Without a z there is no reading against a baseline to name: no
    /// "under its usual level", and no "Go hard" either while the factor is
    /// under the at-baseline score.
    func testAFactorWithNoReadingAgainstTheBaselineMakesNoClaim() {
        let factors = [
            Factor(label: "HRV", detail: "", score: 71, weight: 0.2, impact: .positive),
            Factor(label: "Sleep", detail: "", score: 99, weight: 0.5, impact: .positive),
            Factor(label: "Vitals", detail: "", score: 99, weight: 0.3, impact: .positive)
        ]
        let b = RecoveryScoreCalculator.ScoreBreakdown(compositeScore: 71 * 0.2 + 99 * 0.8, tier: 3, factors: factors, penalties: [])
        XCTAssertNil(ScoreBreakdownCopy.hrvBand(of: b))
        let message = ScoreBreakdownCopy.message(for: b, advice: .init(level: .clear, reasons: []))
        XCTAssertFalse(message.contains("under its usual level"), message)
        XCTAssertFalse(message.contains("Go hard"), message)
        XCTAssertFalse(ScoreBreakdownCopy.allowsGoHard(b))
    }

    /// The PDF's top tier reads HRV the way the message does.
    func testThePDFsGoHardFollowsTheReadingsBand() {
        let atBaseline = [
            Factor(label: "HRV", detail: "", score: 71, weight: 0.2, impact: .positive, facts: hrvFacts(z: 0)),
            Factor(label: "Sleep", detail: "", score: 99, weight: 0.8, impact: .positive)
        ]
        let below = [
            Factor(label: "HRV", detail: "", score: 71, weight: 0.2, impact: .positive, facts: hrvFacts(z: -1)),
            Factor(label: "Sleep", detail: "", score: 99, weight: 0.8, impact: .positive)
        ]
        let composite = 71 * 0.2 + 99 * 0.8
        let kept = RecoveryScoreCalculator.ScoreBreakdown(compositeScore: composite, tier: 2, factors: atBaseline, penalties: [])
        let held = RecoveryScoreCalculator.ScoreBreakdown(compositeScore: composite, tier: 2, factors: below, penalties: [])
        XCTAssertTrue(ScoreBreakdownCopy.allowsGoHard(kept))
        XCTAssertTrue(ScoreBreakdownCopy.message(for: kept, advice: .init(level: .clear, reasons: [])).contains("Go hard"))
        XCTAssertFalse(ScoreBreakdownCopy.allowsGoHard(held))
        XCTAssertFalse(ScoreBreakdownCopy.message(for: held, advice: .init(level: .clear, reasons: [])).contains("Go hard"))
    }
}
