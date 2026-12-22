import XCTest

/// Settings sub-page coverage.
///
/// Settings owns 21+ sub-pages. This suite walks
/// every page the Settings root pushes, by its row's identifier, and asserts:
///
///   • Tapping the row leaves the Settings root (the row is covered by the
///     pushed page or sheet).
///   • The app is still running in the foreground on the destination.
///   • Back navigation returns to the Settings root with the row tappable.
///
/// Each test is independent so a failure in one sub-page doesn't
/// cascade. Rows are found by accessibility identifier.
///
/// Not walked: Contact Support, a `mailto:` link that leaves the app for
/// Mail, and Restore Purchases, an action rather than a page. The delete
/// route under Advanced Data Controls is `DataDeletionUITests`'s.
@MainActor
final class SettingsNavigationUITests: XCTestCase {

    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments += ["-UITests-FreshInstall"] + UITestLanguage.english
        app.launch()
        UITestLaunch.toMainUI(app)
        navigateToSettings()
    }

    override func tearDown() async throws {
        app = nil
    }

    // MARK: - Helpers

    /// More → Settings, by accessibility identifier.
    ///
    /// Not `tabBar.buttons["Settings"]` or `app.buttons["Settings"]` inside
    /// More. Neither matches: Settings is not a tab in the five-tab IA, and
    /// the More row's accessibility label is its title AND subtitle joined
    /// ("Settings, Profile, sources, modes, coach"), which an exact-match
    /// query misses. A miss runs every test in this suite against the More
    /// menu instead of Settings — the `mustExist: false` ones pass vacuously
    /// and the `mustExist: true` ones fail.
    private func navigateToSettings() {
        // Routed through the shared navigator, which taps
        // the tab and then confirms the switch actually took. Tapping once and
        // assuming is not safe: a tap can land while a transition is still in
        // flight and change nothing, and the failure then surfaces on a later
        // assertion pointing at the wrong screen.
        //
        // Wrapped in a relaunch loop. This runs in `setUp`, so it
        // executes once per test in the class — twenty-odd app launches per
        // run. `openSettings` already retries the tap internally, and that was
        // still not enough: on a loaded host a launch occasionally comes up
        // with the tab bar present but not yet driveable, and no amount of
        // tapping fixes that particular app instance. A fresh launch does.
        //
        // The loop asserts only after the last attempt, so a genuine
        // regression still fails — it just is not allowed to fail because one
        // launch out of twenty came up wedged.
        let attempts = 3
        for attempt in 1 ... attempts {
            if UITestNav.openSettings(app),
               UITestFind.row(in: app, identifier: UITestID.settingsProfile, label: "Profile")
               .waitForExistence(timeout: UITestTiming.s(5)) {
                return
            }
            guard attempt < attempts else { break }
            app.terminate()
            app.launch()
            _ = UITestLaunch.toMainUI(app)
        }
        XCTFail("Settings root should render after \(attempts) launches — \(UITestFind.onScreen(app))")
    }

    /// Walks a Settings row: scroll it into view, tap, assert the destination
    /// rendered, pop back.
    ///
    /// This replaces a second walker that matched rows by
    /// English label with `mustExist: false`, which was how sixteen of the
    /// eighteen tests in this class were written. `mustExist: false` means "if
    /// the row isn't found, pass anyway" — so every one of them passed without
    /// visiting the page it is named after. Every Settings root row now carries
    /// an identifier, so the permissive form is gone and the assertion is real.
    /// Taps once the element is safely hittable. An element scrolled into
    /// view can still be settling under the navigation bar, and tapping it
    /// then throws instead of failing an assertion.
    @discardableResult
    private func tapWhenHittable(
        _ element: XCUIElement,
        named name: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> Bool {
        let hittable = waitUntil(UITestTiming.s(5)) { UITestFind.isSafelyHittable(element, in: app) }
        XCTAssertTrue(hittable, "'\(name)' never became tappable — \(UITestFind.onScreen(app))", file: file, line: line)
        if hittable { element.tap() }
        return hittable
    }

    private func walkSubPage(
        identified identifier: String,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let row = scrolledIntoView(identifier: identifier, label: label)
        XCTAssertTrue(
            row.exists,
            "Settings row '\(identifier)' should exist — \(UITestFind.onScreen(app))",
            file: file, line: line
        )
        guard row.exists, tapWhenHittable(row, named: identifier, file: file, line: line) else { return }

        // The Settings root already has a navigation bar and text, so neither
        // proves anything moved. The tapped row leaving the screen does: it
        // slides away and leaves the hierarchy once a page is pushed.
        XCTAssertTrue(
            waitUntil(UITestTiming.s(5)) { UITestFind.hasLeftScreen(row, in: app) },
            "'\(identifier)' tap did not leave the Settings root — \(UITestFind.onScreen(app))",
            file: file, line: line
        )
        XCTAssertEqual(app.state, .runningForeground, "'\(identifier)' destination crashed the app", file: file, line: line)

        popToSettingsRoot()
        let returned = scrolledIntoView(identifier: identifier, label: label)
        XCTAssertTrue(
            waitUntil(UITestTiming.s(5)) { UITestFind.isSafelyHittable(returned, in: app) },
            "Back from '\(identifier)' did not return to the Settings root — \(UITestFind.onScreen(app))",
            file: file, line: line
        )
    }

    /// Polls `condition` until it holds or `timeout` passes. Conditions ask
    /// `UITestFind.isSafelyHittable` or `hasLeftScreen`, never bare
    /// `isHittable`: this polls mid-transition, exactly when `isHittable`
    /// raises on an element that is still moving.
    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return condition()
    }

    /// Settings is a long list, and a row below the fold is not in the
    /// accessibility tree at all until it scrolls in. See `UITestNav.scrollTo`.
    @discardableResult
    private func scrolledIntoView(identifier: String, label: String) -> XCUIElement {
        UITestNav.scrollTo(app, identifier: identifier, label: label)
    }

    private func popToSettingsRoot() {
        let backButtons = app.navigationBars.buttons.allElementsBoundByIndex
        if let back = backButtons.first, back.exists { back.tap() }
        _ = app.navigationBars.firstMatch.waitForExistence(timeout: UITestTiming.s(3))
    }

    // MARK: - Sub-page coverage

    /// Profile + Health: birthdate, fitness level, max HR, body weight, etc.
    func testProfileSubpageRenders() {
        walkSubPage(identified: UITestID.settingsProfile, label: "Profile")
    }

    /// Biometrics: HR-derived fields (max HR, resting HR, LTHR, FTP).
    func testBiometricsSubpageRenders() {
        walkSubPage(identified: UITestID.settingsBiometrics, label: "Biometrics")
    }

    /// Wearables: Polar pairing, foot pod, Concept2, Zwift broadcaster.
    func testWearablesSubpageRenders() {
        walkSubPage(identified: UITestID.settingsWearables, label: "Wearables")
    }

    /// Reports: PDF generation toggles, weekly Coach Report toggle.
    func testReportsSubpageRenders() {
        walkSubPage(identified: UITestID.settingsReports, label: "Reports")
    }

    /// Sleep: bedtime, sleep schedule, split-sleep merge gap.
    func testSleepSubpageRenders() {
        // Identifier, not `CONTAINS[c] "Sleep"`: that predicate also matches
        // the "Connect Apple Health, For sleep + vitals" banner, and a failure
        // on its hittability would read as a Settings regression rather than a
        // test targeting the wrong element.
        walkSubPage(identified: UITestID.settingsSleep, label: "Sleep")
    }

    /// Training: training-load integration toggle, training break editor.
    func testTrainingSubpageRenders() {
        walkSubPage(identified: UITestID.settingsTraining, label: "Training")
    }

    /// Modes: hide Fitness tab toggle, comeback mode editor.
    func testModesSubpageRenders() {
        walkSubPage(identified: UITestID.settingsModes, label: "Modes")
    }

    /// Flo (AI assistant) settings. The row is in every build, so it is
    /// walked like the others rather than skipped when not found. By
    /// identifier: the row is titled "Flo" and sits under a section header
    /// that is also "Flo", which a label query matches as often as the row.
    func testAIAssistantSubpageRenders() {
        walkSubPage(identified: UITestID.settingsFlo, label: "Flo")
    }

    /// iCloud & Data: sync and storage controls.
    func testDataSubpageRenders() {
        walkSubPage(identified: UITestID.settingsData, label: "iCloud & Data")
    }

    /// Tags: the custom tag library.
    func testTagsSubpageRenders() {
        walkSubPage(identified: UITestID.settingsTags, label: "Tags")
    }

    /// My Routes: the saved route library.
    func testRoutesSubpageRenders() {
        walkSubPage(identified: UITestID.settingsRoutes, label: "My Routes")
    }

    /// Permissions: what the app has been allowed, and where to change it.
    func testPermissionsSubpageRenders() {
        walkSubPage(identified: UITestID.settingsPermissions, label: "Permissions")
    }

    /// Notifications: morning notification scheduler toggle, time picker.
    func testNotificationsSubpageRenders() {
        walkSubPage(identified: UITestID.settingsNotifications, label: "Notifications")
    }

    /// Appearance: light / dim / dark + accent color picker.
    func testAppearanceSubpageRenders() {
        walkSubPage(identified: UITestID.settingsAppearance, label: "Appearance")
    }

    /// Performance: feature flags, voice / watch / AI master switches.
    func testPerformanceSubpageRenders() {
        walkSubPage(identified: UITestID.settingsPerformance, label: "Performance")
    }

    /// Language: in-app language picker.
    func testLanguageSubpageRenders() {
        walkSubPage(identified: UITestID.settingsLanguage, label: "Language")
    }

    /// Advanced data controls + Troubleshooting (data wipe, debug log,
    /// keyboard performance capture).
    func testTroubleshootingSubpageRenders() {
        walkSubPage(identified: UITestID.settingsTroubleshooting, label: "Troubleshooting")
    }

    /// About / Help cluster: methodology, disclaimer, privacy policy,
    /// open-source notices.
    func testHelpCenterSubpageRenders() {
        walkSubPage(identified: UITestID.settingsHelpCenter, label: "Help & Learn")
    }

    /// Metric Guide: what each metric means.
    func testMetricGuideSubpageRenders() {
        walkSubPage(identified: UITestID.settingsMetricGuide, label: "Metric Guide")
    }

    /// How Emuqu scores recovery: the methodology page.
    func testMethodologySubpageRenders() {
        walkSubPage(identified: UITestID.settingsMethodology, label: "How Emuqu scores recovery")
    }

    /// Terms of Use.
    func testTermsOfUseSubpageRenders() {
        walkSubPage(identified: UITestID.settingsTermsOfUse, label: "Terms of Use")
    }

    /// Privacy Policy must always be reachable from Settings (App
    /// Store guideline 5.1.1).
    func testPrivacyPolicySubpageRenders() {
        walkSubPage(identified: UITestID.settingsPrivacyPolicy, label: "Privacy Policy")
    }

    /// Health Disclaimer re-accessible at any time.
    func testHealthDisclaimerSubpageRenders() {
        walkSubPage(identified: UITestID.settingsHealthDisclaimer, label: "Health Disclaimer")
    }

    /// Open Source Licenses (`AcknowledgementsView`). The row must
    /// navigate to the list of SPM dependencies.
    func testOpenSourceLicensesSubpageRenders() {
        // Was `cells CONTAINS[c] "Open Source"` behind an
        // `XCTSkipUnless`, and the row renders as a button, so this skipped
        // every run. App Store compliance depends on the page being reachable;
        // "not present in this build" was never an acceptable outcome.
        let target = scrolledIntoView(identifier: UITestID.settingsAcknowledgements, label: "Open Source")
        XCTAssertTrue(target.exists,
                      "Open Source Licenses must be reachable — \(UITestFind.onScreen(app))")
        guard target.exists, tapWhenHittable(target, named: "Open Source") else { return }
        // Zip is the last entry in the list, so it is below
        // the fold on every device; waiting for it in place reports it missing.
        //
        // Completeness is not checked here: the list in `PrivacyPolicyView`
        // is hand-written, and `scripts/check_sbom_drift.sh` is the gate that
        // holds it to `Package.resolved`, name for name and version for
        // version. What this test owns is that the page renders and scrolls
        // to the three entries named below.
        let names = ["polar-ble-sdk", "swift-protobuf", "Zip"]
        for name in names {
            let pkg = app.staticTexts[name]
            var found = pkg.waitForExistence(timeout: UITestTiming.s(3))
            for _ in 0 ..< 10 where !found {
                app.swipeUp()
                found = pkg.exists
            }
            XCTAssertTrue(
                found,
                "AcknowledgementsView must list `\(name)`"
            )
        }
        let backButtons = app.navigationBars.buttons.allElementsBoundByIndex
        if let back = backButtons.first { back.tap() }
    }

    /// Advanced Data Controls. The tap-through route on to Delete All My
    /// Data, and the purge itself, are `DataDeletionUITests`'s.
    func testAdvancedDataControlsSubpageRenders() {
        walkSubPage(identified: UITestID.settingsAdvancedDataControls, label: "Advanced Data Controls")
    }

    /// The search route to the delete page must work exactly like the
    /// tap-through route `DataDeletionUITests` walks: search, open Advanced
    /// Data Controls from the results, then open Delete All My Data from
    /// inside it. A search result opened in a sheet whose inner links do
    /// nothing would leave this last tap dead.
    func testDeleteAllDataReachableFromSearch() {
        let searchField = app.searchFields.firstMatch
        XCTAssertTrue(searchField.waitForExistence(timeout: UITestTiming.s(5)),
                      "Settings must show its search field — \(UITestFind.onScreen(app))")
        searchField.tap()
        searchField.typeText("Advanced Data")

        let result = app.buttons
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Advanced Data Controls"))
            .firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: UITestTiming.s(5)),
                      "Search must list Advanced Data Controls — \(UITestFind.onScreen(app))")
        guard tapWhenHittable(result, named: "Advanced Data Controls") else { return }

        let deleteRow = UITestFind.row(in: app, identifier: UITestID.settingsDeleteAllData,
                                       label: "Delete All My Data")
        XCTAssertTrue(deleteRow.waitForExistence(timeout: UITestTiming.s(5)),
                      "Advanced Data Controls from search must list the delete route — \(UITestFind.onScreen(app))")
        guard tapWhenHittable(deleteRow, named: "Delete All My Data") else { return }
        XCTAssertTrue(app.navigationBars["Delete All My Data"].waitForExistence(timeout: UITestTiming.s(5)),
                      "Delete All My Data must open from the search route — \(UITestFind.onScreen(app))")
    }

    // MARK: - Tab visibility toggles

    /// Whether a tab is in the tab bar.
    private enum TabPresence {
        case present
        case absent
    }

    /// Settings → Training → Hide Fitness tab removes the Fitness tab from
    /// the bar, and turning it off again restores it. The TabView is not
    /// rebuilt for this toggle (its `.id` is the theme alone), so this guards
    /// that the conditional tab still swaps.
    func testHideFitnessTabToggleRemovesAndRestoresTab() {
        let tab = (UITestID.tabFitness, UITestID.tabFitnessTitle)
        flipSwitch(labeled: "Hide Fitness tab", onPage: UITestID.settingsTraining, pageLabel: "Training")
        assertTab(tab, is: .absent)
        flipSwitch(labeled: "Hide Fitness tab", onPage: UITestID.settingsTraining, pageLabel: "Training")
        assertTab(tab, is: .present)
    }

    /// Settings → Performance & Battery → AI Assistant removes the Flo tab
    /// when switched off and restores it when switched back on.
    func testAIAssistantToggleRemovesAndRestoresCoachTab() {
        let tab = (UITestID.tabCoach, UITestID.tabCoachTitle)
        let page = (UITestID.settingsPerformance, "Performance")
        flipSwitch(labeled: "AI Assistant", onPage: page.0, pageLabel: page.1)
        assertTab(tab, is: .absent)
        flipSwitch(labeled: "AI Assistant", onPage: page.0, pageLabel: page.1)
        assertTab(tab, is: .present)
    }

    /// Opens the Settings page, flips the switch whose label begins with
    /// `label`, and returns to the Settings root.
    private func flipSwitch(labeled label: String, onPage identifier: String, pageLabel: String) {
        let row = scrolledIntoView(identifier: identifier, label: pageLabel)
        guard tapWhenHittable(row, named: identifier) else { return }
        let toggle = scrolledToSwitch(labeled: label)
        // Waited for, not tapped: the one tap below flips it.
        guard waitUntil(UITestTiming.s(5), { UITestFind.isSafelyHittable(toggle, in: app) }) else {
            XCTFail("'\(label)' never became tappable — \(UITestFind.onScreen(app))")
            return
        }
        let control = toggle.switches.firstMatch
        (control.exists ? control : toggle).tap()
        popToSettingsRoot()
    }

    /// The switch whose label begins with `label`, swiped to until it can be
    /// tapped. Being in the accessibility tree is not enough: a `List` keeps
    /// rows near the fold in the tree while they sit under the tab bar or
    /// past the screen edge. A switch above the middle of the screen is
    /// swiped down to, any other up to.
    private func scrolledToSwitch(labeled label: String) -> XCUIElement {
        let toggle = app.switches.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        let maxSwipes = 8
        for _ in 0 ..< maxSwipes {
            _ = toggle.waitForExistence(timeout: UITestTiming.s(1))
            if UITestFind.isSafelyHittable(toggle, in: app) { break }
            // One snapshot, so a row that leaves the tree mid-read is "not above".
            if let frame = try? toggle.snapshot().frame, frame.minY < app.frame.midY {
                app.swipeDown()
            } else {
                app.swipeUp()
            }
        }
        return toggle
    }

    private func assertTab(_ tab: (identifier: String, title: String), is presence: TabPresence, line: UInt = #line) {
        let tabBar = app.tabBars.firstMatch
        let button = UITestFind.tabButton(in: tabBar, identifier: tab.identifier, title: tab.title)
        let matches = waitUntil(UITestTiming.s(5)) { button.exists == (presence == .present) }
        XCTAssertTrue(matches, "Tab '\(tab.identifier)' should be \(presence) — \(UITestFind.onScreen(app))", line: line)
    }
}
