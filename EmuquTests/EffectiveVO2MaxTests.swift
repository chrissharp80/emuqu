@testable import Emuqu
import Foundation
import XCTest

/// The one rule every VO2max reader follows, and the move of the retired
/// Settings override into the estimate.
@MainActor
final class EffectiveVO2MaxTests: XCTestCase {
    private func app(_ value: Double, _ stage: VO2LatestEstimate.Stage) -> VO2LatestEstimate.Reading {
        VO2LatestEstimate.Reading(vo2Max: value, stage: stage)
    }

    func testAnEstablishedAppEstimateWinsOverAppleHealth() {
        XCTAssertEqual(EffectiveVO2Max.resolve(app: app(48, .established), appleHealth: 41),
                       EffectiveVO2Max.Value(vo2Max: 48, source: .appEstimate))
    }

    func testAppleHealthStandsInWhileTheAppIsStartingOrLearning() {
        for stage in [VO2LatestEstimate.Stage.starting, .learning] {
            XCTAssertEqual(EffectiveVO2Max.resolve(app: app(45, stage), appleHealth: 41),
                           EffectiveVO2Max.Value(vo2Max: 41, source: .appleHealth), "\(stage)")
        }
    }

    func testTheStartingValueIsUsedWithNoAppleHealthEstimate() {
        XCTAssertEqual(EffectiveVO2Max.resolve(app: app(45, .learning), appleHealth: nil),
                       EffectiveVO2Max.Value(vo2Max: 45, source: .appStartingEstimate))
    }

    func testAHiddenEstimateGivesNoVO2MaxEvenWithAppleHealth() {
        XCTAssertNil(EffectiveVO2Max.resolve(app: app(0, .hidden), appleHealth: 41))
    }

    func testAppleHealthAloneIsUsedBeforeTheAppHasAnyEstimate() {
        XCTAssertEqual(EffectiveVO2Max.resolve(app: nil, appleHealth: 41)?.source, .appleHealth)
        XCTAssertNil(EffectiveVO2Max.resolve(app: nil, appleHealth: nil))
    }

    func testTheStagesMapFromTheCardsStages() {
        XCTAssertEqual(VO2LatestEstimate.Stage(.anchoredByLabTest(Date())), .established)
        XCTAssertEqual(VO2LatestEstimate.Stage(.anchoredByRampTest(Date())), .established)
        XCTAssertEqual(VO2LatestEstimate.Stage(.estimated), .established)
        XCTAssertEqual(VO2LatestEstimate.Stage(.startingEstimate), .starting)
        XCTAssertEqual(VO2LatestEstimate.Stage(.hiddenForMedication), .hidden)
    }

    func testAnOverrideBecomesALabTestAnchor() {
        var estimate = VO2MaxEstimateSettings()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(VO2MaxCoordinator.movingOverride(52.5, into: &estimate, now: now))
        XCTAssertEqual(estimate.anchors.count, 1)
        XCTAssertEqual(estimate.anchors.first?.kind, .labTreadmill(vo2max: 52.5))
        XCTAssertEqual(estimate.anchors.first?.date, now)
    }

    func testNoOverrideMovesNothing() {
        var estimate = VO2MaxEstimateSettings()
        XCTAssertFalse(VO2MaxCoordinator.movingOverride(nil, into: &estimate, now: Date()))
        XCTAssertFalse(VO2MaxCoordinator.movingOverride(0, into: &estimate, now: Date()))
        XCTAssertTrue(estimate.anchors.isEmpty)
    }
}
