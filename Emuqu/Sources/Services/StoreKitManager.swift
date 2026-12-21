import StoreKit
import SwiftUI

/// Manages StoreKit 2 in-app purchase for Emuqu.
/// Listens for transaction updates, verifies entitlements, and exposes
/// reactive state that views can observe.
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
    nonisolated private static let lastKnownTestFlightKey = "storekit.lastKnownTestFlight"
    /// Set when Apple has verified this install as an Xcode build. See
    /// `isDeveloperInstall`.
    nonisolated private static let verifiedXcodeInstallKey = "storekit.verifiedXcodeInstall"
    /// Set when Apple has verified this install as an App Store (production)
    /// build. See `isGrandfatheredBetaTester`.
    nonisolated private static let verifiedProductionInstallKey = "storekit.verifiedProductionInstall"

    // MARK: - Private

    @ObservationIgnored private var transactionListener: Task<Void, Never>?
    /// The AppTransaction lookup started at boot, kept so a scene activation
    /// can retry an offline answer (`appTransactionSceneBecameActive`).
    @ObservationIgnored private var appTransactionRetry: AppTransactionRetry?
    /// The synced settings: the trial clock's fallback start, and where the
    /// App Store's trial start is mirrored.
    private let settingsManager: SettingsManager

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

    /// Post-first-frame StoreKit initialisation.
    /// Kept idempotent — second call short-circuits on the listener
    /// already being installed. Called from `RootView.task` after the
    /// first frame paints, so the StoreKit framework is touched off the
    /// launch critical path.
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
        guard transactionListener == nil else { return }
        guard Self.paywallEnabled else { return }
        let now = Date()
        Task {
            await Task.detached(priority: .utility) { _ = EntitlementAnchor.resolve(wallClock: now) }.value
            migrateLegacyTestFlightFlag(now: now)
        }
        transactionListener = listenForTransactions()
        Task { await refreshStatus() }
        // Background `AppTransaction` check — records an Xcode install off
        // the splash path. See `recordVerifiedEnvironment`.
        verifyAppTransactionInBackground()
    }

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

    /// `storeKitAnswered` tracks whether StoreKit actually
    /// answered. An EMPTY sweep is ambiguous: it means "never purchased" AND
    /// it means "offline / signed out of the Apple ID / StoreKit
    /// unreachable". `refreshStatus` keeps the last confirmed purchase when it is.
    ///
    /// `trialStart` is the purchase date of the earlier free trial product,
    /// when this Apple ID has one: that trial's clock as the App Store
    /// recorded it. `subscriptionExpiry` is the latest expiry of a monthly
    /// subscription that grants access now, its free month included.
    private func entitlementSweep() async -> EntitlementSweep {
        // Against the anchor's high-water mark, as the cached expiry is, so
        // winding the device clock back does not bring an ended period back.
        let now = EntitlementAnchor.effectiveNow(EntitlementAnchor.cached(), wallClock: Date())
        var sweep = await currentEntitlementsSweep(now: now)
        // A refunded purchase or a lapsed subscription leaves
        // `currentEntitlements`, so that Apple ID would look exactly like
        // someone StoreKit cannot reach. The latest transaction of either
        // product tells the two apart: StoreKit knows this Apple ID paid, and
        // the entitlement is gone.
        if !sweep.storeKitAnswered, await Transaction.latest(for: Self.productId) != nil {
            sweep.storeKitAnswered = true
        }
        await noteLatestSubscription(into: &sweep, now: now)
        return sweep
    }

    /// What `Transaction.currentEntitlements` holds: the lifetime unlock, an
    /// active subscription, the earlier trial's start.
    private func currentEntitlementsSweep(now: Date) async -> EntitlementSweep {
        var sweep = EntitlementSweep()
        for await result in Transaction.currentEntitlements {
            sweep.storeKitAnswered = true
            sweep.hasEntitlement = sweep.hasEntitlement || grantsEntitlement(result)
            sweep.noteSubscription(activeSubscriptionExpiry(result, now: now))
            sweep.trialStart = sweep.trialStart ?? trialStartDate(result)
            sweep.noteSigned(result)
        }
        return sweep
    }

    /// The monthly product's latest transaction, active or ended: whether
    /// this Apple ID ever subscribed, whether the subscription renews, and an
    /// ended period still awaiting a renewal the device has not received.
    private func noteLatestSubscription(into sweep: inout EntitlementSweep, now: Date) async {
        guard let latest = await Transaction.latest(for: Self.monthlyProductId) else { return }
        sweep.storeKitAnswered = true
        sweep.hasSubscriptionHistory = true
        let willAutoRenew = await Self.willAutoRenew(latest)
        sweep.subscriptionWillRenew = willAutoRenew
        if sweep.subscriptionExpiry == nil {
            sweep.subscriptionExpiry = Self.awaitingRenewalExpiry(latest, willAutoRenew: willAutoRenew, now: now)
        }
    }

    /// Whether StoreKit says the subscription `latest` belongs to is set to
    /// renew. False when it cannot say.
    nonisolated private static func willAutoRenew(_ latest: VerificationResult<StoreKit.Transaction>) async -> Bool {
        guard case let .verified(transaction) = latest,
              let status = await transaction.subscriptionStatus,
              case let .verified(renewal) = status.renewalInfo
        else { return false }
        return renewal.willAutoRenew
    }

    /// The expiry of a monthly subscription whose period has ended on this
    /// device while StoreKit says it is set to renew, within
    /// `EntitlementConstants.renewalHold` of that expiry; nil otherwise. A phone
    /// offline when the period ended holds the old transaction and no
    /// renewal, so without this a paying subscriber meets the paywall until
    /// they are back online. One that was cancelled is not held.
    nonisolated private static func awaitingRenewalExpiry(
        _ latest: VerificationResult<StoreKit.Transaction>, willAutoRenew: Bool, now: Date
    ) -> Date? {
        guard case let .verified(transaction) = latest,
              transaction.revocationDate == nil,
              let expiry = transaction.expirationDate,
              PaywallGatePolicy.awaitsRenewal(expiry: expiry, willAutoRenew: willAutoRenew, now: now)
        else { return nil }
        return expiry
    }

    /// One entitlement check's answer. See `entitlementSweep`.
    private struct EntitlementSweep {
        var hasEntitlement = false
        var storeKitAnswered = false
        var trialStart: Date?
        var subscriptionExpiry: Date?
        /// StoreKit holds a monthly transaction for this Apple ID, active or not.
        var hasSubscriptionHistory = false
        /// StoreKit says the subscription is set to renew.
        var subscriptionWillRenew = false

        mutating func noteSubscription(_ expiry: Date?) {
            guard let expiry else { return }
            subscriptionExpiry = max(subscriptionExpiry ?? expiry, expiry)
        }
        /// The latest time the App Store signed a verified transaction of
        /// the sweep: a moment real time has reached
        /// (`EntitlementAnchor.recordTrustedTime`).
        var latestSignedAt: Date?

        mutating func noteSigned(_ result: VerificationResult<StoreKit.Transaction>) {
            guard case let .verified(transaction) = result else { return }
            latestSignedAt = max(latestSignedAt ?? transaction.signedDate, transaction.signedDate)
        }
    }

    private func trialStartDate(_ result: VerificationResult<StoreKit.Transaction>) -> Date? {
        guard case let .verified(transaction) = result, transaction.productID == Self.trialProductId else { return nil }
        return transaction.purchaseDate
    }

    /// A revoked transaction, a different product, or an unverified payload all
    /// count as "no entitlement from this one".
    private func grantsEntitlement(_ result: VerificationResult<StoreKit.Transaction>) -> Bool {
        do {
            let transaction = try checkVerified(result)
            return transaction.productID == Self.productId && transaction.revocationDate == nil
        } catch {
            debugLog("[StoreKit] Unverified transaction skipped: \(error)")
            return false
        }
    }

    /// Until when a verified, unrevoked monthly subscription in
    /// `currentEntitlements` grants access as far as the cache can tell: its
    /// expiry, or now when Apple's billing grace period keeps it past that
    /// expiry (the cache then holds it for `EntitlementConstants.renewalHold`).
    /// Nil for anything else. `currentEntitlements` holds only subscriptions
    /// that grant access, so being there is the answer.
    private func activeSubscriptionExpiry(_ result: VerificationResult<StoreKit.Transaction>, now: Date) -> Date? {
        guard case let .verified(transaction) = result,
              transaction.productID == Self.monthlyProductId,
              transaction.revocationDate == nil
        else { return nil }
        guard let expiry = transaction.expirationDate, expiry > now else { return now }
        return expiry
    }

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
    private var hasBypassGrant: Bool {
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
            await refreshStatus()
        } catch {
            debugLog("[StoreKit] Unverified transaction update skipped: \(error)")
        }
    }

    // MARK: - Trial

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

    /// What a verified environment says about the beta-tester route: true for
    /// production, false for sandbox and Xcode, nil for an environment this
    /// build does not know.
    nonisolated static func verifiedProductionInstall(for environment: AppStore.Environment) -> Bool? {
        switch environment {
        case .production: true
        case .sandbox, .xcode: false
        default: nil
        }
    }

    /// What a verified environment says about the developer-install route:
    /// true for Xcode, false for production, nil for no change. Sandbox
    /// (TestFlight and App Review alike) is nil: it grants nothing, so a
    /// reviewer meets the paywall a customer meets. No API tells a reviewer
    /// from a tester, and the beta cohort is already anchored.
    nonisolated static func verifiedXcodeInstall(for environment: AppStore.Environment) -> Bool? {
        switch environment {
        case .xcode: true
        case .production: false
        default: nil
        }
    }

    /// Only a build that can be on the store looks the install up. A Debug
    /// build is already a developer install (`isDebugBuild`), which the
    /// lookup could grant nothing more, and on a simulator with no Apple
    /// Account the lookup's sign-in alert takes the app out of the foreground.
    nonisolated static var looksUpAppTransaction: Bool { !isDebugBuild }

    /// Looks the install up at boot; an offline answer retries on a system
    /// event (`AppTransactionRetry`), so a grandfathered tester offline at
    /// launch is let in once the network is back. A verified environment can
    /// open a route the launch gate could not see yet, so the entitlement is
    /// refreshed after it and the `isPurchased` flip takes down the paywall.
    private func verifyAppTransactionInBackground() {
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
    nonisolated private static var isDebugBuild: Bool {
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
        private var hasDebugGrant: Bool {
            UserDefaults.standard.bool(forKey: Self.debugPurchasedKey)
        }
    #endif

    // MARK: - Verification

    nonisolated private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case let .unverified(_, error):
            throw error
        case let .verified(value):
            return value
        }
    }
}
