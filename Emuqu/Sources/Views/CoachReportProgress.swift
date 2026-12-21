// Where the post-summary coach report request stands.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

/// The post-summary coach report button's state, kept in
/// `FitnessSummaryCards.ReportShareState.coachReport`.
enum CoachReportProgress: Equatable {
    case idle
    case preparing
    /// The email draft was staged; `withPDF` is false when the PDF render
    /// failed and the draft carries only the summary.
    case staged(withPDF: Bool)
}
