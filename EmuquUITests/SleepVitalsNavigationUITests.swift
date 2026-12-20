import XCTest

/// The Sleep page's vitals row opens the Vitals page.
///
/// The row is a link inside a page the dashboard pushes from its Sleep chip,
/// so it depends on the dashboard's navigation stack carrying a second push.
/// The seeded night has a strap heart rate, which is enough for the row to
/// show with no Apple Health data on the simulator.
@MainActor
final class SleepVitalsNavigationUITests: XCTestCase {

    private lazy var app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        app.launchArguments += ["-UITests", "-UITests-FreshInstall", "-UITests-SeedArchive"] + UITestLanguage.english
        app.launch()
        // The seed is scored before the first screen, so the disclaimer can
        // arrive seconds after the tab bar.
        _ = app.buttons[UITestID.disclaimerAgree].waitForExistence(timeout: UITestTiming.s(30))
        UITestLaunch.toMainUI(app)
    }

    /// Dashboard → Sleep chip → vitals row → the Vitals page, which stays up.
    func testSleepVitalsRowOpensVitalsFromTheDashboard() {
        let sleepChip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sleep")).firstMatch
        XCTAssertTrue(
            sleepChip.waitForExistence(timeout: UITestTiming.s(20)),
            "The dashboard must show the Sleep chip — \(UITestFind.onScreen(app))"
        )
        XCTAssertTrue(UITestFind.tapSafely(sleepChip, in: app), "The Sleep chip must be tappable")
        assertVitalsRowOpensVitals()
    }

    /// History → the reading → its sleep card → vitals row → the Vitals page.
    func testSleepVitalsRowOpensVitalsFromAReading() {
        XCTAssertTrue(UITestNav.openHistory(app), "History must open — \(UITestFind.onScreen(app))")
        let reading = app.descendants(matching: .any)[UITestID.historyEntryRow].firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: UITestTiming.s(10)), "History must list the seeded reading")
        XCTAssertTrue(UITestFind.tapSafely(reading, in: app), "The reading's row must be tappable")
        let sleepCard = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "SLEEP")).firstMatch
        XCTAssertTrue(
            sleepCard.waitForExistence(timeout: UITestTiming.s(20)),
            "The reading must show its sleep card — \(UITestFind.onScreen(app))"
        )
        XCTAssertTrue(UITestFind.tapSafely(sleepCard, in: app), "The sleep card must be tappable")
        assertVitalsRowOpensVitals()
    }

    private func assertVitalsRowOpensVitals() {
        let row = app.descendants(matching: .any)["sleep.vitals"].firstMatch
        XCTAssertTrue(
            row.waitForExistence(timeout: UITestTiming.s(20)),
            "The Sleep page must show the vitals row — \(UITestFind.onScreen(app))"
        )
        XCTAssertTrue(UITestFind.tapSafely(row, in: app), "The vitals row must be tappable")

        let vitalsTitle = app.navigationBars["Vitals"]
        XCTAssertTrue(
            vitalsTitle.waitForExistence(timeout: UITestTiming.s(10)),
            "Tapping the vitals row must open the Vitals page — \(UITestFind.onScreen(app))"
        )
        // A push that SwiftUI undoes a moment later passes the check above,
        // so the page must still be there after the stack settles.
        sleep(2)
        XCTAssertTrue(
            vitalsTitle.exists,
            "The Vitals page must stay open — \(UITestFind.onScreen(app))"
        )
    }
}
