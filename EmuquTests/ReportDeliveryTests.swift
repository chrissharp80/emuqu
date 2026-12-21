@testable import Emuqu
import Foundation
import XCTest

/// How a report leaves the app: each report addressed from its own Settings
/// defaults, the `mailto:` link the user's own mail app opens when Apple Mail
/// cannot send, the text a copy carries, and the sections a stored night
/// offers.
final class ReportDeliveryTests: XCTestCase {
    private func settings() -> UserSettings {
        var settings = UserSettings()
        settings.defaultRecoveryEmailRecipient = "doctor@example.com"
        settings.defaultRecoveryEmailCC = "me@example.com"
        settings.defaultTrainingEmailRecipient = "coach@example.com"
        settings.defaultTrainingEmailCC = "team@example.com"
        return settings
    }

    func testRecoveryGoesToTheRecoveryRecipients() {
        let addresses = ReportEmail.addresses(for: .recovery, settings: settings())
        XCTAssertEqual(addresses, ReportEmail.Addresses(to: ["doctor@example.com"], cc: ["me@example.com"]))
    }

    func testWorkoutAndDailyGoToTheTrainingRecipients() {
        let training = ReportEmail.Addresses(to: ["coach@example.com"], cc: ["team@example.com"])
        XCTAssertEqual(ReportEmail.addresses(for: .workout, settings: settings()), training)
        XCTAssertEqual(ReportEmail.addresses(for: .daily, settings: settings()), training)
    }

    func testMailtoCarriesToCcSubjectAndBody() throws {
        let addresses = ReportEmail.Addresses(to: ["coach@example.com"], cc: ["a@example.com", "b@example.com"])
        let url = try XCTUnwrap(ReportEmail.mailtoURL(addresses: addresses, subject: "Run & ride", body: "HRV 45 ms\nScore = 7+"))
        XCTAssertEqual(
            url.absoluteString,
            "mailto:coach@example.com?cc=a@example.com,b@example.com&subject=Run%20%26%20ride&body=HRV%2045%20ms%0D%0AScore%20%3D%207%2B"
        )
    }

    func testMailtoWithoutRecipientsStillOpens() throws {
        let url = try XCTUnwrap(ReportEmail.mailtoURL(addresses: ReportEmail.Addresses(to: [], cc: []), subject: "S", body: "B"))
        XCTAssertEqual(url.absoluteString, "mailto:?subject=S&body=B")
    }

    func testReportTextJoinsPagesAndSkipsEmptyOnes() {
        XCTAssertEqual(ReportText.joined([" Page one \n", "", "Page two"]), "Page one\n\nPage two")
        XCTAssertNil(ReportText.joined(["  ", ""]))
    }

    func testANightWithNothingStoredOffersNoOptionalSections() {
        let bare = HRVSession(startDate: SnapshotFixtures.anchor, sessionType: .overnight)
        XCTAssertEqual(ReportSectionPicker.optionalSections(for: bare), [])
    }

    func testAnAnalysedNightOffersItsBeatSections() {
        var night = HRVSession(startDate: SnapshotFixtures.anchor, sessionType: .overnight)
        night.analysisResult = SnapshotFixtures.analysisResult()
        let sections = ReportSectionPicker.optionalSections(for: night)
        XCTAssertTrue(sections.isSuperset(of: [.overnightStats, .charts, .deepDive]))
    }
}
