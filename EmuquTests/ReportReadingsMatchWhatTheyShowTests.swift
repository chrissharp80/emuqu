@testable import Emuqu
import XCTest

/// Each report number reads in the band its printed form reads in, says
/// where it came from and in which unit, and is labelled only as far as the
/// session supports. Cases are the reported night of Dec 21–22 and the walk
/// that followed it.
@MainActor
final class ReportReadingsMatchWhatTheyShowTests: XCTestCase {
    private let bundle = LanguageManager.appBundle

    // MARK: - A printed value reads in its own band

    /// α2 0.8497 printed to three places is "0.850", inside the healthy range
    /// the row then said it was below.
    func testAValueOnABandEdgeGetsTheDigitThatKeepsItsBand() {
        let band = { (value: Double) in interpretDFAAlpha2(value, bundle: self.bundle) }
        XCTAssertEqual(reportPrinted(0.8497, fractionDigits: 3), 0.85)
        XCTAssertEqual(reportFractionDigits(0.8497, from: 3, keeping: band), 4)
        XCTAssertEqual(reportFractionDigits(0.851, from: 3, keeping: band), 3)
        XCTAssertEqual(reportFractionDigits(0.85, from: 3, keeping: band), 3)
    }

    func testEveryPrintedAlpha2ReadsInItsOwnBand() {
        for value in stride(from: 0.80, through: 1.20, by: 0.00013) {
            let digits = reportFractionDigits(value, from: 3, keeping: { interpretDFAAlpha2($0, bundle: self.bundle) })
            XCTAssertEqual(
                interpretDFAAlpha2(reportPrinted(value, fractionDigits: digits), bundle: bundle),
                interpretDFAAlpha2(value, bundle: bundle), "\(value)"
            )
        }
    }

    func testASignedValueKeepsItsBandAndSign() {
        XCTAssertTrue(reportSignedNumber(-23.2, fractionDigits: 0, keeping: { $0 < -23 ? "deep" : "not" }).hasPrefix("-23"))
        XCTAssertEqual(reportSignedNumber(4, fractionDigits: 0, keeping: { _ in "" }), String(format: "%+.0f", locale: LanguageManager.appLocale, 4.0))
    }

    // MARK: - Temperature in the user's unit

    /// +0.144 °C is +0.26 °F: one decimal, as the app shows it, on both pages.
    func testTheDeviationPrintsToOneDecimalInTheUsersUnit() {
        XCTAssertEqual(wristTemperatureLabel(0.144, unit: .fahrenheit), String(format: "%+.1f°F", locale: LanguageManager.appLocale, 0.2592))
        XCTAssertEqual(wristTemperatureLabel(0.144, unit: .celsius), String(format: "%+.1f°C", locale: LanguageManager.appLocale, 0.144))
    }

    /// 0.301 °C is mildly elevated; one or two decimals print +0.3, the
    /// typical edge, so the label carries three.
    func testADeviationJustPastTheTypicalEdgeKeepsItsBand() {
        XCTAssertEqual(wristTemperatureLabel(0.301, unit: .celsius), String(format: "%+.3f°C", locale: LanguageManager.appLocale, 0.301))
    }

    func testTheExplanationQuotesItsThresholdsInTheUsersUnit() {
        let fahrenheit = wristTemperatureExplanation(unit: .fahrenheit, bundle: bundle)
        XCTAssertFalse(fahrenheit.contains("°C"), fahrenheit)
        XCTAssertTrue(fahrenheit.contains(wristTemperatureThreshold(0.3, unit: .fahrenheit)), fahrenheit)
        XCTAssertEqual(wristTemperatureThreshold(0.3, unit: .fahrenheit), "\(String(format: "%g", locale: LanguageManager.appLocale, 0.54))°F")
        XCTAssertFalse(wristTemperatureExplanation(unit: .celsius, bundle: bundle).contains("°F"))
    }

    // MARK: - Spectral readings name no nervous-system state

    func testNormalizedUnitsAndLFHFNameABandPositionNotAState() {
        for reading in [normalizedUnitsReading(hfNu: 44, bundle: bundle), normalizedUnitsReading(hfNu: 60, bundle: bundle),
                        lfHfReading(0.3, bundle: bundle), lfHfReading(1.27, bundle: bundle), lfHfReading(3, bundle: bundle)] {
            XCTAssertFalse(reading.localizedCaseInsensitiveContains("sympathetic"), reading)
        }
    }

    // MARK: - Header, axes, splits

    func testTheHeaderSpansTheNightNotItsEnd() {
        let start = Date(timeIntervalSince1970: 1_797_901_080)
        let end = start.addingTimeInterval(5 * 3_600 + 53 * 60)
        XCTAssertNotEqual(reportSessionSpan(start: start, end: end), reportSessionSpan(start: start, end: nil))
    }

    /// The walk's trace ran 95–157 bpm, so the plot spans 85–167: no tick
    /// at 75 under the chart.
    func testHeartRateTicksStayInsideThePlot() {
        XCTAssertEqual(WorkoutPDFRenderer.hrAxisTicks(minY: 85, maxY: 167), [100, 125, 150])
        XCTAssertEqual(WorkoutPDFRenderer.hrAxisTicks(minY: 100, maxY: 120), [100])
    }

    func testAnHourLongTimeAxisIsMarkedEveryTenMinutes() {
        XCTAssertEqual(WorkoutPDFRenderer.minuteTicks(maxSeconds: 4_133), stride(from: 0.0, through: 3_600, by: 600).map { $0 })
        XCTAssertEqual(WorkoutPDFRenderer.minuteTicks(maxSeconds: 0), [0])
    }

    /// 3.94 miles at a steady 1.6 m/s: three full miles and a 0.94 mile tail.
    func testThePartialLastSplitIsKept() throws {
        let mile = UnitConstants.metersPerMile
        let samples = (0 ... 3_965).map { WorkoutSample(offsetSec: $0, heartRate: 130, distanceMeters: Double($0) * 1.6) }
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(WorkoutPDFRenderer.splitsFromSamples(samples, startDate: start, splitDistanceMeters: mile).count, 3)
        let tail = try XCTUnwrap(WorkoutPDFRenderer.tailSplitFromSamples(samples, startDate: start, splitDistanceMeters: mile, index: 4))
        XCTAssertEqual(tail.index, 4)
        XCTAssertEqual(tail.distanceMeters / mile, 0.94, accuracy: 0.01)
    }

    // MARK: - Decoupling reads drift only at a held pace

    /// A walk that speeds up from 1.3 to 1.6 m/s between its halves, as the
    /// reported walk sped up from mile to mile: the halves differ by far more
    /// than the 5% the label reads drift at.
    func testDecouplingIsNoDriftReadingWhenThePaceChanged() {
        let speedingUp = (0 ... 3_600).map { WorkoutSample(offsetSec: $0, distanceMeters: $0 < 1_800 ? Double($0) * 1.3 : 2_340 + Double($0 - 1_800) * 1.6) }
        XCTAssertFalse(WorkoutAnalyzer.decouplingMeasuresDrift(speedingUp))
        let steady = (0 ... 3_600).map { WorkoutSample(offsetSec: $0, distanceMeters: Double($0) * 1.5) }
        XCTAssertTrue(WorkoutAnalyzer.decouplingMeasuresDrift(steady))
        XCTAssertTrue(WorkoutAnalyzer.decouplingMeasuresDrift([]), "too little distance to tell keeps the reading")
    }

    // MARK: - Where the anchors came from

    func testAnchorSourcesFollowTheRulesThatResolveThem() {
        var settings = UserSettings()
        settings.maxHR = 195
        settings.lactateThresholdHR = nil
        settings.userRestingHR = nil
        settings.baselineHR = 55
        let entered = settings.heartRateAnchorSources
        XCTAssertEqual(entered.maxHR, .entered)
        XCTAssertEqual(entered.lthr, .estimatedFromMaxHR)
        XCTAssertEqual(entered.restingHR, .overnightBaseline)

        settings.maxHR = nil
        settings.birthday = nil
        XCTAssertEqual(settings.heartRateAnchorSources.maxHR, .noBirthdayDefault)
        settings.birthday = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(settings.heartRateAnchorSources.maxHR, .ageFormula)
    }

    /// 0.88 × 130 is 114, under the estimate's 120 floor: the 120 shown is the
    /// floor, not the share.
    func testAnLTHRAtTheEstimatesFloorSaysSo() {
        var settings = UserSettings()
        settings.maxHR = 130
        settings.lactateThresholdHR = nil
        XCTAssertEqual(settings.effectiveLTHR, 120)
        XCTAssertEqual(settings.heartRateAnchorSources.lthr, .estimateFloor)
    }

    func testAnEstimatedThresholdSaysSo() {
        XCTAssertTrue(anchorValue(171, .estimatedFromMaxHR, bundle: bundle).contains("0.88"))
        XCTAssertTrue(anchorValue(195, .entered, bundle: bundle).hasPrefix(String(localized: "\(195) bpm", bundle: bundle)))
    }
}
