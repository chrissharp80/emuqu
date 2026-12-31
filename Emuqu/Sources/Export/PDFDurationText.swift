// Elapsed time on the PDF pages in the app's language.

import CoreGraphics
import Foundation
import UIKit

/// Elapsed time on the PDF pages in the app's language ("12 min 5 s" and its
/// translations), rather than a hard-coded "12m 5s".
enum PDFDurationText {
    static func minutesSeconds(_ seconds: Int) -> String {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar.current
        calendar.locale = LanguageManager.appLocale
        formatter.calendar = calendar
        formatter.allowedUnits = seconds >= 60 ? [.minute, .second] : [.second]
        formatter.unitsStyle = .abbreviated
        formatter.zeroFormattingBehavior = .dropLeading
        return formatter.string(from: TimeInterval(max(0, seconds))) ?? "\(max(0, seconds) / 60):\(String(format: "%02d", max(0, seconds) % 60))"
    }
}
