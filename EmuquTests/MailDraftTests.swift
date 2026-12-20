@testable import Emuqu
import Foundation
import MessageUI
import XCTest

/// Tests for `MailDraft.make` and `MailFinish.of`: a mail sheet is built,
/// its attachment read, before it is presented, and a send Mail reports as
/// failed reaches the caller.
@MainActor
final class MailDraftTests: XCTestCase {
    private var tempFiles: [URL] = []

    override func tearDown() async throws {
        for url in tempFiles { try FileManager.default.removeItem(at: url) }
        tempFiles = []
        try await super.tearDown()
    }

    private func tempPDF() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("MailDraftTests-\(UUID().uuidString).pdf")
        try Data("%PDF-1.4".utf8).write(to: url)
        tempFiles.append(url)
        return url
    }

    func testComposerWithMissingFileThrowsAttachmentUnreadable() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString).pdf")
        XCTAssertThrowsError(try MailDraft.make(route: .composer, subject: "s", attachmentURL: missing)) { error in
            guard case .attachmentUnreadable = error as? MailDraftError else {
                return XCTFail("Expected .attachmentUnreadable, got \(error)")
            }
        }
    }

    func testShareSheetWithNoFileAndEmptyBodyThrowsNothingToShare() {
        XCTAssertThrowsError(try MailDraft.make(route: .shareSheet, subject: "s")) { error in
            XCTAssertEqual(error as? MailDraftError, .nothingToShare)
        }
    }

    func testComposerWithNoAttachmentIsValid() throws {
        let draft = try MailDraft.make(route: .composer, subject: "s")
        XCTAssertNil(draft.attachment)
        XCTAssertNil(draft.attachmentURL)
    }

    func testComposerReadsPDFBytesAndKeepsURL() throws {
        let url = try tempPDF()
        let draft = try MailDraft.make(route: .composer, subject: "s", attachmentURL: url)
        XCTAssertEqual(draft.attachmentURL, url)
        XCTAssertEqual(draft.attachment?.mimeType, "application/pdf")
        XCTAssertEqual(draft.attachment?.data, try Data(contentsOf: url))
        XCTAssertEqual(draft.attachment?.fileName, url.lastPathComponent)
    }

    func testDraftsAreEqualByIdOnly() throws {
        let first = try MailDraft.make(route: .composer, subject: "same")
        let second = try MailDraft.make(route: .composer, subject: "same")
        XCTAssertEqual(first, first)
        XCTAssertNotEqual(first, second)
    }

    func testFailedSendMapsToFailedWithMessage() {
        let error = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "no network"])
        XCTAssertEqual(MailFinish.of(.failed, error: error), .failed("no network"))
    }

    func testSentSavedAndCancelledMapToClosed() {
        XCTAssertEqual(MailFinish.of(.sent, error: nil), .closed)
        XCTAssertEqual(MailFinish.of(.saved, error: nil), .closed)
        XCTAssertEqual(MailFinish.of(.cancelled, error: nil), .closed)
    }
}
