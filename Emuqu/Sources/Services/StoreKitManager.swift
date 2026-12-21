import StoreKit
import SwiftUI

/// Manages StoreKit 2 in-app purchase for Emuqu.
/// Listens for transaction updates, verifies entitlements, and exposes
/// reactive state that views can observe.
///
/// Products, buying, restoring, the status refresh and the transaction
/// listener live here; the StoreKit read is in `+EntitlementSweep`, whether
/// the user has access in `+Access`, and which build and Apple ID this is in
/// `+InstallEnvironment`.
@Observable
@MainActor
final class StoreKitManager {
    // MARK: - Product IDs

    /// Non-consumable product ID configured in App Store Connect.
    static let productId = "com.chrissharp.flowrecovery.lifetime"

    /// The monthly auto-renewable subscription, sold beside the lifetime
    /// unlock. Its introductory offer is the first month free: the person
    /// agrees to the subscription when the free month starts, and the App
    /// Store charges at its end unless they cancel.
    static let monthlyProductId = "com.chrissharp.flowrecovery.monthly"

    /// The free trial earlier builds offered: a non-consumable at price tier
    /// 0 named "30-day Trial", as Guideline 3.1.1 asks a paid-unlock app to
    /// offer one. It is no longer sold; the monthly subscription's free month
    /// replaces it. Owning it grants nothing by itself. Its purchase date is
    /// the start of a trial an Apple ID already began, held by the App Store,
    /// which keeps that trial's clock through a reinstall or a new phone.
    static let trialProductId = "com.chrissharp.flowrecovery.trial30day"

    // MARK: - Published State

    /// The lifetime unlock fetched from the App Store.
    private(set) var product: Product?

    /// The monthly subscription fetched from the App Store. Nil until loaded,
    /// and nil for good when the product is not available in this storefront
    /// or is not the one-month product the paywall's terms describe.
    private(set) var monthlyProduct: Product?

    /// Whether the first month is free for this Apple ID. Nil until the
    /// monthly product has loaded and StoreKit has answered.
    private(set) var offersFreeMonth: Bool?

    /// Whether this Apple ID holds a monthly subscription that grants access
    /// now, including its free month.
    ///
    /// Starts from the expiry StoreKit last confirmed, for the same reason
    /// `isPurchased` starts from the cache: the launch gate runs before the
    /// first entitlement sweep, and a subscriber must not meet the paywall
    /// on every launch.
    private(set) var hasActiveSubscription: Bool = StoreKitManager.cachedSubscriptionActive

    /// Whether StoreKit holds a monthly subscription transaction for this
    /// Apple ID, active or ended, so the paywall tells someone whose
    /// subscription ended that it ended, not that a trial did.
    private(set) var hasSubscriptionHistory = false

    /// Whether StoreKit says the monthly subscription is set to renew, so a
    /// lifetime buyer is told to cancel only while it would charge again.
    private(set) var subscriptionWillRenew = false

    /// Whether the user has purchased the app.
    ///
    /// Initial value comes from UserDefaults (the last purchase StoreKit
    /// confirmed). This way a paid user is never gated on the async StoreKit
    /// refresh — they get into the app instantly on every launch, and the
    /// live verification runs in the background to confirm. Every other
    /// route in is re-derived synchronously at launch, so only the purchase
    /// is cached.
    ///
    /// Why the persisted cache: StoreKit's `Transaction.currentEntitlements`
    /// is async and the paywall gate fires synchronously, so without it a
    /// buyer would see the paywall on every launch. Persisted caching means
    /// the gate sees the LAST-KNOWN-GOOD purchase state instantly.
    private(set) var isPurchased: Bool = {
        // Escape hatch. While `paywallEnabled` is `false` this answers and
        // the cache below is not read, so switching the paywall off is a
        // one-line change.
        if !StoreKitManager.paywallEnabled { return true }
        return UserDefaults.standard.bool(forKey: StoreKitManager.lastKnownPurchasedKey)
            || StoreKitManager.cachedSubscriptionActive
    }()

    /// Whether the user has actually BOUGHT the product.
    ///
    /// Deliberately distinct from `isPurchased`, which answers
    /// "does this person have access by ANY route" and is therefore true
    /// during the free trial, for grandfathered beta testers, and on
    /// developer installs.
    ///
    /// Conflating the two makes the in-app purchase unreachable: keyed off
    /// `isPurchased`, Settings → Purchase shows a user inside their trial
    /// "Owned" with no way to buy, and so does App Review, which downloads a
    /// fresh build, lands in the trial, and then cannot exercise the IAP it
    /// is there to review. That is the standard "we were unable to locate the
    /// in-app purchases" rejection.
    ///
    /// This value comes ONLY from `Transaction.currentEntitlements`. No
    /// bypass writes it.
    ///
    /// It starts from the last purchase StoreKit confirmed, which is the same
    /// value, saved. The launch gate runs before the first sweep, so starting
    /// from false would give a buyer in the last week of their trial the daily
    /// "N days remaining" reminder.
    private(set) var hasPurchasedProduct = UserDefaults.standard.bool(forKey: StoreKitManager.lastKnownPurchasedKey)

    /// Whether a purchase or restore operation is in flight.
    private(set) var isPurchasing = false

    /// User-facing error message from the most recent failed operation.
    var errorMessage: String?

    /// A purchase that is waiting on someone else — Ask to Buy — rather than
    /// failed. Said once, so the buyer knows the tap registered.
    var purchaseNotice: String?

    /// The last product fetch failed, so the paywall can offer a retry instead
    /// of a price spinner that never stops.
    private(set) var productsUnavailable = false

    /// The last product fetch finished without a usable monthly product, so
    /// the paywall can offer a retry in place of a subscribe button that
    /// cannot work.
    private(set) var subscriptionUnavailable = false

    /// Bumped by every `refreshStatus()`. A refresh that finds a newer one
    /// started while it awaited StoreKit drops its answer, so a slow sweep
    /// begun before a purchase cannot overwrite the result of one begun after.
    @ObservationIgnored private var refreshGeneration = 0

    // MARK: - Paywall feature flag
    //
    // Master switch. False = the paywall is fully disabled across the
    // app:
    //   - `isPurchased` stays true forever
    //   - `refreshStatus()` short-circuits and grants entitlement
    //   - `loadProducts()` is a no-op (no Apple sign-in prompt)
    //   - `purchase()` / `restore()` are no-ops
    //   - The launch gate never picks `.paywall` as the activeModal
    //   - PaywallView still exists in code but isn't routed to
    //
    // ON: besides a purchase, these routes keep the gate off the path of
    // anyone who should not see it:
    //
    //   • DEBUG builds        → `isDebugBuild` ⇒ `isDeveloperInstall`
    //   • Xcode installs      → `isDeveloperInstall` (verified by AppTransaction)
    //   • Beta testers        → `EntitlementAnchor.isBetaTester`, permanent,
    //                           on an install verified as production
    //   • Earlier trialists   → the $0 trial an earlier build started, to its end
    //   • Everyone else       → the paywall: the monthly subscription (first
    //                           month free) or the lifetime unlock
    //
    // A sandbox install (TestFlight, App Review) is none of these, even for an
    // Apple ID recorded as a beta tester: it meets the same paywall a customer
    // does, and its trial and purchase are free sandbox transactions. The
    // simulator and every UI-test run land in the first bucket, which is why
    // turning this on does not gate the XCUITest suite.
    static let paywallEnabled = true

    // MARK: - Persisted-cache keys
    //
    // `nonisolated` so they can be read from any context (e.g. the
    // detached `Task` in `check()` that runs `AppTransaction.shared` off
    // MainActor — Swift 6 strict mode would otherwise flag the access).
    // String literals are inherently safe to share.
    nonisolated private static let lastKnownPurchasedKey = "storekit.lastKnownPurchased"
    /// The expiry of the monthly subscription StoreKit last confirmed as
    /// granting access. Removed when a sweep finds none.
    nonisolated private static let lastKnownSubscriptionExpiryKey = "storekit.lastKnownSubscriptionExpiry"

    // MARK: - Private

    @ObservationIgnored private var transactionListener: Task<Void, Never>?
    /// The AppTransaction lookup started at boot, kept so a scene activation
    /// can retry an offline answer (`appTransactionSceneBecameActive`).
    @ObservationIgnored var appTransactionRetry: AppTransactionRetry?
    /// The synced settings: the trial clock's fallback start, and where the
    /// App Store's trial start is mirrored.
    let settingsManager: SettingsManager

    init(settingsManager: SettingsManager) {
        self.settingsManager = settingsManager
        // Cold-start: init only keeps its settings. The
        // StoreKit wiring (transactionListener / refreshStatus / AppTransaction
        // verification) is deferred to boot() so it can't run on the
        // synchronous launch path even if paywallEnabled flips on later.
        // Belt + suspenders: when paywallEnabled is false, boot() also
        // returns early, so no StoreKit calls fire and no Apple-ID prompt
        // can land on a developer build.
    }

    /// Set by the first `boot()`; a second call returns at once.
    @ObservationIgnored private var didBoot = false

    /// Starts listening to `Transaction.updates`. Called from
    /// `application(_:didFinishLaunchingWithOptions:)` (`LaunchRegistration`),
    /// before any scene: StoreKit hands unfinished transactions to the
    /// listener once, right after launch, and a listener started later can
    /// miss them. Starting the listener's task costs nothing on the launch
    /// path; the sequence is read on a detached task. Idempotent.
    func startTransactionListener() {
        guard Self.paywallEnabled, transactionListener == nil else { return }
        transactionListener = listenForTransactions()
        debugLog("[StoreKit] transaction listener started", level: .info)
    }

    /// Post-first-frame StoreKit initialisation.
    /// Kept idempotent — a second call returns on `didBoot`. Called from the
    /// root view's launch task after the first frame paints, so the keychain
    /// reconcile, the status refresh and the `AppTransaction` check stay off
    /// the launch critical path. The transaction listener normally runs
    /// already (`startTransactionListener`); it is started here too in case
    /// it was not.
    ///
    /// Reconciles the durable entitlement anchor across every tier before
    /// anything reads it. This is the step that lands a beta tester who has
    /// just restored onto a brand-new phone on the grandfathered path instead
    /// of the paywall: the keychain item is synchronizable, so it arrives with
    /// their iCloud Keychain.
    ///
    /// A sandbox receipt is not recorded as a beta tester. The beta cohort is
    /// closed, and App Review installs carry the same receipt. An anchor
    /// written on a sandbox receipt grants nothing on a sandbox install
    /// either; see `isGrandfatheredBetaTester`.
    ///
    /// The reconcile lists and reads every keychain item, so it runs on a
    /// background task, not on the main actor at every launch; the legacy
    /// flag migration, which reads its result, follows it. The launch gate
    /// has its own pass before it reads the anchor
    /// (`grandfatherExistingUserIfNeeded`).
    func boot() {
        guard !didBoot else { return }
        didBoot = true
        guard Self.paywallEnabled else { return }
        let now = Date()
        Task {
            await Task.detached(priority: .utility) { _ = EntitlementAnchor.resolve(wallClock: now) }.value
            migrateLegacyTestFlightFlag(now: now)
        }
        startTransactionListener()
        Task { await refreshStatus() }
        // Background `AppTransaction` check — records an Xcode install off
        // the splash path. See `recordVerifiedEnvironment`.
        verifyAppTransactionInBackground()
    }

    deinit {
        transactionListener?.cancel()
    }

    // MARK: - Product Loading

    /// Fetch the product from the App Store.
    ///
    /// **No-op when `paywallEnabled` is false.** This call
    /// triggers an Apple sign-in prompt on developer-installed
    /// builds (a tester's case) because StoreKit wants a signed-
    /// in Apple ID to look up products. Skipping the call entirely
    /// avoids the prompt.
    func loadProducts() async {
        guard Self.paywallEnabled else { return }
        do {
            let products = try await Product.products(for: [Self.productId, Self.monthlyProductId])
            product = products.first { $0.id == Self.productId }
            monthlyProduct = products.first { $0.id == Self.monthlyProductId }.flatMap(Self.usableMonthly)
            productsUnavailable = product == nil
            subscriptionUnavailable = monthlyProduct == nil
            if let monthlyProduct {
                offersFreeMonth = await Self.freeMonthEligibility(monthlyProduct)
            } else {
                offersFreeMonth = nil
            }
        } catch {
            productsUnavailable = true
            subscriptionUnavailable = true
            debugLog("[StoreKit] Failed to load products: \(error)")
        }
    }

    /// The monthly product, when it is the one-month subscription the
    /// paywall's terms describe; nil otherwise, so the paywall never puts a
    /// "per month" price on a product that renews on another period.
    nonisolated private static func usableMonthly(_ product: Product) -> Product? {
        guard let period = product.subscription?.subscriptionPeriod,
              PaywallGatePolicy.isMonthly(periodValue: period.value, periodIsMonth: period.unit == .month)
        else {
            debugLog("[StoreKit] \(product.id) is not a one-month subscription — not offered", level: .warning)
            return nil
        }
        return product
    }

    /// Whether this Apple ID gets the first month of `product` free.
    nonisolated private static func freeMonthEligibility(_ product: Product) async -> Bool {
        guard let subscription = product.subscription else { return false }
        let intro = subscription.introductoryOffer
        return PaywallGatePolicy.offersFreeMonth(
            isEligibleForIntroOffer: await subscription.isEligibleForIntroOffer,
            introIsFreeTrial: intro?.paymentMode == .freeTrial,
            introPeriodValue: intro?.period.value,
            introPeriodIsMonth: intro?.period.unit == .month)
    }

    // MARK: - Purchase

    func purchase() async {
        // Pre-launch: paywall fenced off, no purchases possible.
        guard Self.paywallEnabled, let product = await loaded(\.product) else { return }
        await buy(product, handle: handle)
    }

    /// Subscribes to the monthly product. Where this Apple ID is eligible, the
    /// App Store applies the free month itself; the sheet it shows states the
    /// free month, the price after it, and the renewal.
    func subscribe() async {
        guard Self.paywallEnabled, let monthly = await loaded(\.monthlyProduct) else { return }
        await buy(monthly, handle: handle)
    }

    /// Buys `product` and hands the App Store's answer to `handle`. Backing
    /// out of the Apple ID sign-in the purchase can raise is not a failure and
    /// says nothing; any other error is reported as a failed purchase.
    private func buy(_ product: Product, handle: (Product.PurchaseResult) async throws -> Void) async {
        isPurchasing = true
        defer { isPurchasing = false }
        do {
            try await handle(product.purchase())
        } catch StoreKitError.userCancelled {
            return
        } catch {
            errorMessage = String(localized: "Purchase failed. Please try again.", bundle: LanguageManager.appBundle)
            debugLog("[StoreKit] Purchase of \(product.id) failed: \(error)")
        }
    }

    /// The product at `keyPath`, fetched on the tap if the paywall has not
    /// loaded it. Nil, with the reason already shown, when the App Store has
    /// no answer.
    private func loaded(_ keyPath: KeyPath<StoreKitManager, Product?>) async -> Product? {
        if self[keyPath: keyPath] == nil { await loadProducts() }
        guard let product = self[keyPath: keyPath] else {
            errorMessage = String(localized: "Unable to load product. Check your connection and try again.", bundle: LanguageManager.appBundle)
            return nil
        }
        return product
    }

    private func handle(_ result: Product.PurchaseResult) async throws {
        switch result {
        case let .success(verification):
            let transaction = try checkVerified(verification)
            await transaction.finish()
            await refreshStatus()
        case .pending:
            // Ask to Buy: nothing to finish yet. The approval arrives
            // through `Transaction.updates`, which refreshes access.
            purchaseNotice = String(localized: "Your purchase is waiting for approval. Emuqu unlocks as soon as it's approved.", bundle: LanguageManager.appBundle)
        case .userCancelled:
            return
        @unknown default:
            return
        }
    }

    // MARK: - Earlier free trial

    /// The App Store's trial start becomes the trial clock: recorded in the
    /// anchor, where it replaces a start an earlier build kept on this device,
    /// then mirrored into the synced settings.
    private func adoptStoreTrialStart(_ start: Date) {
        EntitlementAnchor.recordStoreTrialStart(start, wallClock: Date())
        settingsManager.adoptTrialStart(start)
    }

    // MARK: - Restore

    /// What the Restore tap found, for the screen that started it to show: a
    /// Restore that answered silently read as a dead button. Nil when there is
    /// nothing to say — the paywall is off, or the user cancelled the Apple ID
    /// sign-in themselves.
    func restore() async -> String? {
        // Pre-launch: paywall fenced off, no restore needed.
        guard Self.paywallEnabled else { return nil }
        isPurchasing = true
        defer { isPurchasing = false }

        do {
            try await AppStore.sync()
            let sweep = await sweepAndApply()
            return Self.restoreMessage(for: sweep)
        } catch StoreKitError.userCancelled {
            return nil
        } catch {
            debugLog("[StoreKit] Restore error: \(error)")
            return String(localized: "Could not restore purchases. Please try again.", bundle: LanguageManager.appBundle)
        }
    }

    /// What a Restore found, answered from its own sweep rather than the
    /// published state, which a newer refresh may have superseded. It runs
    /// only after `AppStore.sync()` succeeded, so StoreKit holds this Apple
    /// ID's purchases as the App Store has them and an empty sweep means there
    /// are none, where after a plain launch it could mean StoreKit was not
    /// reached.
    private static func restoreMessage(for sweep: EntitlementSweep) -> String {
        let b = LanguageManager.appBundle
        return sweep.hasEntitlement || sweep.subscriptionExpiry != nil
            ? String(localized: "Your purchase has been restored.", bundle: b)
            : String(localized: "No purchase of Emuqu was found for this Apple ID.", bundle: b)
    }

    // MARK: - Entitlement Check

    /// Refresh purchase status from verified transactions.
    ///
    /// Pre-launch the paywall is fenced off, so entitlement is always true;
    /// skipping the `Transaction.currentEntitlements` sweep also avoids any
    /// chance of triggering Apple sign-in prompts on developer builds with no
    /// signed-in Apple ID.
    func refreshStatus() async {
        guard Self.paywallEnabled else {
            isPurchased = true
            return
        }
        _ = await sweepAndApply()
    }

    /// One entitlement sweep, applied unless a newer refresh started while it
    /// ran; returned either way so a caller can answer from it.
    private func sweepAndApply() async -> EntitlementSweep {
        refreshGeneration += 1
        let generation = refreshGeneration
        let sweep = await entitlementSweep()
        if generation == refreshGeneration { apply(sweep) }
        return sweep
    }

    /// Writes one entitlement sweep's answer into the published state.
    private func apply(_ sweep: EntitlementSweep) {
        adoptStoreTimes(of: sweep)
        guard sweep.storeKitAnswered else {
            applyInconclusive()
            return
        }
        // Snapshot the REAL purchase state before any bypass widens it.
        // Everything after this point grants access; none of it constitutes a
        // purchase.
        hasPurchasedProduct = sweep.hasEntitlement
        hasActiveSubscription = sweep.subscriptionExpiry != nil
        subscriptionWillRenew = sweep.subscriptionWillRenew
        hasSubscriptionHistory = sweep.hasSubscriptionHistory
        isPurchased = sweep.hasEntitlement || hasActiveSubscription || hasBypassGrant
        UserDefaults.standard.set(sweep.hasEntitlement, forKey: Self.lastKnownPurchasedKey)
        Self.cacheSubscriptionExpiry(sweep.subscriptionExpiry)
    }

    /// StoreKit had nothing to say (signed out of Media & Purchases, another
    /// Apple ID, Family Sharing withdrawn). The last purchase it confirmed
    /// still stands — for this session as well as the next launch, or a buyer
    /// meets the undismissible gate — and so does the last subscription it
    /// confirmed, within its cached expiry. Every other route is re-derived
    /// now, so an ended trial still ends.
    private func applyInconclusive() {
        hasActiveSubscription = Self.cachedSubscriptionActive
        isPurchased = Self.lastConfirmedPurchase || hasActiveSubscription || hasBypassGrant
        debugLog("[StoreKit] entitlement sweep inconclusive — keeping last-known purchase state", level: .warning)
    }

    /// Saves the expiry of the subscription a sweep found, or forgets it when
    /// the sweep found none. Delete All My Data sweeps it with the rest of the
    /// app's defaults; the next sweep, at launch or on return to the
    /// foreground, writes it again.
    private static func cacheSubscriptionExpiry(_ expiry: Date?) {
        if let expiry {
            UserDefaults.standard.set(expiry, forKey: lastKnownSubscriptionExpiryKey)
        } else {
            UserDefaults.standard.removeObject(forKey: lastKnownSubscriptionExpiryKey)
        }
    }

    /// Whether the subscription StoreKit last confirmed is still within the
    /// expiry it confirmed, read against the anchor's high-water mark so
    /// winding the device clock back does not extend it.
    nonisolated private static var cachedSubscriptionActive: Bool {
        let expiry = UserDefaults.standard.object(forKey: lastKnownSubscriptionExpiryKey) as? Date
        let now = EntitlementAnchor.effectiveNow(EntitlementAnchor.cached(), wallClock: Date())
        return PaywallGatePolicy.cachedSubscriptionIsActive(expiry: expiry, now: now)
    }

    /// What the sweep's App Store dates prove: the trial start, and the
    /// latest time the App Store signed (`EntitlementAnchor.recordTrustedTime`).
    private func adoptStoreTimes(of sweep: EntitlementSweep) {
        if let trialStart = sweep.trialStart { adoptStoreTrialStart(trialStart) }
        if let signedAt = sweep.latestSignedAt { EntitlementAnchor.recordTrustedTime(signedAt, wallClock: Date()) }
    }

    /// The last purchase StoreKit confirmed on this device.
    private static var lastConfirmedPurchase: Bool {
        UserDefaults.standard.bool(forKey: lastKnownPurchasedKey)
    }

    // MARK: - Transaction Listener

    /// Listen for transaction updates (refunds, family sharing changes).
    private func listenForTransactions() -> Task<Void, Never> {
        Task.detached { [weak self] in
            for await result in Transaction.updates {
                await self?.finishVerifiedUpdate(result)
            }
        }
    }

    /// An unverified update is skipped rather than trusted.
    private func finishVerifiedUpdate(_ result: VerificationResult<StoreKit.Transaction>) async {
        do {
            let transaction = try checkVerified(result)
            await transaction.finish()
            debugLog("[StoreKit] transaction update \(transaction.productID) finished", level: .info)
            await refreshStatus()
        } catch {
            debugLog("[StoreKit] Unverified transaction update skipped: \(error)")
        }
    }

    // MARK: - Debug

    #if DEBUG
        private static let debugPurchasedKey = "debug_isPurchased"

        /// Bypass the paywall in debug builds for development testing.
        /// Persisted to UserDefaults so the flag survives app relaunches.
        func debugGrantAccess() {
            isPurchased = true
            UserDefaults.standard.set(true, forKey: Self.debugPurchasedKey)
        }

        /// Check for a persisted debug purchase flag. Called from refreshStatus()
        /// so the debug grant isn't overwritten by the StoreKit entitlement check.
        var hasDebugGrant: Bool {
            UserDefaults.standard.bool(forKey: Self.debugPurchasedKey)
        }
    #endif
}
