import CoreLocation
@testable import Emuqu
import Foundation

/// The live-workout eval's scenario (`EMUQU_LIVE_EVAL_DIR`): a run in
/// progress through a town of named streets, earlier runs on the same loop,
/// and the ground truth worked out from the geometry. Written by the seed's
/// `generate.py`; `town.overpass.json` is the road data the app's road graph
/// reads.
struct FloLiveScenario: Decodable {
    struct User: Decodable {
        let maxHr: Int
        let restingHr: Int
        let lthr: Int
        let units: String
        let temperatureUnit: String
    }

    struct Town: Decodable {
        let locality: String
        let administrativeArea: String
        let country: String
        let countryCode: String
    }

    struct Route: Decodable {
        let name: String
        let lengthM: Double
    }

    struct Weather: Decodable {
        let temperatureC: Double
        let apparentTemperatureC: Double
        let windKmh: Double
        let windDirectionDegrees: Double
        let humidityPercent: Double
        let conditions: String
    }

    /// One second of a run.
    struct Row: Decodable {
        let t: Int
        let distanceM: Double
        let lat: Double
        let lon: Double
        let altM: Double
        let hr: Double
        let paceSecPerKm: Double
        let cadenceSpm: Double
        let gradePercent: Double
        let road: String
        let strapOk: Bool
    }

    struct Prior: Decodable {
        let daysAgo: Int
        let startLocalHour: Double
        let rows: [Row]
    }

    let user: User
    let town: Town
    let route: Route
    let weather: Weather
    let today: [Row]
    let priors: [Prior]
    /// The sport as the live snapshot names it; a run when absent.
    var sport: String?

    /// The geometry's answer at a moment of the run, every 5 s.
    struct Truth: Decodable {
        struct Turn: Decodable {
            let distanceM: Double
            let direction: String
            let onto: String
        }

        let t: Int
        let road: String
        let heading: String
        let headingDeg: Double
        let nearestCrossStreet: String
        let nextTurn: Turn?
        let turnsAhead: [Turn]
        let kmSplitsSec: [Int]
        let climbAheadM: Double?
        let onClimb: Bool
    }

    static func load(from directory: URL) throws -> (FloLiveScenario, [Truth]) {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let scenario = try decoder.decode(FloLiveScenario.self, from: Data(contentsOf: directory.appendingPathComponent("scenario.json")))
        let truth = try decoder.decode(TruthFile.self, from: Data(contentsOf: directory.appendingPathComponent("truth.json")))
        return (scenario, truth.run)
    }

    private struct TruthFile: Decodable {
        let run: [Truth]
    }

    /// The row at `second`, the last one when the run is over.
    func row(at second: Int) -> Row {
        today[min(max(second, 0), today.count - 1)]
    }

    func truth(at second: Int, in truths: [Truth]) -> Truth? {
        truths.last { $0.t <= second } ?? truths.first
    }
}

/// The run's sensor stream as the app's workout samples, one a second.
enum FloLiveSamples {
    static func samples(_ rows: ArraySlice<FloLiveScenario.Row>) -> [WorkoutSample] {
        rows.map { row in
            WorkoutSample(
                offsetSec: row.t, heartRate: Int(row.hr.rounded()), distanceMeters: row.distanceM, paceSecPerKm: row.paceSecPerKm,
                cadenceStepsPerMin: row.cadenceSpm, altitudeMeters: row.altM, alpha1: nil, mets: nil, powerWatts: nil
            )
        }
    }

    static func location(_ row: FloLiveScenario.Row, heading: Double, at date: Date) -> CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: row.lat, longitude: row.lon), altitude: row.altM, horizontalAccuracy: 5,
            verticalAccuracy: 5, course: heading, speed: 1_000 / row.paceSecPerKm, timestamp: date
        )
    }
}
