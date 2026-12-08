import XCTest

/// Coverage for the seven-page onboarding flow.
///
/// Every launch passes `-UITests-FreshInstall`, which
/// `AppLaunchRecovery.resetUITestStateIfRequested()` handles by wiping the
/// first-run state before the app builds its UI:
///
///   • the launch-modal flags (health disclaimer, trial reminder, assistant
///     disclaimer) in UserDefaults
///   • the stored settings files (which carry `hasCompletedOnboarding`, the
///     score-architecture-change ack and the trial start date)
///   • the session archive and raw-RR backups
///
/// On launch, the app should land on the HealthDisclaimerView — the
/// canonical first-launch gate — and the user should be able to walk
/// the seven onboarding pages from there.
///
/// Tests that interact with the system HealthKit prompt would be
/// flaky in CI, so the walk uses the user-tappable "Skip" affordances
/// the onboarding pages expose.
@MainActor
final class OnboardingFlowUITests: XCTestCase {

    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // Combine flags so this suite gets a clean state but is still
        // detectable as a UI-test run for any future code paths that
        // care.
        app.launchArguments += ["-UITests", "-UITests-FreshInstall"] + UITestLanguage.english
        app.launch()
    }

    override func tearDown() async throws {
        app = nil
    }

    // MARK: - Disclaimer gate

    /// The brand-new-install path must land on the HealthDisclaimerView
    /// before exposing any tabs. The "I Agree" button is gated on
    /// scroll-to-bottom, so we don't tap it here — we just assert the
    /// view rendered and the agree button exists in some state.
    func testFreshInstallShowsHealthDisclaimerFirst() throws {
        let disclaimerHeading = app.staticTexts["Health Disclaimer"]
        let agreeButton = app.buttons[UITestID.disclaimerAgree]

        let disclaimerVisible = disclaimerHeading.waitForExistence(timeout: UITestTiming.s(8))
            || agreeButton.waitForExistence(timeout: UITestTiming.s(2))

        XCTAssertTrue(
            disclaimerVisible,
            "Fresh install must present the Health Disclaimer before any tab is reachable. " +
            "If this fails, the disclaimer gate at EmuquApp.activeModal == .disclaimer " +
            "regressed."
        )

        // The tab bar must not be REACHABLE yet on a fresh install.
        //
        // Not `!tabBar.exists`, which the app's
        // launch architecture can never satisfy: `EmuquApp` deliberately always
        // renders `MainTabView` and presents the disclaimer as a
        // `fullScreenCover` on top of it (see the "splash CONDITIONAL REMOVED"
        // note in EmuquApp.swift — a conditional root broke launch on a real
        // user's device). The tab bar therefore still exists in the hierarchy;
        // what matters, and what the gate actually guarantees, is that it
        // cannot be touched while the cover is up.
        //
        // Checked by the tap's effect, not by `isHittable`: on iOS 26 the tab
        // bar under a `fullScreenCover` reports hittable although every tap
        // goes to the cover (see `UITestLaunch.anyPresent`). A coordinate tap
        // on the More tab must leave the More menu unopened and the
        // disclaimer up.
        let tabBar = app.tabBars.firstMatch
        if tabBar.exists {
            UITestFind.tapSafely(UITestFind.tabButton(in: tabBar, identifier: UITestID.tabMore, title: UITestID.tabMoreTitle), in: app)
            XCTAssertFalse(
                UITestFind.anyElement(in: app, identifier: UITestID.moreSettings).waitForExistence(timeout: UITestTiming.s(2)),
                "Tabs must not be tappable until the disclaimer is accepted — a tap on More opened it."
            )
            XCTAssertTrue(agreeButton.exists, "The disclaimer must still be up after a tap on the tab bar.")
        }
    }

    // MARK: - Walk the disclaimer + onboarding flow

    /// Accept the disclaimer (if presented), then verify the onboarding
    /// flow appears. We don't drive every page — that's brittle — but
    /// we do confirm the Welcome page renders and the user can advance.
    /// This catches regressions where the onboarding modal fails to
    /// present after disclaimer acceptance, which is the primary 2026
    /// support-ticket category.
    func testDisclaimerAcceptanceRevealsOnboarding() throws {
        // Try to scroll to the bottom of the disclaimer to enable the
        // "I Agree" button. The disclaimer view is a ScrollView with
        // the agree button conditionally enabled when the user reaches
        // the bottom.
        let agreeButton = app.buttons[UITestID.disclaimerAgree]
        let disclaimerVisible = agreeButton.waitForExistence(timeout: UITestTiming.s(8))
        // Asserted, not skipped. `-UITests-FreshInstall` wipes the acceptance
        // flag, so the disclaimer is guaranteed on this launch — the AX5 suite
        // asserts the same thing and passes. Skipping here meant a missing
        // disclaimer, the one screen legally required before any data is
        // shown, reported as a pass.
        XCTAssertTrue(disclaimerVisible,
                      "Disclaimer did not render under -UITests-FreshInstall")

        // Swipe up a few times to reveal "I Agree" — the button is
        // disabled until scroll reaches bottom. Use the first
        // ScrollView the app exposes; on a fresh install only the
        // disclaimer is on screen so this is unambiguous.
        let scrollView = app.scrollViews.firstMatch
        if scrollView.exists {
            for _ in 0 ..< 6 where !agreeButton.isEnabled {
                scrollView.swipeUp()
            }
        }

        // The button stays disabled until the disclaimer has been scrolled
        // to the end. Reading to the end must enable it; a button that stays
        // disabled is a gate nobody can pass.
        XCTAssertTrue(agreeButton.isEnabled, "Scrolling the disclaimer to the end did not enable I Agree — \(UITestFind.onScreen(app))")
        agreeButton.tap()

        // After acceptance, the OnboardingView's Welcome page should
        // appear. Look for the canonical text or the page indicator.
        let welcomeMarker = app.staticTexts["Welcome to Emuqu"]
        let getStartedButton = app.buttons["Get started"]
        let nextButton = app.buttons["Next"]

        let onboardingPresent = welcomeMarker.waitForExistence(timeout: UITestTiming.s(5))
            || getStartedButton.waitForExistence(timeout: UITestTiming.s(2))
            || nextButton.waitForExistence(timeout: UITestTiming.s(2))
        XCTAssertTrue(
            onboardingPresent,
            "After the disclaimer is accepted, the OnboardingView should present " +
            "(Welcome page or Next/Get started button visible)."
        )
    }

    // MARK: - Permission denial path

    /// Denying HealthKit
    /// during onboarding must not leave the user stuck. The dedicated
    /// OnboardingHealthPage exposes a "Skip for now" / "Skip" button
    /// for this exact case. This test
    /// verifies the skip affordance is reachable from the onboarding
    /// flow without requiring the system HealthKit prompt to be
    /// dismissed (which is non-interactive in XCUITest).
    func testOnboardingHealthPageHasSkipAffordance() throws {
        // Pre-condition — a fresh-install state, so accept the disclaimer the
        // same way the other tests in this class do.
        let agreeButton = app.buttons[UITestID.disclaimerAgree]
        if agreeButton.waitForExistence(timeout: UITestTiming.s(5)) {
            let scrollView = app.scrollViews.firstMatch
            if scrollView.exists {
                for _ in 0 ..< 6 where !agreeButton.isEnabled {
                    scrollView.swipeUp()
                }
            }
            if agreeButton.isEnabled { agreeButton.tap() }
        }

        // Do not look for any button whose label contains "Skip" on whichever
        // page happens to be showing and skip the test when none is found: the
        // first onboarding page offers only "Get started", so that finds none
        // every run and the test never asserts anything.
        //
        // The question the test is named for is stronger: can a user who
        // declines every permission still get
        // through? Walk the flow using only its skip and advance controls and
        // require it to terminate at the tab bar. Neither control opens a
        // system prompt — the Apple Health and Bluetooth CTAs are deliberately
        // left without identifiers, so this walk cannot touch them.
        //
        // Wait for onboarding first: the tab bar is already there between the
        // disclaimer closing and onboarding opening, so for that moment the
        // flow looks finished.
        XCTAssertTrue(
            app.buttons.matching(identifier: UITestID.onboardingAdvance).firstMatch
                .waitForExistence(timeout: UITestTiming.s(15)),
            "Onboarding must open after the disclaimer"
        )
        var sawSkipAffordance = false
        var reachedApp = false
        for _ in 0 ..< 12 {
            if let skip = laidOutButton(UITestID.onboardingSkip) {
                sawSkipAffordance = true
                skip.tap()
                continue
            }
            if let advance = laidOutButton(UITestID.onboardingAdvance) {
                advance.tap()
                continue
            }
            let onboardingGone = !app.buttons.matching(identifier: UITestID.onboardingSkip).firstMatch.exists
                && !app.buttons.matching(identifier: UITestID.onboardingAdvance).firstMatch.exists
            if onboardingGone, app.tabBars.firstMatch.exists {
                reachedApp = true
                break
            }
            _ = app.staticTexts.firstMatch.waitForExistence(timeout: UITestTiming.s(1))
        }
        // The tab bar exists under any cover, so onboarding being gone is not
        // yet "in the app": the paywall can follow it. `toMainUI` dismisses
        // that last gate (onboarding is already walked) and is true only
        // once no gate is up and the tab bar takes taps.
        reachedApp = reachedApp && UITestLaunch.toMainUI(app)

        XCTAssertTrue(
            sawSkipAffordance,
            "The onboarding flow must expose a usable Skip affordance for users who deny " +
                "HealthKit / decline to pair a strap. Without this, denied-permission users are stuck."
        )
        XCTAssertTrue(
            reachedApp,
            "Skipping every optional onboarding step must land the user in the app — " +
                UITestFind.onScreen(app)
        )
    }

    /// The enabled `identifier` button that is actually laid out, or nil.
    /// `OnboardingView` is a paged `TabView`, so a neighbouring page's button
    /// stays in the hierarchy with a zero-size frame; `firstMatch` can pick
    /// that one, which exists but is never hittable. One snapshot
    /// (`allElementsBoundByIndex`), as the launch helper resolves gates.
    private func laidOutButton(_ identifier: String) -> XCUIElement? {
        app.buttons.matching(identifier: identifier).allElementsBoundByIndex.first {
            $0.isEnabled && UITestFind.isSafelyHittable($0, in: app)
        }
    }
}
