// Which heart rate the Watch shows: the strap it reads directly while that is
// fresh, else the one the iPhone pushes.

import Foundation
import os
import WatchKit

extension WatchSessionManager {
    /// Which source `displayedHeartRate` currently reads.
    enum DisplayedHRSource { case directStrap, iPhoneRelay, none }

    var displayedHRSource: DisplayedHRSource {
        if directStrapIsFresh, directStrapHeartRate != nil { return .directStrap }
        if heartRate != nil { return .iPhoneRelay }
        return .none
    }

    /// What the live screen shows as HR — direct strap when fresh, iPhone
    /// relay otherwise. `heartRate` stays the iPhone-pushed value.
    var displayedHeartRate: Int? {
        switch displayedHRSource {
        case .directStrap: return directStrapHeartRate
        case .iPhoneRelay, .none: return heartRate
        }
    }

    /// The iPhone's percent-of-max, only while the number on screen is the
    /// iPhone's own heart rate. A fresh direct-strap reading is a different
    /// source at a different moment, so the iPhone's percentage would colour
    /// and label a number it was not computed from.
    var displayedPercentOfMax: Int? {
        displayedHRSource == .iPhoneRelay ? hrPercentOfMax : nil
    }

    /// Pushed by `WatchStrapConnector` on every Heart Rate Measurement
    /// notification from a Watch-paired strap. Updates the displayed-HR
    /// source state — actual relay back to the iPhone happens in the
    /// connector itself (it has the WCSession and the RR list).
    ///
    /// Nothing else may change when the strap goes quiet, so the reading is
    /// marked stale `directStrapFreshness` after it arrives, which re-renders
    /// the screen; a newer reading reschedules that.
    @MainActor
    func applyDirectStrapHR(_ bpm: Int) {
        directStrapHeartRate = bpm
        directStrapIsFresh = true
        directStrapExpiryTask?.cancel()
        directStrapExpiryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(Self.directStrapFreshness))
            } catch {
                return
            }
            self?.directStrapIsFresh = false
        }
    }
}
