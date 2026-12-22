// What the heart-rate-recovery card shows for a workout: readings, a capture
// in flight, or why there are none.

import Charts
import CoreLocation
import MapKit
import MessageUI
import SwiftUI

/// What the heart-rate-recovery card shows for a workout.
enum HRRCardState: Equatable {
    /// The workout's readings (possibly none, when the capture got no signal).
    case readings([HRRSample])
    /// This process's capture is running; it began at `stopDate`.
    case capturing(stopDate: Date)
    /// The capture read nothing and Apple Health did not answer.
    case healthUnanswered
    /// No readings, and no capture is running.
    case notCaptured

    /// Readings when the workout has them; otherwise where this process's
    /// capture stands. With no capture recorded here none can be running
    /// (captures live for the process), so it is not captured at once.
    static func resolve(samples: [HRRSample]?, capture: HRRCaptureState?) -> HRRCardState {
        if let samples { return .readings(samples) }
        switch capture {
        case .capturing(let stopDate)?: return .capturing(stopDate: stopDate)
        case .healthUnanswered?: return .healthUnanswered
        case .stored?, .notStored?, nil: return .notCaptured
        }
    }

    /// Whether the card has left the capturing state.
    var isFinished: Bool {
        if case .capturing = self { return false }
        return true
    }
}
