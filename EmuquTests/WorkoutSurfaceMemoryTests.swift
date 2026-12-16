import CoreLocation
@testable import Emuqu
import XCTest

/// The surface remembered per start place: offered again for a start in the
/// same square or the next one, replaced by a new choice there, and sealed
/// in its own defaults suite here.
final class WorkoutSurfaceMemoryTests: XCTestCase {
    private var suiteName = ""
    private var defaults = UserDefaults.standard
    /// Plain JSON in and out, standing in for the app's key.
    private let passThrough = JSONFileSeal(seal: { $0 }, open: { $0 })

    override func setUp() {
        super.setUp()
        suiteName = "WorkoutSurfaceMemoryTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName) ?? .standard
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private var memory: WorkoutSurfaceMemory {
        WorkoutSurfaceMemory(defaults: defaults, seal: passThrough)
    }

    private let trailhead = CLLocationCoordinate2D(latitude: 47.4925, longitude: -121.7873)

    /// About `meters` north of `point`.
    private func north(of point: CLLocationCoordinate2D, meters: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: point.latitude + meters / 111_320, longitude: point.longitude)
    }

    func testASurfaceIsOfferedAgainForAStartAtThePlace() {
        memory.remember(.trail, at: trailhead)

        XCTAssertEqual(memory.surface(near: trailhead), .trail)
        XCTAssertEqual(memory.surface(near: north(of: trailhead, meters: 100)), .trail, "a start a short walk away is the same place")
    }

    func testAStartFarAwayIsOfferedNothing() {
        memory.remember(.trail, at: trailhead)

        XCTAssertNil(memory.surface(near: north(of: trailhead, meters: 5_000)))
    }

    func testANewChoiceAtThePlaceReplacesTheOldOne() {
        memory.remember(.trail, at: trailhead, on: Date(timeIntervalSince1970: 1_000))
        memory.remember(.grass, at: trailhead, on: Date(timeIntervalSince1970: 2_000))

        XCTAssertEqual(memory.surface(near: trailhead), .grass)
    }

    /// A start just across a square's edge is offered the latest choice made
    /// in a square next to it.
    func testTheLatestNeighbouringChoiceIsOfferedAcrossAnEdge() {
        let here = WorkoutSurfaceMemory.Cell(trailhead)
        let entries = [
            WorkoutSurfaceMemory.Entry(cell: .init(row: here.row + 1, column: here.column), surface: .road, chosenAt: Date(timeIntervalSince1970: 1_000)),
            WorkoutSurfaceMemory.Entry(cell: .init(row: here.row, column: here.column - 1), surface: .grass, chosenAt: Date(timeIntervalSince1970: 2_000)),
            WorkoutSurfaceMemory.Entry(cell: .init(row: here.row + 5, column: here.column), surface: .trail, chosenAt: Date(timeIntervalSince1970: 3_000))
        ]

        XCTAssertEqual(WorkoutSurfaceMemory.rememberedSurface(near: here, in: entries), .grass)
    }

    func testTheOldestPlacesGoPastTheLimit() {
        let entries = (0 ..< WorkoutSurfaceMemory.maximumPlaces).map {
            WorkoutSurfaceMemory.Entry(cell: .init(row: $0, column: 0), surface: .road, chosenAt: Date(timeIntervalSince1970: Double($0)))
        }

        let kept = WorkoutSurfaceMemory.remembering(.trail, in: .init(row: -10, column: 0), on: Date(timeIntervalSince1970: 10_000), entries: entries)

        XCTAssertEqual(kept.count, WorkoutSurfaceMemory.maximumPlaces)
        XCTAssertEqual(kept.first?.surface, .trail)
        XCTAssertFalse(kept.contains { $0.cell == .init(row: 0, column: 0) }, "the oldest choice went")
    }

    func testNothingStoredWhenItCannotBeSealed() {
        struct Locked: Error {}
        let locked = WorkoutSurfaceMemory(defaults: defaults, seal: JSONFileSeal(seal: { _ in throw Locked() }, open: { $0 }))

        locked.remember(.trail, at: trailhead)

        XCTAssertNil(defaults.data(forKey: WorkoutSurfaceMemory.defaultsKey))
    }

    // MARK: - Filling a workout's tags

    func testAnUnchosenSurfaceIsNotFilledOrRemembered() {
        memory.remember(.trail, at: trailhead)

        memory.rememberChoice(in: WorkoutEffortTags(packKg: 8), startingAt: trailhead)

        XCTAssertEqual(memory.surface(near: trailhead), .trail)
    }

    func testAChosenSurfaceIsRemembered() {
        memory.remember(.trail, at: trailhead)

        memory.rememberChoice(in: WorkoutEffortTags(surface: .road), startingAt: trailhead)

        XCTAssertEqual(memory.surface(near: trailhead), .road)
    }

    func testWithoutAStartPlaceNothingIsRemembered() {
        memory.rememberChoice(in: WorkoutEffortTags(surface: .road), startingAt: nil)

        XCTAssertNil(memory.surface(near: trailhead))
    }
}
