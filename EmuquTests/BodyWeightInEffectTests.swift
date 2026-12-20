@testable import Emuqu
import Foundation
import XCTest

/// The weight a workout's calories are saved at: the Settings weight when the
/// user set one, otherwise Apple Health's history at the date, and none when
/// Apple Health was needed and did not answer.
@MainActor
final class BodyWeightInEffectTests: XCTestCase {
    private func day(_ n: Double) -> Date { Date(timeIntervalSince1970: 1_760_000_000 + n * 86_400) }

    private func reading(_ n: Double, _ kg: Double) -> VO2DatedValue { VO2DatedValue(date: day(n), value: kg) }

    /// With a Settings weight, Apple Health's readings are not used, answered
    /// or not, and the weight changes on the day a new value was noticed.
    func testTheSettingsWeightWinsWhenTheUserSetOne() {
        let settings = [VO2DatedValue(date: .distantPast, value: 80), reading(10, 78)]
        let health = [reading(5, 90), reading(11, 91)]
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(3), settings: settings, appleHealth: health), 80)
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(12), settings: settings, appleHealth: health), 78)
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(12), settings: settings, appleHealth: nil), 78)
    }

    /// Without one, the Apple Health weight in effect on the workout's date:
    /// the median of the 14 days before it, else the latest earlier reading.
    func testAppleHealthHistoryAtTheDateIsUsedWithoutASettingsWeight() {
        let health = [reading(1, 90), reading(2, 92), reading(3, 94), reading(20, 85)]
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(10), settings: [], appleHealth: health), 92)
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(40), settings: [], appleHealth: health), 85)
    }

    /// An unanswered Apple Health read saves no weight, so no energy; an
    /// answer of none uses the population baseline.
    func testAnUnansweredReadSavesNoWeightAndAnEmptyAnswerTheBaseline() {
        XCTAssertNil(BodyWeightInEffect.savedWeight(on: day(10), settings: [], appleHealth: nil))
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(10), settings: [], appleHealth: []), BodyWeightInEffect.populationBaselineKg)
        XCTAssertEqual(BodyWeightInEffect.savedWeight(on: day(0), settings: [], appleHealth: [reading(5, 90)]), BodyWeightInEffect.populationBaselineKg)
    }
}
