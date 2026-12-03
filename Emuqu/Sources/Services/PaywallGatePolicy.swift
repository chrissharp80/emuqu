import Foundation

/// Which launch modal, if any, the paywall gate presents, and whether the
/// trial clock is anyone's business.
///
/// ## Permanent access wins
///
/// A gate that reads the trial clock on its own shows anyone inside the
/// trial's last week the daily "N days remaining" reminder, whether or not the trial is
/// the thing letting them in. The developer on an Xcode build and a tester
/// grandfathered onto the App Store build both have
/// permanent access and no purchase ahead of them, and would still be
/// counted down. Permanent access wins; the trial only matters to someone
/// whose access will actually end.
enum PaywallGatePolicy {
    /// The reminder is held back until the last week of the trial. A daily
    /// countdown from day one of thirty is nagging, and it interrupts exactly
    /// the stretch where the user is building the baseline the score needs.
    static let reminderWindowDays = 7

    /// `hasAccess` is every route in, including the trial. `hasPermanentAccess`
    /// is every route that does not expire: a purchase, a grandfathered beta
    /// tester, a developer install, the debug grant.
    static func launchModal(
        hasAccess: Bool,
        hasPermanentAccess: Bool,
        isInTrial: Bool,
        trialDaysRemaining: Int,
        reminderShownToday: Bool
    ) -> LaunchModal? {
        guard hasAccess else { return .paywall }
        guard !hasPermanentAccess, isInTrial, !reminderShownToday else { return nil }
        guard trialDaysRemaining <= reminderWindowDays else { return nil }
        return .trialReminder
    }

    /// Whether the launch holds `modal` back until an interrupted recording
    /// has been offered and answered: the paywall does, so a user whose
    /// access has ended can still save the recording a crash interrupted
    /// (their own data) before the gate; the other launch modals do not.
    static func waitsForInterruptedRecording(_ modal: LaunchModal) -> Bool {
        modal == .paywall
    }

    /// The paywall's "Free Trial · N days remaining" note is for a user whose
    /// access ends with the trial, never for one who will never pay.
    static func showsTrialClock(hasPermanentAccess: Bool, isTrialActive: Bool) -> Bool {
        !hasPermanentAccess && isTrialActive
    }

    /// What the paywall offers. Only the lifetime unlock ends the offer: a
    /// subscriber is still offered the lifetime unlock, and free access that
    /// does not expire (a grandfathered beta tester, a developer install, the
    /// debug grant) still leaves both on offer, since nothing stops that
    /// person paying.
    static func offer(hasPurchasedProduct: Bool, hasActiveSubscription: Bool) -> PaywallOffer {
        if hasPurchasedProduct { return .unlocked }
        return hasActiveSubscription ? .lifetimeOnly : .subscriptionAndLifetime
    }

    /// How long past a subscription's expiry access is held while the renewal
    /// has not reached the device: the phone was offline when the period
    /// ended, or the launch gate runs before the entitlement sweep that
    /// brings the new period in. A subscription StoreKit says will not renew
    /// is not held (`awaitsRenewal`); one that does not renew loses access
    /// within this window.
    static let renewalHold: TimeInterval = 3 * 86_400

    /// Whether a subscription StoreKit last confirmed still grants access
    /// before StoreKit has answered: until its expiry plus `renewalHold`,
    /// read against a clock that winding the device back cannot rewind.
    static func cachedSubscriptionIsActive(expiry: Date?, now: Date) -> Bool {
        guard let expiry else { return false }
        return now < expiry.addingTimeInterval(renewalHold)
    }

    /// Whether a subscription whose period has ended, and which StoreKit says
    /// is set to renew, still grants access while the renewal reaches the
    /// device: within `renewalHold` of its expiry.
    static func awaitsRenewal(expiry: Date, willAutoRenew: Bool, now: Date) -> Bool {
        willAutoRenew && now < expiry.addingTimeInterval(renewalHold)
    }

    /// Whether the monthly product is the one the paywall's wording describes:
    /// one month, renewing. The terms beside the button say "per month", so a
    /// product configured otherwise is not offered under them.
    static func isMonthly(periodValue: Int, periodIsMonth: Bool) -> Bool {
        periodIsMonth && periodValue == 1
    }

    /// Whether the first month is free for this Apple ID: StoreKit says it is
    /// eligible for the introductory offer, and that offer is one free month.
    /// Apple grants the introductory offer once per subscription group, so an
    /// Apple ID that has subscribed before is offered the plain subscription.
    static func offersFreeMonth(
        isEligibleForIntroOffer: Bool,
        introIsFreeTrial: Bool,
        introPeriodValue: Int?,
        introPeriodIsMonth: Bool
    ) -> Bool {
        isEligibleForIntroOffer && introIsFreeTrial && introPeriodIsMonth && introPeriodValue == 1
    }

    /// Whether an Apple ID recorded as a beta tester has free access on this
    /// install. Only on one `AppTransaction` verified as an App Store
    /// (production) build: App Review and TestFlight share the sandbox
    /// environment, App Review's Apple IDs may be anchored as testers, and
    /// App Review has to meet the customer's paywall.
    static func grantsBetaTesterAccess(isAnchoredBetaTester: Bool, isVerifiedProductionInstall: Bool) -> Bool {
        isAnchoredBetaTester && isVerifiedProductionInstall
    }
}

/// The paywall's three coherent states. See `PaywallGatePolicy.offer`.
enum PaywallOffer: Equatable {
    /// The monthly subscription and the lifetime unlock, side by side.
    case subscriptionAndLifetime
    /// A subscriber: the lifetime unlock, and a way to manage the subscription.
    case lifetimeOnly
    /// The lifetime unlock is owned. Nothing is on offer.
    case unlocked
}
