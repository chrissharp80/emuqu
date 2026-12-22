// The target heart-rate zones the Watch offers at Start.

import SwiftUI
import WatchKit

struct ZoneOption: Hashable, Identifiable {
    let value: Int    // 0 = no target
    let label: String
    var id: Int { value }

    /// The row value on the start screen: "Zone 3", or "No target". Built
    /// from `value`, not cut out of the translated `label`, whose separator
    /// differs by language (Spanish uses a colon).
    var shortLabel: String {
        value == 0 ? label : String(localized: "Zone \(value)")
    }
}

/// Plain numbered zones, as the iPhone's `HRZone` names them: zone 5 is not
/// a "VO₂ max" zone without lab-tested calibration, so naming the zones
/// Recovery … VO₂ max would claim more than the app knows.
let zoneOptions: [ZoneOption] = [ZoneOption(value: 0, label: String(localized: "No target"))]
    + (1 ... 5).map { ZoneOption(value: $0, label: String(localized: "Zone \($0)")) }
