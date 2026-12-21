// The sports the Watch can start a workout as.

import SwiftUI
import WatchKit

struct SportOption: Hashable, Identifiable {
    let raw: String
    let label: String
    var id: String { raw }
}

let sportOptions: [SportOption] = [
    SportOption(raw: "run", label: String(localized: "Run")),
    SportOption(raw: "walk", label: String(localized: "Walk")),
    SportOption(raw: "bike", label: String(localized: "Ride")),
    SportOption(raw: "treadmill", label: String(localized: "Treadmill")),
    SportOption(raw: "indoor_bike", label: String(localized: "Indoor Ride"))
]
