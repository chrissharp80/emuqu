// Trial and subscription timing: the high-water mark's lead and the renewal hold.

import Foundation

enum EntitlementConstants {
    /// How far the merged high-water mark may run ahead of the latest time
    /// this install can vouch for. Two honest devices' clocks differ by
    /// seconds; a day covers that with room to spare and bounds what one
    /// device's wrong clock can take from the trial on every other.
    static let maxHighWaterLead: TimeInterval = UnitConstants.secondsPerDay
    /// How long past a subscription's expiry access is held while the renewal
    /// has not reached the device: the phone was offline when the period
    /// ended, or the launch gate runs before the entitlement sweep that
    /// brings the new period in. A subscription StoreKit says will not renew
    /// is not held (`PaywallGatePolicy.awaitsRenewal`); one that does not
    /// renew loses access within this window.
    static let renewalHold: TimeInterval = 3 * UnitConstants.secondsPerDay
}
