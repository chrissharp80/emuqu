// Whether the user has access now, by any route: a purchase, a subscription, a
// permanent grant, or the trial clock, which reads the durable anchor before the
// synced settings.

import StoreKit
import SwiftUI

@MainActor
extension StoreKitManager {
    /// Every way access is granted without a purchase.
    ///
    /// Beta testers, permanently, through the anchor — on the App Store
    /// build, after a reinstall, or on a new phone restored from their Apple
    /// ID. See `isGrandfatheredBetaTester`.
    ///
    /// Developer-installed builds (DEBUG, or an Xcode install Apple has
    /// verified) auto-grant — see `isDeveloperInstall` docs for the
    /// tester-on-DEBUG case. That path deliberately does NOT write
    /// the beta anchor: a developer install is not a beta tester, and
    /// stamping a permanent entitlement from it would follow that Apple ID
    /// onto the App Store build forever.
    ///
    /// The free trial is measured against the anchor's high-water mark, so
    /// winding the device clock back does not extend it. Resolved via
    /// `isTrialActive` so this agrees with the launch gate and the
    /// paywall; reading the anchor alone here lets those three disagree.
    ///
    /// `-UITests-ForcePaywall` removes every route but the Skip (Debug) grant,
    /// as the launch gate does. Without it the launch refresh re-derives the
    /// developer-install route, flips `isPurchased`, and the purchase
    /// handler takes the gate down before it draws.
    var hasBypassGrant: Bool {
        if hasPermanentGrant { return true }
        return !UITestLaunchArguments.forcesPaywall && isTrialActive
    }

    /// The routes in that need no purchase and never expire: a grandfathered
    /// beta tester, a developer install, the debug grant. Honors
    /// `-UITests-ForcePaywall` the same way `hasBypassGrant` does.
    private var hasPermanentGrant: Bool {
        #if DEBUG
            if hasDebugGrant { return true }
        #endif
        if UITestLaunchArguments.forcesPaywall { return false }
        return Self.isGrandfatheredBetaTester || Self.isDeveloperInstall
    }

    /// Whether the free trial is currently running.
    ///
    /// Single source of truth. This resolution (anchor first,
    /// settings as fallback) must not be duplicated: a caller that reads the
    /// anchor alone misses a trial start that survives only in the
    /// CloudKit-mirrored settings, so the launch gate lets the user through
    /// while `isPurchased` computes false and a trial user meets a hard paywall.
    var isTrialActive: Bool {
        let clock = trialClock
        return TrialPolicy.isActive(start: clock.start, now: clock.now)
    }

    /// The one resolution of the trial clock: the start as this device keeps
    /// it (the durable anchor first, the synced settings as fallback) and the
    /// time it reads (the wall clock, never earlier than the anchor's
    /// high-water mark, so winding the device clock back does not stretch
    /// the trial).
    private var trialClock: (start: Date?, now: Date) {
        let anchor = EntitlementAnchor.cached()
        return (
            anchor.trialStartDate ?? settingsManager.settings.trialStartDate,
            EntitlementAnchor.effectiveNow(anchor, wallClock: Date())
        )
    }

    /// When the free trial started, as this device keeps it: the durable
    /// anchor first, the synced settings as fallback. Nil when no trial
    /// start is kept here.
    var localTrialStart: Date? {
        trialClock.start
    }

    /// Whether this device keeps a trial start, by any route.
    var hasTrialStarted: Bool {
        localTrialStart != nil
    }

    /// Days left in the free trial, or 0 when it is not running. Resolved the
    /// same way `isTrialActive` is, so the two cannot disagree.
    var trialDaysRemaining: Int {
        let clock = trialClock
        return TrialPolicy.daysRemaining(start: clock.start, now: clock.now)
    }

    /// Every way past the paywall that lets the app record: a purchase, a
    /// grandfathered beta tester, a developer install, or a running trial.
    /// What `EmuquApp.hasAccess` reads, and what a Watch request
    /// (`WatchWorkoutControl`) and a night continued after a Bluetooth
    /// relaunch (`StrapRestoration`) need before they record anything.
    var grantsAccess: Bool {
        if UITestLaunchArguments.forcesPaywall { return false }
        return isPurchased || Self.isGrandfatheredBetaTester || Self.isDeveloperInstall || settingsManager.isInTrialPeriod
    }

    /// Whether the user has access right now, by ANY route.
    ///
    /// The launch gate, `refreshStatus`, and the paywall's dismissability all
    /// have to agree on this. When they did not, tapping "Unlock Now" on the
    /// trial reminder — with days still left — presented a NON-dismissible
    /// paywall offering only Purchase and Restore, and the only ways out were
    /// buying or force-quitting the app.
    var hasActiveAccess: Bool {
        isPurchased || hasBypassGrant
    }

    /// Access the earlier trial's clock does not end: the lifetime unlock, a
    /// monthly subscription, a grandfathered beta tester, a developer
    /// install, or the debug grant. The trial is deliberately absent.
    /// `PaywallGatePolicy` uses this to keep the trial countdown away from
    /// people whose access does not end with it. It does not end the
    /// paywall's offer: only `hasPurchasedProduct` does.
    var hasPermanentAccess: Bool {
        hasPurchasedProduct || hasActiveSubscription || hasPermanentGrant
    }
}
