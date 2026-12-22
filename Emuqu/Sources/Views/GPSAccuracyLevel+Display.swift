// How each GPS accuracy level looks on the Get Me Back screen: colour, icon, arrow
// opacity and fuzz, and its label.

import CoreLocation
import SwiftUI
import UIKit

/// How each accuracy level looks on this screen. An extension of the tested
/// `GPSAccuracyLevel` itself rather than a private copy of its cases.
extension GPSAccuracyLevel {
    var color: Color {
        switch self {
        case .good: return .green
        case .ok: return .yellow
        case .poor: return .orange
        case .waiting: return .red
        }
    }

    var icon: String {
        switch self {
        case .good: return "location.fill"
        case .ok: return "location"
        case .poor: return "location.slash"
        case .waiting: return "antenna.radiowaves.left.and.right.slash"
        }
    }

    var arrowOpacity: Double {
        switch self {
        case .good: return 1.0
        case .ok: return 0.85
        case .poor: return 0.6
        case .waiting: return 0
        }
    }

    var fuzzRadius: CGFloat {
        switch self {
        case .good: return 0
        case .ok: return 1.5
        case .poor: return 5
        case .waiting: return 10
        }
    }

    func label(meters: Double?) -> String {
        // `.waiting` never interpolates a distance, so nothing is converted
        // for it. See `GPSAccuracyLevel.displayMetres`.
        guard let m = GPSAccuracyLevel.displayMetres(meters) else {
            return String(localized: "GPS waiting for a better fix…", bundle: LanguageManager.appBundle)
        }
        switch self {
        case .good: return String(localized: "GPS strong (±\(m)m)", bundle: LanguageManager.appBundle)
        case .ok: return String(localized: "GPS ok (±\(m)m)", bundle: LanguageManager.appBundle)
        case .poor: return String(localized: "GPS poor (±\(m)m) — interpret with care", bundle: LanguageManager.appBundle)
        case .waiting: return String(localized: "GPS waiting for a better fix…", bundle: LanguageManager.appBundle)
        }
    }
}
