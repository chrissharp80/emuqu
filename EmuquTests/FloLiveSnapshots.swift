import CoreLocation
@testable import Emuqu
import Foundation

/// The live-workout snapshot the app's ticker would publish at a second of
/// the scenario's run, built from the sensor stream up to that second. Zone
/// time comes from the app's own tally (`WorkoutZoneBreakdown.compute`); the
/// road, cross street, turns and climb come from the scenario's ground truth,
/// standing in for the geocoder and the saved route.
@MainActor
struct FloLiveSnapshots {
    let scenario: FloLiveScenario
    let truths: [FloLiveScenario.Truth]

    /// α1 from heart rate, the way a well-fitted DFA reads on this runner:
    /// easy below about 150 bpm, near threshold to about 168, very hard above.
    private static func alpha1(heartRate: Double) -> Double {
        min(1.2, max(0.3, 1.25 - (heartRate - 110) * 0.0139))
    }

    private static func band(_ alpha1: Double?) -> String {
        guard let alpha1 else { return "—" }
        return alpha1 > 0.75 ? "Easy" : (alpha1 >= 0.5 ? "Threshold" : "Very Hard")
    }

    func snapshot(at second: Int, now: Date) -> AssistantContext.LiveWorkoutSnapshot {
        let rows = scenario.today.prefix(min(max(second, 0), scenario.today.count - 1) + 1)
        let row = scenario.row(at: second)
        let truth = scenario.truth(at: second, in: truths)
        let dfa = dfaState(row)
        var live = AssistantContext.LiveWorkoutSnapshot(
            sport: scenario.sport ?? "Run", snapshotAt: now, sessionStartAt: now.addingTimeInterval(-Double(row.t)), elapsedSeconds: row.t,
            heartRate: Int(row.hr.rounded()), peakHR: Int((rows.map(\.hr).max() ?? row.hr).rounded()), userMaxHR: scenario.user.maxHr,
            beatCount: Int(rows.map { $0.hr / 60 }.reduce(0, +)), distanceMeters: row.distanceM, stepCount: Int(rows.map { $0.cadenceSpm / 60 }.reduce(0, +)),
            cadenceStepsPerMin: row.cadenceSpm, elevationGainMeters: Self.gain(rows), alpha1: dfa.alpha1, alpha1Band: Self.band(dfa.alpha1),
            alpha1Status: dfa.status, alpha1FitQualityR2: dfa.alpha1 == nil ? nil : 0.93, strapConnected: true, strapSilentSec: dfa.silent,
            gpsFixCount: rows.count, gpsAccuracyMeters: 5, currentPaceSecPerKm: row.paceSecPerKm, currentSpeedMS: 1_000 / row.paceSecPerKm,
            powerWatts: nil, currentMETs: nil, recentSplitPaces: (truth?.kmSplitsSec ?? []).suffix(3).map(Double.init),
            currentLatitude: row.lat, currentLongitude: row.lon, currentAltitudeMeters: row.altM, currentHeadingDegrees: truth?.headingDeg,
            currentHeadingCardinal: truth?.heading, currentGradePercent: row.gradePercent, unitsPreference: scenario.user.units, targetZone: nil
        )
        place(&live, truth: truth)
        live.routeTopology = topology(row, truth: truth)
        live.weather = weather(at: now)
        // The scenario's distance and pace come from its GPS track, as the
        // recorder marks an outdoor run whose GPS leads.
        live.distanceSources = LiveDistanceSources(current: .gps, paceFromPedometer: false, rowsIncludePedometer: false)
        zones(&live, rows: rows)
        if !row.strapOk {
            live.heartRateFromWatch = true
        }
        return live
    }

    private func dfaState(_ row: FloLiveScenario.Row) -> (alpha1: Double?, status: String, silent: Double?) {
        if !row.strapOk {
            let silent = Double(row.t - (scenario.today.last { $0.t < row.t && $0.strapOk }?.t ?? row.t))
            return (nil, "strap silent for \(Int(silent)) s", silent)
        }
        if row.t < 120 { return (nil, "warming up (\(row.t * 100 / 120) %)", nil) }
        return (Self.alpha1(heartRate: row.hr), "ok", nil)
    }

    private static func gain(_ rows: ArraySlice<FloLiveScenario.Row>) -> Double {
        zip(rows, rows.dropFirst()).map { max(0, $1.altM - $0.altM) }.reduce(0, +)
    }

    private func place(_ live: inout AssistantContext.LiveWorkoutSnapshot, truth: FloLiveScenario.Truth?) {
        live.recognizedRouteName = scenario.route.name
        live.recognizedRouteWasAutoDetected = true
        // The scenario's route stands in for one saved from a phone-recorded
        // workout, not one read from Apple Health.
        live.routeFromAppleHealth = false
        live.routeTotalDistanceMeters = scenario.route.lengthM
        live.routeClimbCount = 1
        live.currentRoadName = truth.flatMap { $0.road.isEmpty ? nil : $0.road }
        live.currentNearestCrossStreet = truth.flatMap { $0.nearestCrossStreet.isEmpty ? nil : $0.nearestCrossStreet }
        live.currentLocality = scenario.town.locality
        live.currentAdministrativeArea = scenario.town.administrativeArea
        live.currentCountry = scenario.town.country
        live.currentCountryCode = scenario.town.countryCode
        live.currentCompactAddress = [live.currentRoadName, scenario.town.locality].compactMap { $0 }.joined(separator: ", ")
    }

    private func topology(_ row: FloLiveScenario.Row, truth: FloLiveScenario.Truth?) -> AssistantContext.LiveWorkoutSnapshot.RouteTopologySnapshot {
        let climbs: [AssistantContext.LiveWorkoutSnapshot.RouteTopologySnapshot.ClimbSnapshot] = truth?.climbAheadM.map { ahead in
            [.init(distanceToStartMeters: ahead, lengthMeters: 1_000, gainMeters: 45, gradePercent: 4.5, roadName: "Lighthouse Road")]
        } ?? []
        let turns: [AssistantContext.LiveWorkoutSnapshot.RouteTopologySnapshot.TurnSnapshot] = (truth?.turnsAhead ?? []).map { turn in
            .init(distanceMeters: turn.distanceM, bearingChangeDegrees: turn.direction == "left" ? -90 : 90, direction: turn.direction, ontoRoadName: turn.onto.isEmpty ? nil : turn.onto)
        }
        let toPeak = max(0, 2_500 - row.distanceM)
        return .init(
            climbsAhead: climbs, totalAscentRemainingMeters: row.distanceM < 2_500 ? max(0, 55 - max(row.altM, 10)) : 0, peakAltitudeMeters: 55,
            altitudeAboveRouteMinMeters: row.altM - 10, steepestGradeAheadPercent: row.distanceM < 2_500 ? 4.5 : nil, metersToPeak: toPeak, turnsAhead: turns
        )
    }

    private func weather(at now: Date) -> AssistantContext.LiveWorkoutSnapshot.WeatherSnapshot {
        let weather = scenario.weather
        return .init(
            temperatureC: weather.temperatureC, apparentTemperatureC: weather.apparentTemperatureC, windKMH: weather.windKmh,
            windDirectionDegrees: weather.windDirectionDegrees, humidityPercent: weather.humidityPercent, conditions: weather.conditions,
            observedAt: now.addingTimeInterval(-600)
        )
    }

    private func zones(_ live: inout AssistantContext.LiveWorkoutSnapshot, rows: ArraySlice<FloLiveScenario.Row>) {
        let breakdown = WorkoutZoneBreakdown.compute(samples: FloLiveSamples.samples(rows), userMaxHR: scenario.user.maxHr)
        live.zone1Sec = breakdown.z1Sec
        live.zone2Sec = breakdown.z2Sec
        live.zone3Sec = breakdown.z3Sec
        live.zone4Sec = breakdown.z4Sec
        live.zone5Sec = breakdown.z5Sec
        live.dominantZone = breakdown.dominantZone
    }

    /// What the geocoder would hold at that second.
    func roadContext(at second: Int, now: Date) -> RoadGeocodingService.RoadContext {
        let row = scenario.row(at: second)
        let truth = scenario.truth(at: second, in: truths)
        return RoadGeocodingService.RoadContext(
            road: truth.flatMap { $0.road.isEmpty ? nil : $0.road }, locality: scenario.town.locality, administrativeArea: scenario.town.administrativeArea,
            country: scenario.town.country, countryCode: scenario.town.countryCode,
            nearestCrossStreet: truth.flatMap { $0.nearestCrossStreet.isEmpty ? nil : $0.nearestCrossStreet },
            observedAt: now, observedAtCoord: CLLocationCoordinate2D(latitude: row.lat, longitude: row.lon)
        )
    }

    func location(at second: Int, now: Date) -> CLLocation {
        FloLiveSamples.location(scenario.row(at: second), heading: scenario.truth(at: second, in: truths)?.headingDeg ?? -1, at: now)
    }
}
