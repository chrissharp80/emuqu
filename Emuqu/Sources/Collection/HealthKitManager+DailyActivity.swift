import Foundation
import HealthKit

// `DailyActivity` is nested on the manager, the type every caller names it
// through (`HealthKitManager.DailyActivity`);
// `VitalsHealthQueries.fetchDailyActivityAnswer` (one per day) and
// `activityAnswer(from:to:)` (one window) return it inside `DayActivityAnswer`.
extension HealthKitManager {
    struct DailyActivity: Identifiable, Equatable, Sendable {
        let date: Date
        let stepCount: Int
        let distanceMeters: Double
        let flightsClimbed: Int
        var id: Date { date }
    }

    /// One day of `VitalsHealthQueries.fetchDailyActivityAnswer`: its sums,
    /// or the day's start when Apple Health did not answer for it.
    enum DayActivityAnswer: Equatable, Sendable {
        case answered(DailyActivity)
        case unanswered(Date)

        var activity: DailyActivity? {
            if case let .answered(day) = self { return day }
            return nil
        }
    }
}
