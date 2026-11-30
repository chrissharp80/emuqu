import HealthKit

/// A name for where an Apple Health sample came from that never carries the
/// owner's name. A device writes under its own name ("Chris's Apple Watch"),
/// so a device source is named by its kind; an app writes under the app's
/// name ("Strava"), which is kept.
enum HealthSourceLabel {
    /// The kind of device for Apple's own sources (`com.apple.health…`),
    /// else the writing app's name.
    nonisolated static func nonPersonal(_ revision: HKSourceRevision) -> String {
        nonPersonal(bundleIdentifier: revision.source.bundleIdentifier, appName: revision.source.name, productType: revision.productType)
    }

    nonisolated static func nonPersonal(bundleIdentifier: String, appName: String, productType: String?) -> String {
        guard bundleIdentifier.isEmpty || bundleIdentifier.hasPrefix("com.apple.health") else { return appName }
        let product = productType ?? ""
        if product.hasPrefix("Watch") { return "Apple Watch" }
        if product.hasPrefix("iPhone") { return "iPhone" }
        return "Apple device"
    }
}
