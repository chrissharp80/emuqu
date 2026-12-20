@testable import Emuqu
import XCTest

/// The window sentence and the picker's starting method read the stored
/// `WindowSelection`, never the English line, when it is there; results
/// without it read the line through the legacy parser, unchanged.
@MainActor
final class WindowSelectionTextTests: XCTestCase {
    private func selection(_ method: WindowSelection.Method, alpha1: Double? = 0.91) -> WindowSelection {
        WindowSelection(method: method, valueMs: 48.3, alpha1: alpha1, hrCVPercent: 4.2, positionPercent: 52)
    }

    /// The four English shapes the window selector writes, for the numbers in `selection`.
    private let legacyLines: [(WindowSelection.Method, String)] = [
        (.organizedRecovery, "Organized Recovery (RMSSD 48.3 ms, α1=0.91, CV 4.2%) at 52%"),
        (.peakRMSSD, "Peak RMSSD (48.3 ms, α1=0.91, CV 4.2%) at 52%"),
        (.peakTotalPower, "Peak SDNN (Total Power proxy) (48.3 ms, α1=0.91, CV 4.2%) at 52%"),
        (.manual, "Manual selection at 52% (RMSSD 48.3 ms, α1=0.91, CV 4.2%)")
    ]

    func testTheStoredSelectionReadsAsTheLegacyLineDoes() {
        for (method, line) in legacyLines {
            XCTAssertEqual(selection(method).localizedReason, WindowSelectionReasonText.localized(line), line)
        }
        XCTAssertEqual(WindowSelection.wholeRecording.localizedReason, WindowSelectionReasonText.localized(HRVAnalysisResult.wholeRecordingReason))
    }

    func testAMissingAlphaReadsAsTheLegacyNotApplicable() {
        let line = "Organized Recovery (RMSSD 48.3 ms, α1=N/A, CV 4.2%) at 52%"
        XCTAssertEqual(selection(.organizedRecovery, alpha1: nil).localizedReason, WindowSelectionReasonText.localized(line))
    }

    func testARewordedLineStillLocalizesFromTheStoredSelection() {
        var result = SnapshotFixtures.analysisResult()
        result.windowSelectionReason = "Recovery window chosen (RMSSD 48.3 ms)"
        result.windowSelection = selection(.organizedRecovery)

        XCTAssertEqual(result.displayWindowSelectionReason, selection(.organizedRecovery).localizedReason)
        XCTAssertNotEqual(result.displayWindowSelectionReason, result.windowSelectionReason)
    }

    func testTheStoredMethodComesFromTheSelectionBeforeTheLine() {
        XCTAssertEqual(RecoveryDetailCopy.storedWindowMethod(selection(.peakSDNN), reason: "Organized Recovery"), .peakSDNN)
        XCTAssertNil(RecoveryDetailCopy.storedWindowMethod(selection(.organizedRecovery), reason: "Manual selection at 52%"))
        XCTAssertEqual(RecoveryDetailCopy.storedWindowMethod(nil, reason: "Manual selection at 52%"), .custom)
    }

    func testAnUnknownStoredMethodDecodesAndFallsBackToTheLine() throws {
        let json = Data(#"{"method":"fromANewerBuild","valueMs":40}"#.utf8)
        let decoded = try JSONDecoder().decode(WindowSelection.self, from: json)

        XCTAssertEqual(decoded.method, .unknown)
        XCTAssertNil(decoded.localizedReason)
        XCTAssertEqual(RecoveryDetailCopy.storedWindowMethod(decoded, reason: "Peak RMSSD (40.0 ms"), .peakRMSSD)
    }
}
