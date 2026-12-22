// Which build and Apple ID this is: the verified App Store / Xcode environment from
// AppTransaction, the developer-install and grandfathered-beta-tester routes, and
// the one-time grandfathering at launch.

import StoreKit
import SwiftUI

@MainActor
extension StoreKitManager {
    nonisolated private static let lastKnownTestFlightKey = "storekit.lastKnownTestFlight"

    /// Set when Apple has verified this install as an Xcode build. See
    /// `isDeveloperInstall`.
    nonisolated private static let verifiedXcodeInstallKey = "storekit.verifiedXcodeInstall"

    /// Set when Apple has verified this install as an App Store (production)
    /// build. See `isGrandfatheredBetaTester`.
    nonisolated private static let verifiedProductionInstallKey = "storekit.verifiedProductionInstall"

    /// Grandfathers anyone whose device already holds sessions the first
    /// time a non-Debug build looks, which can only mean they ran the app
    /// before it was on the store: the beta cohort. See
    /// `EntitlementAnchor.evaluatedHistory`.
    ///
    /// Sandbox builds (TestFlight, App Review) take the same one-time look as
    /// a store build: a fresh review install has no sessions and so meets the
    /// customer's paywall. Debug builds are developer installs, and the UI
    /// suites seed history on purpose, so they skip it.
    ///
    /// The look is recorded once and never repeated, so it is only taken when
    /// the answer is known: `hasHistory` nil (the archive index could not be
    /// read or decoded this launch) skips it, to be taken on a later launch,
    /// rather than stamping a returning tester as having no history.
    func grandfatherExistingUserIfNeeded(hasHistory: Bool?, now: Date) {
        guard !Self.isDebugBuild else { return }
        guard let hasHistory else {
            debugLog("[StoreKit] session history unknown this launch (archive index unreadable) — history check deferred", level: .warning)
            return
        }
        EntitlementAnchor.recordHistoryCheck(hasHistory: hasHistory, wallClock: now)
    }

    /// Carries the legacy `storekit.lastKnownTestFlight` flag into
    /// the durable anchor.
    ///
    /// That flag was only ever written on a genuine sandbox receipt, so a
    /// `true` value is real evidence that this install ran a TestFlight
    /// build — exactly the fact the anchor wants. Migrating it keeps the
    /// beta cohort grandfathered; without it, a tester whose only evidence is
    /// this flag meets the paywall.
    ///
    /// The legacy key is left in place rather than deleted. Nothing else
    /// reads it, and leaving it costs nothing
    /// while letting a user who downgrades to an older build keep working.
    /// Internal, not private, so `AppLaunchTasks` can run it
    /// BEFORE the launch gate. `boot()` fires from the second root `.task`,
    /// but the gate that reads `isGrandfatheredBetaTester` runs in the first,
    /// so running it from `boot()` lands a returning tester's migration one
    /// beat too late.
    @MainActor
    func migrateLegacyTestFlightFlag(now: Date) {
        guard UserDefaults.standard.bool(forKey: Self.lastKnownTestFlightKey) else { return }
        guard !EntitlementAnchor.cached().isBetaTester else { return }
        EntitlementAnchor.recordBetaTester(wallClock: now)
        debugLog("[StoreKit] migrated legacy TestFlight flag into entitlement anchor", level: .info)
    }

    /// Whether this Apple ID is a grandfathered beta tester on an install
    /// where that grants access.
    ///
    /// Reads the fast UserDefaults tier of `EntitlementAnchor` so it is
    /// safe on the launch path; `boot()` reconciles it against the
    /// keychain (and therefore against every other device on this Apple
    /// ID) immediately after the first frame.
    ///
    /// Honoured only once `AppTransaction` has verified this install as an
    /// App Store (production) build. App Review and TestFlight both run in
    /// the sandbox environment and no API tells them apart, so a sandbox
    /// install, where App Review's Apple IDs may hold an anchor, meets
    /// the customer's paywall. A tester's first launch of the App Store build
    /// shows the paywall until that check lands a moment later and the
    /// entitlement refresh takes it down.
    static var isGrandfatheredBetaTester: Bool {
        PaywallGatePolicy.grantsBetaTesterAccess(
            isAnchoredBetaTester: EntitlementAnchor.cached().isBetaTester,
            isVerifiedProductionInstall: UserDefaults.standard.bool(forKey: verifiedProductionInstallKey))
    }

    /// Background sweep of `AppTransaction.shared` to learn which
    /// environment signed this build. Off the splash path entirely — fires
    /// from `boot()`.
    ///
    /// On `.unverified` this clears the LEGACY TestFlight flag so a
    /// tampered device cannot have it migrated into the durable anchor on
    /// a later launch. The migration runs before this check on every launch
    /// (it has to precede the launch gate), so a tampered flag present on
    /// the first launch is migrated before the check can clear it; the
    /// anchor it writes grants access only on an install verified as a
    /// production build (`isGrandfatheredBetaTester`). It deliberately does
    /// NOT revoke an anchor that is already established.
    ///
    /// That asymmetry is the intended trade. The anchor is only ever
    /// written on positive proof of beta use, whereas
    /// `.unverified` also fires for transient reasons that have nothing to
    /// do with tampering. Revoking on it would mean a genuine beta tester
    /// can permanently lose their grandfathered access to a bad network
    /// day — a far worse outcome, for a one-time purchase, than the marginal
    /// piracy it would prevent on an already-jailbroken device.
    ///
    /// An Xcode install is recorded as a developer install, and only a
    /// production install clears that record. A production install is
    /// recorded as one, which is what lets a grandfathered beta tester in;
    /// a sandbox or Xcode install clears it.
    private static func recordVerifiedEnvironment(_ appTransaction: AppTransaction) {
        let environment = appTransaction.environment
        if let isXcode = verifiedXcodeInstall(for: environment) {
            setVerifiedFlag(isXcode, forKey: verifiedXcodeInstallKey)
        }
        if let isProduction = verifiedProductionInstall(for: environment) {
            setVerifiedFlag(isProduction, forKey: verifiedProductionInstallKey)
        }
    }

    private static func setVerifiedFlag(_ verified: Bool, forKey key: String) {
        if verified {
            UserDefaults.standard.set(true, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// Looks the install up at boot; an offline answer retries on a system
    /// event (`AppTransactionRetry`), so a grandfathered tester offline at
    /// launch is let in once the network is back. A verified environment can
    /// open a route the launch gate could not see yet, so the entitlement is
    /// refreshed after it and the `isPurchased` flip takes down the paywall.
    func verifyAppTransactionInBackground() {
        guard Self.looksUpAppTransaction else { return }
        let retry = AppTransactionRetry(
            lookup: { await Self.verifyAppTransaction() },
            onVerified: { [weak self] in await self?.refreshStatus() },
            networkReturn: SystemNetworkReturnEvents()
        )
        appTransactionRetry = retry
        Task(priority: .utility) { await retry.start() }
    }

    /// The scene became active: an offline AppTransaction lookup retries now.
    func appTransactionSceneBecameActive() async {
        await appTransactionRetry?.retryAfterSceneActive()
    }

    /// What AppTransaction answered. Verified records the environment;
    /// unverified clears the legacy TestFlight flag; a network error is
    /// `.offline` (tried again on a system event); any other error is
    /// `.otherError` and is not tried again in this process.
    private static func verifyAppTransaction() async -> AppTransactionLookup {
        do {
            switch try await AppTransaction.shared {
            case let .verified(appTransaction):
                recordVerifiedEnvironment(appTransaction)
                EntitlementAnchor.recordTrustedTime(appTransaction.signedDate, wallClock: Date())
                return .verified
            case .unverified:
                UserDefaults.standard.set(false, forKey: lastKnownTestFlightKey)
                debugLog("[StoreKit] AppTransaction unverified — legacy TestFlight flag cleared", level: .warning)
                return .unverified
            }
        } catch {
            debugLog("[StoreKit] AppTransaction lookup failed: \(error)", level: .warning)
            return AppTransactionLookup(failure: error)
        }
    }

    /// Compile-time flag for Xcode/debug runs.
    nonisolated static var isDebugBuild: Bool {
        #if DEBUG
            return true
        #else
            return false
        #endif
    }

    /// Synchronous launch-gate bypass for developer-installed builds.
    ///
    /// True for DEBUG builds (Xcode Run) and any install Apple has verified as
    /// an Xcode build. A sandbox receipt is not one: TestFlight and App Review
    /// installs carry it, and both meet the customer's paywall. It covers
    /// a tester with a DEBUG build pushed to their phone via Xcode (no
    /// receipt, no TestFlight, no purchase), whose launch would otherwise be
    /// blocked by the paywall while the StoreKit `loadProducts()` call asks
    /// them to sign in to Apple.
    ///
    /// Every route here is positive evidence. A missing App Store receipt is
    /// not: StoreKit 2 does not promise the file exists, so reading its
    /// absence as a sideload would hand the app to any App Store customer
    /// whose receipt has not landed.
    static var isDeveloperInstall: Bool {
        if isDebugBuild { return true }
        return UserDefaults.standard.bool(forKey: verifiedXcodeInstallKey)
    }
}
