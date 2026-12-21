@testable import Emuqu
import XCTest

/// Tests for `ImportSaveState`: the imported reading's results screen stays
/// up while Done saves it, so Done and Discard are ignored until the save
/// ends.
final class ImportSaveStateTests: XCTestCase {
    func testIdleAcceptsDoneAndDiscard() {
        XCTAssertTrue(ImportSaveState.idle.acceptsAction)
    }

    func testSavingIgnoresDoneAndDiscard() {
        XCTAssertFalse(ImportSaveState.saving.acceptsAction)
    }

    /// Done hands the Tags & Notes edits over before the caller saves the
    /// reading, so the saved reading carries them.
    @MainActor
    func testDoneHandsTheEditsOverBeforeTheSave() {
        var calls: [String] = []
        MorningResultsView.keep(handOver: { calls.append("handOver") }, onKeep: { calls.append("save") })
        XCTAssertEqual(calls, ["handOver", "save"])
    }
}
