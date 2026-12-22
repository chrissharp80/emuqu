// One read of what StoreKit holds: the lifetime unlock, an active or lapsed monthly
// subscription and whether it renews, the earlier trial, each transaction verified
// before it counts.

import StoreKit
import SwiftUI

@MainActor
extension StoreKitManager {
    /// `storeKitAnswered` tracks whether StoreKit actually
    /// answered. An EMPTY sweep is ambiguous: it means "never purchased" AND
    /// it means "offline / signed out of the Apple ID / StoreKit
    /// unreachable". `refreshStatus` keeps the last confirmed purchase when it is.
    ///
    /// `trialStart` is the purchase date of the earlier free trial product,
    /// when this Apple ID has one: that trial's clock as the App Store
    /// recorded it. `subscriptionExpiry` is the latest expiry of a monthly
    /// subscription that grants access now, its free month included.
    func entitlementSweep() async -> EntitlementSweep {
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
    struct EntitlementSweep {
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

    nonisolated func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case let .unverified(_, error):
            throw error
        case let .verified(value):
            return value
        }
    }
}
