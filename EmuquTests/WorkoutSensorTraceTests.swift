import CoreLocation
@testable import Emuqu
import XCTest

/// The sensor trace saved with a GPS workout: its compact storage, how it is
/// built from the recorder's raw readings, and the fields it adds to
/// `WorkoutMetadata` and the crash backup.
final class WorkoutSensorTraceTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    /// Values already on the storage grid (1e-6 degree, 0.01 s, m and m/s).
    private func gridTrace() -> WorkoutSensorTrace {
        WorkoutSensorTrace(
            barometer: [
                .init(seconds: 0.5, meters: 0),
                .init(seconds: 1.5, meters: 0.25),
                .init(seconds: 2.75, meters: -1.5)
            ],
            fixes: [
                .init(seconds: 0, latitude: 47.123456, longitude: -121.654321, horizontalAccuracy: 4.5, speed: 1.25, speedAccuracy: 0.3),
                .init(seconds: 1.01, latitude: 47.123466, longitude: -121.654301, horizontalAccuracy: 4.75, speed: -1, speedAccuracy: -1),
                .init(seconds: 2.02, latitude: 47.12348, longitude: -121.65428, horizontalAccuracy: 5, speed: 1.31, speedAccuracy: 0.28)
            ]
        )
    }

    private func roundTripped(_ trace: WorkoutSensorTrace) throws -> WorkoutSensorTrace {
        try JSONDecoder().decode(WorkoutSensorTrace.self, from: JSONEncoder().encode(trace))
    }

    // MARK: - Compact storage

    func testATraceOnTheStorageGridSurvivesARoundTrip() throws {
        XCTAssertEqual(try roundTripped(gridTrace()), gridTrace())
    }

    func testValuesAreRoundedToWhatTheSensorResolves() throws {
        let trace = WorkoutSensorTrace(
            barometer: [.init(seconds: 1.234_9, meters: 10.005_1)],
            fixes: [.init(seconds: 3.333_3, latitude: 47.123_456_7, longitude: 8.000_000_4, horizontalAccuracy: 3.141_59, speed: 2.718_28, speedAccuracy: 0.123_4)]
        )
        let read = try roundTripped(trace)
        let fix = try XCTUnwrap(read.fixes.first)
        XCTAssertEqual(fix.seconds, 3.33, accuracy: 1e-9)
        XCTAssertEqual(fix.latitude, 47.123457, accuracy: 1e-9)
        XCTAssertEqual(fix.longitude, 8.0, accuracy: 1e-9)
        XCTAssertEqual(fix.horizontalAccuracy, 3.14, accuracy: 1e-9)
        XCTAssertEqual(fix.speed, 2.72, accuracy: 1e-9)
        XCTAssertEqual(fix.speedAccuracy, 0.12, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(read.barometer.first).meters, 10.01, accuracy: 1e-9)
    }

    /// One column per field, not one object per reading, and the time and
    /// position columns hold small changes: a three-hour, one-a-second trace
    /// stays near 20 bytes a fix.
    func testTheTraceIsStoredAsColumnsOfSmallIntegers() throws {
        let fixes = (0 ..< 10_800).map { i in
            WorkoutSensorTrace.Fix(
                seconds: Double(i), latitude: 47.5 + Double(i) * 0.000_01, longitude: 8.5 + Double(i) * 0.000_01,
                horizontalAccuracy: 4.8, speed: 1.35, speedAccuracy: 0.4
            )
        }
        let data = try JSONEncoder().encode(WorkoutSensorTrace(barometer: [], fixes: fixes))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let columns = try XCTUnwrap(json["f"] as? [String: [Int]])

        XCTAssertEqual(json["v"] as? Int, WorkoutSensorTrace.packedFormat)
        XCTAssertEqual(Set(columns.keys), ["t", "la", "lo", "h", "s", "sa"])
        XCTAssertEqual(columns["la"]?.dropFirst().allSatisfy { $0 == 10 }, true, "positions are stored as the change from the fix before")
        XCTAssertLessThan(data.count, 10_800 * 24, "about 20 bytes a fix, not an object per fix")
    }

    func testATraceInAnUnknownLayoutFailsToDecode() {
        let data = Data(#"{"v":99,"b":{"t":[],"m":[]},"f":{"t":[],"la":[],"lo":[],"h":[],"s":[],"sa":[]}}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(WorkoutSensorTrace.self, from: data))
    }

    func testColumnsOfDifferentLengthsFailToDecode() {
        let data = Data(#"{"v":1,"b":{"t":[1,2],"m":[1]},"f":{"t":[],"la":[],"lo":[],"h":[],"s":[],"sa":[]}}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(WorkoutSensorTrace.self, from: data))
    }

    /// A value no sensor gives (NaN, infinity) never traps the rounding: a
    /// fix without a usable time or position is left out, an unusable
    /// accuracy or speed is stored as invalid.
    func testNonFiniteValuesAreLeftOutOrMarkedInvalid() throws {
        let trace = WorkoutSensorTrace(
            barometer: [.init(seconds: 1, meters: .nan), .init(seconds: 2, meters: 3)],
            fixes: [
                .init(seconds: 1, latitude: .infinity, longitude: 8, horizontalAccuracy: 5, speed: 1, speedAccuracy: 1),
                .init(seconds: 2, latitude: 47, longitude: 8, horizontalAccuracy: .nan, speed: .infinity, speedAccuracy: 1)
            ]
        )
        let read = try roundTripped(trace)
        XCTAssertEqual(read.barometer, [.init(seconds: 2, meters: 3)])
        XCTAssertEqual(read.fixes, [.init(seconds: 2, latitude: 47, longitude: 8, horizontalAccuracy: -1, speed: -1, speedAccuracy: 1)])
    }

    // MARK: - Building from a recording

    private func persistedFix(at offset: Double, latitude: Double = 47, speed: Double = 1.4, speedAccuracy: Double = 0.3) -> WorkoutTrackBackup.PersistedFix {
        WorkoutTrackBackup.PersistedFix(CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: 8), altitude: 400,
            horizontalAccuracy: 5, verticalAccuracy: 3, course: 90, courseAccuracy: 5,
            speed: speed, speedAccuracy: speedAccuracy, timestamp: start.addingTimeInterval(offset)
        ))
    }

    func testARecordedTraceIsTimedFromTheStartAndCutAtTheEnd() throws {
        let fixes = [persistedFix(at: 0), persistedFix(at: 1), persistedFix(at: 61)]
        let barometer = [0.0, 30, 90].map { WorkoutTrackBackup.PersistedBaro(timestamp: start.addingTimeInterval($0), altitudeMeters: $0 / 10) }

        let trace = try XCTUnwrap(WorkoutSensorTrace.recorded(
            fixes: fixes, barometer: barometer, start: start, end: start.addingTimeInterval(60)
        ))

        XCTAssertEqual(trace.fixes.map(\.seconds), [0, 1])
        XCTAssertEqual(trace.fixes.first?.speedAccuracy ?? 0, 0.3, accuracy: 1e-9)
        XCTAssertEqual(trace.barometer.map(\.seconds), [0, 30])
        XCTAssertEqual(trace.barometer.map(\.meters), [0, 3])
    }

    func testNoReadingsMakeNoTrace() {
        XCTAssertNil(WorkoutSensorTrace.recorded(fixes: [], barometer: [], start: start, end: start.addingTimeInterval(60)))
    }

    func testATrimKeepsTheReadingsUpToItsEnd() throws {
        let trimmed = try XCTUnwrap(gridTrace().through(seconds: 1.5))
        XCTAssertEqual(trimmed.fixes.map(\.seconds), [0, 1.01])
        XCTAssertEqual(trimmed.barometer.map(\.seconds), [0.5, 1.5])
        XCTAssertNil(gridTrace().through(seconds: -1))
    }

    // MARK: - Crash backup lines

    /// A fix line written before the speed accuracy was kept still decodes,
    /// and its trace fix reads the speed accuracy as invalid.
    func testAFixLineWithoutSpeedAccuracyStillDecodes() throws {
        let line = Data(#"""
        {"timestamp":"2023-11-14T22:13:20Z","latitude":47.5,"longitude":8.5,"altitude":410,"horizontalAccuracy":5,"verticalAccuracy":3,"speed":1.4,"course":90}
        """#.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let fix = try decoder.decode(WorkoutTrackBackup.PersistedFix.self, from: line)

        XCTAssertNil(fix.speedAccuracy)
        XCTAssertEqual(fix.speed, 1.4)
        let traced = try XCTUnwrap(WorkoutSensorTrace.Fix(fix, start: start))
        XCTAssertEqual(traced.speedAccuracy, -1)
    }

    func testAFixLineKeepsItsSpeedAccuracy() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let read = try decoder.decode(WorkoutTrackBackup.PersistedFix.self, from: encoder.encode(persistedFix(at: 0, speedAccuracy: 0.6)))

        XCTAssertEqual(try XCTUnwrap(read.speedAccuracy), 0.6, accuracy: 1e-9)
    }

    // MARK: - WorkoutMetadata

    /// A workout saved before the trace and tags existed decodes as it did,
    /// with neither.
    func testAWorkoutSavedWithoutTheNewKeysStillDecodes() throws {
        let json = Data(#"{"schemaVersion":1,"sport":"hike","distanceMeters":5000,"elevationGainMeters":320}"#.utf8)

        let metadata = try JSONDecoder().decode(WorkoutMetadata.self, from: json)

        XCTAssertEqual(metadata.sport, .hike)
        XCTAssertEqual(metadata.distanceMeters, 5_000)
        XCTAssertNil(metadata.sensorTrace)
        XCTAssertNil(metadata.effortTags)
    }

    func testTheTraceAndTagsSurviveAWorkoutRoundTrip() throws {
        var metadata = WorkoutMetadata(sport: .hike)
        metadata.sensorTrace = gridTrace()
        metadata.effortTags = WorkoutEffortTags(surface: .trail, packKg: 8, usedPoles: true)

        let read = try JSONDecoder().decode(WorkoutMetadata.self, from: JSONEncoder().encode(metadata))

        XCTAssertEqual(read.sensorTrace, gridTrace())
        XCTAssertEqual(read.effortTags, WorkoutEffortTags(surface: .trail, packKg: 8, usedPoles: true))
    }

    /// A trace that cannot be read costs only the trace, never the workout.
    func testAnUnreadableTraceLeavesTheRestOfTheWorkout() throws {
        let json = Data(#"{"schemaVersion":1,"sport":"run","distanceMeters":1000,"sensorTrace":{"v":42},"effortTags":{"surface":"grass"}}"#.utf8)

        let metadata = try JSONDecoder().decode(WorkoutMetadata.self, from: json)

        XCTAssertNil(metadata.sensorTrace)
        XCTAssertEqual(metadata.distanceMeters, 1_000)
        XCTAssertEqual(metadata.effortTags?.surface, .grass)
    }
}
