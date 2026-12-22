@testable import Emuqu
import Foundation
import XCTest

/// The weight a workout's calories are saved at: the Settings weight when the
/// user set one, otherwise Apple Health's history at the date, and none when
/// Apple Health was needed and did not answer; and whether that weight rests
/// on Apple Health.
@MainActor
final class BodyWeightInEffectTests: XCTestCase {
    private func day(_ n: Double) -> Date { Date(timeIntervalSince1970: 1_760_000_000 + n * 86_400) }

    private func reading(_ n: Double, _ kg: Double) -> VO2DatedValue { VO2DatedValue(date: day(n), value: kg) }

    private func typed(_ date: Date, _ kg: Double, fromAppleHealth: Bool? = false) -> VO2SettingsWeight {
        VO2SettingsWeight(date: date, value: kg, filledFromAppleHealth: fromAppleHealth)
    }

    /// With a Settings weight, Apple Health's readings are not used, answered
    /// or not, and the weight changes on the day a new value was noticed.
    func testTheSettingsWeightWinsWhenTheUserSetOne() {
        let settings = [typed(.distantPast, 80), typed(day(10), 78)]
        let health = [reading(5, 90), reading(11, 91)]
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(3), settings: settings, appleHealth: health), .init(kg: 80, restsOnAppleHealth: false))
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(12), settings: settings, appleHealth: health)?.kg, 78)
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(12), settings: settings, appleHealth: nil)?.kg, 78)
    }

    /// Without one, the Apple Health weight in effect on the workout's date:
    /// the median of the 14 days before it, else the latest earlier reading.
    func testAppleHealthHistoryAtTheDateIsUsedWithoutASettingsWeight() {
        let health = [reading(1, 90), reading(2, 92), reading(3, 94), reading(20, 85)]
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(10), settings: [], appleHealth: health), .init(kg: 92, restsOnAppleHealth: true))
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(40), settings: [], appleHealth: health)?.kg, 85)
    }

    /// An unanswered Apple Health read saves no weight, so no energy; an
    /// answer of none uses the population baseline, which rests on nothing
    /// Apple Health gave.
    func testAnUnansweredReadSavesNoWeightAndAnEmptyAnswerTheBaseline() {
        let baseline = BodyWeightInEffect.SavedWeight(kg: BodyWeightInEffect.populationBaselineKg, restsOnAppleHealth: false)
        XCTAssertNil(BodyWeightInEffect.savedWeight(on: day(10), settings: [], appleHealth: nil))
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(10), settings: [], appleHealth: []), baseline)
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(0), settings: [], appleHealth: [reading(5, 90)]), baseline)
    }

    /// A Settings weight rests on Apple Health when one it is taken from was
    /// filled from Apple Health, or dated before that was recorded; a weight
    /// filled from Apple Health that a typed one has replaced does not count.
    func testASettingsWeightRestsOnAppleHealthWhenOneItIsTakenFromMayBeAppleHealths() {
        let settings = [typed(.distantPast, 80, fromAppleHealth: true), typed(day(30), 78)]
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(3), settings: settings, appleHealth: nil)?.restsOnAppleHealth, true)
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(31), settings: settings, appleHealth: nil)?.restsOnAppleHealth, false)
        let unrecorded = [typed(.distantPast, 80, fromAppleHealth: nil)]
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(3), settings: unrecorded, appleHealth: nil)?.restsOnAppleHealth, true)
    }
}
