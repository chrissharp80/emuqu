@testable import Emuqu
import XCTest

/// Section 18.3, "Heights from the person's own barometer walks".
final class VO2StreetHeightsTests: XCTestCase {
    private let metersPerDegree = VO2StreetHeights.metersPerDegree

    /// Points walking north from (36, -86) every 2 m, with height `height(north)`.
    private func walk(meters: Double, shift: Double = 0, east: Double = 0, height: (Double) -> Double) -> [VO2StreetHeights.Point] {
        stride(from: 0.0, through: meters, by: 2).map { north in
            VO2StreetHeights.Point(
                latitude: 36 + north / metersPerDegree, longitude: -86 + east / (metersPerDegree * cos(36 * .pi / 180)),
                meters: height(north) + shift
            )
        }
    }

    func testATrackOnTheMapTakesTheBarometerHeights() throws {
        let map = VO2StreetHeights().adding(walk(meters: 400) { $0 * 0.05 }, from: UUID())
        let track = walk(meters: 400) { _ in 999 }
        let heights = try XCTUnwrap(map.heights(latitudes: track.map(\.latitude), longitudes: track.map(\.longitude)))
        XCTAssertEqual(try XCTUnwrap(heights[100]), 200 * 0.05, accuracy: 0.3)
    }

    func testALaterWalkJoinsThePatchShiftedOntoIt() throws {
        let first = VO2StreetHeights().adding(walk(meters: 200) { $0 * 0.05 }, from: UUID())
        let longer = first.adding(walk(meters: 400, shift: -37) { $0 * 0.05 }, from: UUID())
        XCTAssertEqual(longer.patchCount, 1)
        let far = try XCTUnwrap(longer.nearest(36 + 380 / metersPerDegree, -86))
        XCTAssertEqual(far.meters, 380 * 0.05, accuracy: 0.3)
    }

    func testAFilledSquareKeepsItsFirstHeight() {
        let first = VO2StreetHeights().adding(walk(meters: 200) { _ in 10 }, from: UUID())
        let again = first.adding(walk(meters: 200, shift: 0) { $0 * 0.1 }, from: UUID())
        XCTAssertEqual(again.squares, first.squares)
        XCTAssertEqual(again.key, first.key)
    }

    func testAWalkSharingTooLittleStartsItsOwnPatch() {
        let first = VO2StreetHeights().adding(walk(meters: 200) { _ in 0 }, from: UUID())
        let apart = first.adding(walk(meters: 200, east: 500) { _ in 0 }, from: UUID())
        XCTAssertEqual(apart.patchCount, 2)
    }

    func testATrackMostlyOffTheMapKeepsItsOwnAltitude() {
        let map = VO2StreetHeights().adding(walk(meters: 100) { _ in 0 }, from: UUID())
        let track = walk(meters: 400) { _ in 0 }
        XCTAssertNil(map.heights(latitudes: track.map(\.latitude), longitudes: track.map(\.longitude)))
    }

    func testPointsTakeTheBarometerHeightAtEachGoodFix() {
        let trace = WorkoutSensorTrace(
            barometer: [.init(seconds: 0, meters: 0), .init(seconds: 10, meters: 5)],
            fixes: [
                .init(seconds: 4, latitude: 36, longitude: -86, horizontalAccuracy: 5, speed: 1, speedAccuracy: 0.2),
                .init(seconds: 6, latitude: 36, longitude: -86, horizontalAccuracy: 30, speed: 1, speedAccuracy: 0.2),
                .init(seconds: 20, latitude: 36, longitude: -86, horizontalAccuracy: 5, speed: 1, speedAccuracy: 0.2)
            ]
        )
        XCTAssertEqual(VO2StreetHeights.points(trace).map(\.meters), [2])
    }

    func testTheDigestIsStableAndSeesAChange() {
        XCTAssertEqual(VO2StreetHeights.digest([1, nil, 2]), VO2StreetHeights.digest([1, nil, 2]))
        XCTAssertNotEqual(VO2StreetHeights.digest([1, nil, 2]), VO2StreetHeights.digest([1, nil, 2.05]))
    }
}
