@testable import Emuqu
import XCTest

/// The paywall gate at launch: who sees the paywall, who sees the trial
/// reminder, and who sees nothing.
final class PaywallGatePolicyTests: XCTestCase {
    /// A user whose access has ended is still offered the recording a crash
    /// interrupted before the paywall: it is their own data. The offer is to
    /// save it, not to resume recording behind the gate. Only the paywall
    /// waits; the trial reminder does not.
    func testTheLaunchPaywallWaitsForAnInterruptedRecording() {
        XCTAssertTrue(PaywallGatePolicy.waitsForInterruptedRecording(.paywall))
        XCTAssertFalse(PaywallGatePolicy.waitsForInterruptedRecording(.trialReminder))
        XCTAssertFalse(PaywallGatePolicy.waitsForInterruptedRecording(.onboarding))

        let night = InterruptedSessionInfo(sessionId: UUID(), startTime: Date().addingTimeInterval(-600), sessionType: .overnight)
        XCTAssertTrue(night.isResumable, "control: a recent night is resumable")
        let behindTheGate = InterruptedSessionInfo(
            sessionId: UUID(), startTime: Date().addingTimeInterval(-600), sessionType: .overnight, resumeAllowed: false
        )
        XCTAssertFalse(behindTheGate.isResumable)
    }

    func testNoAccessMeansThePaywall() {
        XCTAssertEqual(PaywallGatePolicy.launchModal(
            hasAccess: false, hasPermanentAccess: false, isInTrial: false,
            trialDaysRemaining: 0, reminderShownToday: false), .paywall)
    }

    /// The defect this pins: the owner on an Xcode build, and every
    /// grandfathered beta tester, was counted down through the trial as if their access would
    /// end. Permanent access means no reminder, ever.
    func testPermanentAccessNeverSeesTheTrialReminder() {
        XCTAssertNil(PaywallGatePolicy.launchModal(
            hasAccess: true, hasPermanentAccess: true, isInTrial: true,
            trialDaysRemaining: 1, reminderShownToday: false))
        XCTAssertFalse(PaywallGatePolicy.showsTrialClock(hasPermanentAccess: true, isTrialActive: true))
    }

    func testATrialUserIsRemindedOncePerDayInTheFinalWeek() {
        XCTAssertEqual(PaywallGatePolicy.launchModal(
            hasAccess: true, hasPermanentAccess: false, isInTrial: true,
            trialDaysRemaining: 5, reminderShownToday: false), .trialReminder)
        XCTAssertNil(PaywallGatePolicy.launchModal(
            hasAccess: true, hasPermanentAccess: false, isInTrial: true,
            trialDaysRemaining: 5, reminderShownToday: true))
        XCTAssertTrue(PaywallGatePolicy.showsTrialClock(hasPermanentAccess: false, isTrialActive: true))
    }

    /// Nothing interrupts the first three weeks. A countdown from day one of
    /// thirty is nagging, and those are the nights the score is built from.
    func testNoReminderUntilTheFinalWeek() {
        XCTAssertNil(PaywallGatePolicy.launchModal(
            hasAccess: true, hasPermanentAccess: false, isInTrial: true,
            trialDaysRemaining: 30, reminderShownToday: false))
        XCTAssertNil(PaywallGatePolicy.launchModal(
            hasAccess: true, hasPermanentAccess: false, isInTrial: true,
            trialDaysRemaining: 8, reminderShownToday: false))
        XCTAssertEqual(PaywallGatePolicy.launchModal(
            hasAccess: true, hasPermanentAccess: false, isInTrial: true,
            trialDaysRemaining: 7, reminderShownToday: false), .trialReminder)
    }

    func testAccessOutsideTheTrialShowsNothing() {
        XCTAssertNil(PaywallGatePolicy.launchModal(
            hasAccess: true, hasPermanentAccess: false, isInTrial: false,
            trialDaysRemaining: 0, reminderShownToday: false))
    }

    /// Nothing bought: the monthly subscription and the lifetime unlock,
    /// side by side.
    func testANewUserIsOfferedTheSubscriptionAndTheLifetimeUnlock() {
        XCTAssertEqual(PaywallGatePolicy.offer(hasPurchasedProduct: false, hasActiveSubscription: false), .subscriptionAndLifetime)
    }

    /// A subscriber is still offered the lifetime unlock, and not the
    /// subscription they already have.
    func testASubscriberIsOfferedOnlyTheLifetimeUnlock() {
        XCTAssertEqual(PaywallGatePolicy.offer(hasPurchasedProduct: false, hasActiveSubscription: true), .lifetimeOnly)
    }

    /// Only the lifetime unlock ends the offer, subscribed or not.
    func testALifetimeBuyerIsShownAsUnlockedWithNothingOnOffer() {
        XCTAssertEqual(PaywallGatePolicy.offer(hasPurchasedProduct: true, hasActiveSubscription: false), .unlocked)
        XCTAssertEqual(PaywallGatePolicy.offer(hasPurchasedProduct: true, hasActiveSubscription: true), .unlocked)
    }

    /// A subscription StoreKit confirmed holds before StoreKit answers, past
    /// its expiry by the renewal hold, so a renewal that has not reached the
    /// device yet does not put a subscriber behind the paywall, and not a
    /// moment longer.
    func testACachedSubscriptionHoldsThroughTheRenewalWindowAndNoLonger() {
        let expiry = Date(timeIntervalSince1970: 1_800_000_000)
        let holdEnd = expiry.addingTimeInterval(EntitlementConstants.renewalHold)
        XCTAssertTrue(PaywallGatePolicy.cachedSubscriptionIsActive(expiry: expiry, now: expiry.addingTimeInterval(-1)))
        XCTAssertTrue(PaywallGatePolicy.cachedSubscriptionIsActive(expiry: expiry, now: expiry.addingTimeInterval(1)))
        XCTAssertTrue(PaywallGatePolicy.cachedSubscriptionIsActive(expiry: expiry, now: holdEnd.addingTimeInterval(-1)))
        XCTAssertFalse(PaywallGatePolicy.cachedSubscriptionIsActive(expiry: expiry, now: holdEnd))
        XCTAssertFalse(PaywallGatePolicy.cachedSubscriptionIsActive(expiry: nil, now: expiry))
    }

    /// An ended period is held only while StoreKit says the subscription
    /// renews, and only within the hold. A cancelled one is not held at all.
    func testAnEndedPeriodIsHeldOnlyWhileItIsSetToRenew() {
        let expiry = Date(timeIntervalSince1970: 1_800_000_000)
        let holdEnd = expiry.addingTimeInterval(EntitlementConstants.renewalHold)
        XCTAssertTrue(PaywallGatePolicy.awaitsRenewal(expiry: expiry, willAutoRenew: true, now: expiry.addingTimeInterval(60)))
        XCTAssertFalse(PaywallGatePolicy.awaitsRenewal(expiry: expiry, willAutoRenew: false, now: expiry.addingTimeInterval(60)))
        XCTAssertFalse(PaywallGatePolicy.awaitsRenewal(expiry: expiry, willAutoRenew: true, now: holdEnd))
    }

    /// The terms say "per month", so only a one-month product is offered
    /// under them.
    func testOnlyAOneMonthProductIsOfferedAsMonthly() {
        XCTAssertTrue(PaywallGatePolicy.isMonthly(periodValue: 1, periodIsMonth: true))
        XCTAssertFalse(PaywallGatePolicy.isMonthly(periodValue: 2, periodIsMonth: true))
        XCTAssertFalse(PaywallGatePolicy.isMonthly(periodValue: 1, periodIsMonth: false))
    }

    /// The button and terms promise the first month free only when StoreKit
    /// says this Apple ID is eligible and the introductory offer is exactly
    /// one free month. An Apple ID that has subscribed before is offered the
    /// plain subscription.
    func testTheFreeMonthIsPromisedOnlyWhenItIsWhatTheAppStoreWillGive() {
        XCTAssertTrue(PaywallGatePolicy.offersFreeMonth(
            isEligibleForIntroOffer: true, introIsFreeTrial: true, introPeriodValue: 1, introPeriodIsMonth: true))
        XCTAssertFalse(PaywallGatePolicy.offersFreeMonth(
            isEligibleForIntroOffer: false, introIsFreeTrial: true, introPeriodValue: 1, introPeriodIsMonth: true))
        XCTAssertFalse(PaywallGatePolicy.offersFreeMonth(
            isEligibleForIntroOffer: true, introIsFreeTrial: false, introPeriodValue: 1, introPeriodIsMonth: true))
        XCTAssertFalse(PaywallGatePolicy.offersFreeMonth(
            isEligibleForIntroOffer: true, introIsFreeTrial: true, introPeriodValue: 7, introPeriodIsMonth: false))
        XCTAssertFalse(PaywallGatePolicy.offersFreeMonth(
            isEligibleForIntroOffer: true, introIsFreeTrial: true, introPeriodValue: nil, introPeriodIsMonth: false))
    }

    /// The defect this pins: earlier sandbox builds anchored App Review's
    /// Apple IDs as beta testers, so a reviewer got no paywall at launch and
    /// a "beta tester" note in the App Store build. A beta anchor grants
    /// access only on an install verified as production.
    func testABetaAnchorGrantsNothingOutsideAProductionInstall() {
        XCTAssertFalse(PaywallGatePolicy.grantsBetaTesterAccess(
            isAnchoredBetaTester: true, isVerifiedProductionInstall: false))
        XCTAssertTrue(PaywallGatePolicy.grantsBetaTesterAccess(
            isAnchoredBetaTester: true, isVerifiedProductionInstall: true))
        XCTAssertFalse(PaywallGatePolicy.grantsBetaTesterAccess(
            isAnchoredBetaTester: false, isVerifiedProductionInstall: true))
    }

    /// The paywall shows Apple's EULA link only when its address parses, so
    /// the address has to stay a valid absolute https URL.
    @MainActor
    func testThePaywallEULAAddressParses() {
        let eula = PaywallView.standardEULA
        XCTAssertEqual(eula?.scheme, "https")
        XCTAssertEqual(eula?.host, "www.apple.com")
    }
}
