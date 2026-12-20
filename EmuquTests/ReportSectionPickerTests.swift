@testable import Emuqu
import XCTest

/// Every preset keeps the required HRV summary, even with no optional
/// section available, because the summary is always among the sections
/// that can be chosen.
final class ReportSectionPickerTests: XCTestCase {
    private let presets: [PDFReportGenerator.ReportSections] = [.summaryPreset, .all, .sleepPreset]

    func testPresetsWithNoOptionalSectionsKeepTheHRVSummary() {
        let available = ReportSectionPicker.requiredSections.union([])
        for preset in presets {
            XCTAssertEqual(ReportSectionPicker.selection(for: preset, available: available), .hrvSummary)
        }
    }

    func testAPresetSelectsOnlySectionsThatHaveData() {
        let available = ReportSectionPicker.requiredSections.union([.sleep, .charts])
        XCTAssertEqual(ReportSectionPicker.selection(for: .sleepPreset, available: available), [.hrvSummary, .sleep])
        XCTAssertEqual(ReportSectionPicker.selection(for: .all, available: available), [.hrvSummary, .sleep, .charts])
    }
}
