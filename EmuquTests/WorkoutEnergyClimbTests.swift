@testable import Emuqu
import XCTest

/// A workout saved with its energy counts the climb (the ACSM vertical
/// term), and every calorie figure reads the saved number.
@MainActor
final class WorkoutEnergyClimbTests: XCTestCase {
    private func metadata(sport: Sport, gain: Double?, mets: Double = 5) -> WorkoutMetadata {
        WorkoutMetadata(
            sport: sport, elevationGainMeters: gain,
            samples: (1 ... 600).map { WorkoutSample(offsetSec: $0, mets: mets) }
        )
    }

    /// 100 m walking at 70 kg: 1.8 mL/kg/m x 70 kg x 100 m / 200 mL per kcal.
    func testAWalkClimbCostsTheACSMWalkingTerm() {
        XCTAssertEqual(WorkoutEnergy.climbKilocalories(sport: .walk, elevationGainMeters: 100, bodyWeightKg: 70), 1.8 * 70 * 100 / 200, accuracy: 1e-9)
        XCTAssertEqual(WorkoutEnergy.climbKilocalories(sport: .hike, elevationGainMeters: 100, bodyWeightKg: 70), 63, accuracy: 1e-9)
    }

    /// Running's vertical term is half walking's: 0.9 mL/kg per meter.
    func testARunClimbCostsTheACSMRunningTerm() {
        XCTAssertEqual(WorkoutEnergy.climbKilocalories(sport: .run, elevationGainMeters: 100, bodyWeightKg: 70), 0.9 * 70 * 100 / 200, accuracy: 1e-9)
        XCTAssertEqual(WorkoutEnergy.climbKilocalories(sport: .trailRun, elevationGainMeters: 100, bodyWeightKg: 70), 31.5, accuracy: 1e-9)
    }

    func testNoClimbTermWithoutAMeasuredGainOrForTreadmillWheeledAndRowingSports() {
        XCTAssertEqual(WorkoutEnergy.climbKilocalories(sport: .walk, elevationGainMeters: nil, bodyWeightKg: 70), 0)
        XCTAssertEqual(WorkoutEnergy.climbKilocalories(sport: .walk, elevationGainMeters: 0, bodyWeightKg: 70), 0)
        for sport in [Sport.treadmill, .bike, .indoorBike, .airBike, .row, .crossFit] {
            XCTAssertEqual(WorkoutEnergy.climbKilocalories(sport: sport, elevationGainMeters: 300, bodyWeightKg: 70), 0, "\(sport)")
        }
    }

    /// The saved figure is the level METs energy plus the climb, both at the
    /// weight given.
    func testTheSavedEnergyAddsTheClimbToTheMETs() throws {
        let walk = metadata(sport: .walk, gain: 100)
        let level = try XCTUnwrap(WorkoutEnergy.activeKilocalories(samples: walk.samples ?? [], bodyWeightKg: 80))
        let saved = try XCTUnwrap(WorkoutEnergy.savedKilocalories(of: walk, bodyWeightKg: 80))
        XCTAssertEqual(saved, level + 1.8 * 80 * 100 / 200, accuracy: 1e-9)
        XCTAssertNil(WorkoutEnergy.savedKilocalories(of: WorkoutMetadata(sport: .walk, elevationGainMeters: 100), bodyWeightKg: 80))
    }

    /// A workout saved with its energy shows that figure whatever the
    /// Settings weight is now; one saved without it keeps the METs at the
    /// Settings weight, with no climb.
    func testTheSavedEnergyIsReadAndAWorkoutSavedWithoutItIsUnchanged() throws {
        var saved = metadata(sport: .walk, gain: 100)
        saved.activeKilocalories = 321
        XCTAssertEqual(WorkoutEnergy.activeKilocalories(of: saved, settingsWeightKg: 50), 321)
        let older = metadata(sport: .walk, gain: 100)
        let expected = try XCTUnwrap(WorkoutEnergy.activeKilocalories(samples: older.samples ?? [], bodyWeightKg: 50))
        XCTAssertEqual(try XCTUnwrap(WorkoutEnergy.activeKilocalories(of: older, settingsWeightKg: 50)), expected, accuracy: 1e-9)
    }

    /// Apple Health's per-tick Active Energy adds up to the saved figure.
    func testTheHealthTicksAddUpToTheSavedEnergy() throws {
        var walk = metadata(sport: .walk, gain: 120)
        let saved = try XCTUnwrap(WorkoutEnergy.savedKilocalories(of: walk, bodyWeightKg: 72))
        walk.activeKilocalories = saved
        let scale = WorkoutEnergy.perTickScaleKg(for: walk, settingsWeightKg: 90)
        let ticks = try XCTUnwrap(WorkoutEnergy.activeKilocalories(samples: walk.samples ?? [], bodyWeightKg: scale))
        XCTAssertEqual(ticks, saved, accuracy: 1e-6)
        XCTAssertEqual(WorkoutEnergy.perTickScaleKg(for: metadata(sport: .walk, gain: 120), settingsWeightKg: 90), 90)
    }

    /// The saved figure survives the archive's encoding, and a workout stored
    /// before it existed decodes without one.
    func testTheSavedEnergyRoundTripsAndOlderWorkoutsDecodeWithoutIt() throws {
        var walk = metadata(sport: .walk, gain: 50)
        walk.activeKilocalories = 210
        let decoded = try JSONDecoder().decode(WorkoutMetadata.self, from: JSONEncoder().encode(walk))
        XCTAssertEqual(decoded.activeKilocalories, 210)
        let older = try JSONDecoder().decode(WorkoutMetadata.self, from: JSONEncoder().encode(metadata(sport: .walk, gain: 50)))
        XCTAssertNil(older.activeKilocalories)
    }
}
