import Foundation
import os

/// When Apple's on-device model will take this app's requests again, after
/// it rate limited the app (`LanguageModelError.rateLimited`).
///
/// A request sent before then fails at once and, by developers' reports,
/// keeps the lockout going, so none is sent: the app answers what it can
/// from its own records and says when to ask again. Apple gives a reset
/// time when it knows one (`RateLimited.resetDate`); without one the pause
/// is `assumedPause`, since Apple publishes no length and developers report
/// minutes.
enum AppleModelPause {
    /// The pause assumed when Apple gives no reset time.
    static let assumedPause: TimeInterval = 120

    private static let end = OSAllocatedUnfairLock<Date?>(initialState: nil)

    /// Starts a pause that ends at `resetDate`, or `assumedPause` from `now`
    /// when Apple gave none, and returns its end.
    @discardableResult
    static func begin(resetDate: Date?, now: Date = Date()) -> Date {
        let until = max(resetDate ?? now.addingTimeInterval(assumedPause), now)
        end.withLock { $0 = until }
        return until
    }

    /// The end of the pause under way, or nil when there is none.
    static func pausedUntil(now: Date = Date()) -> Date? {
        end.withLock { until in
            guard let current = until, current > now else {
                until = nil
                return nil
            }
            return current
        }
    }

    /// Ends the pause. Tests use it.
    static func clear() {
        end.withLock { $0 = nil }
    }
}
