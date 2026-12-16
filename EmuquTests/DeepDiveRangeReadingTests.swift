@testable import Emuqu
import XCTest

/// A Deep Dive row that quotes a range reads the night's value against that
/// range, and the RMSSD row names the window at its own length.
@MainActor
final class DeepDiveRangeReadingTests: XCTestCase {
    private let bundle = LanguageManager.appBundle

    func testDFAAlpha2IsReadAgainstTheHealthyRangeTheRowQuotes() {
        XCTAssertEqual(interpretDFAAlpha2(0.756, bundle: bundle), "Below 0.85 — below the healthy range")
        XCTAssertEqual(interpretDFAAlpha2(0.85, bundle: bundle), "0.85–1.15 — within the healthy range")
        XCTAssertEqual(interpretDFAAlpha2(1.15, bundle: bundle), "0.85–1.15 — within the healthy range")
        XCTAssertEqual(interpretDFAAlpha2(1.2, bundle: bundle), "Above 1.15 — above the healthy range")
    }

    func testApproximateEntropyIsReadAgainstTheHealthyValueTheRowQuotes() {
        XCTAssertEqual(interpretApproxEntropy(0.81, bundle: bundle), "Above 0.8 — within the typical healthy range")
        XCTAssertEqual(interpretApproxEntropy(0.8, bundle: bundle), "0.8 or below — below the typical healthy range")
        XCTAssertEqual(interpretApproxEntropy(0, bundle: bundle), "0.8 or below — below the typical healthy range")
    }

    func testSD1SD2RatioFlagsBothEndsOfTheSleepRange() {
        XCTAssertEqual(interpretSD1SD2Ratio(0.29, bundle: bundle), "Below 0.3 — lower than typical during sleep")
        XCTAssertEqual(interpretSD1SD2Ratio(0.3, bundle: bundle), "0.3–0.6 — typical during sleep")
        XCTAssertEqual(interpretSD1SD2Ratio(0.6, bundle: bundle), "0.3–0.6 — typical during sleep")
        XCTAssertEqual(interpretSD1SD2Ratio(0.61, bundle: bundle), "Above 0.6 — higher than typical during sleep")
    }

    func testLightSleepShareIsReadAgainstTheTypicalShareTheRowQuotes() {
        XCTAssertEqual(interpretLightSleep(percent: 49.9, bundle: bundle), "Below 50% — less light sleep than typical")
        XCTAssertEqual(interpretLightSleep(percent: 50, bundle: bundle), "50–60% — the typical share of light sleep")
        XCTAssertEqual(interpretLightSleep(percent: 60, bundle: bundle), "50–60% — the typical share of light sleep")
        XCTAssertEqual(interpretLightSleep(percent: 61, bundle: bundle), "Above 60% — more light sleep than typical")
    }

    func testTheWindowLengthIsItsFirstBeatToItsLast() {
        var result = SnapshotFixtures.analysisResult()
        result.windowStartMs = 3_600_000
        result.windowEndMs = 3_600_000 + 417_400
        XCTAssertEqual(analysisWindowSeconds(result), 417)
    }

    func testAWindowWithoutBothEndsOrOutOfOrderHasNoLength() {
        var result = SnapshotFixtures.analysisResult()
        result.windowStartMs = nil
        result.windowEndMs = 1_000
        XCTAssertNil(analysisWindowSeconds(result))
        result.windowStartMs = 2_000
        XCTAssertNil(analysisWindowSeconds(result))
        result.windowEndMs = 2_000
        XCTAssertNil(analysisWindowSeconds(result))
    }
}
