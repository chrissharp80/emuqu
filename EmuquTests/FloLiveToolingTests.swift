import CoreLocation
@testable import Emuqu
import simd
import XCTest

/// The live tools hand the model the right data, whatever model answers:
/// mid-workout, through the app's own services, every answer is checked
/// against the town's geometry. Outdoors: a grid run in imperial units on
/// clean GPS, the same grid on a bike, a metric walk with wandering GPS
/// along a diagonal path, and a trail run in the woods where one crossing
/// has no name. Indoors: a stationary bike and a treadmill with no GPS.
@MainActor
final class FloLiveToolingTests: XCTestCase {
    private struct World {
        let town: FloLiveTownFixture
        let router: CompactToolRouter
        let location: FloLiveLocation
        let feed: FloLiveFeed
        let rows: [FloLiveScenario.Row]
        let archive: SessionArchive
        let broker: LiveWorkoutBroker
    }

    private func world(_ town: FloLiveTownFixture) throws -> World {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FloLiveToolingTests-\(UUID().uuidString)", isDirectory: true)
        let archive = SessionArchive(directory: directory)
        let dependencies = AppDependencies()
        let broker = LiveWorkoutBroker()
        dependencies.overrides.sessionArchive = archive
        dependencies.overrides.liveWorkoutBroker = broker
        let location = FloLiveLocation(overpass: town.overpass())
        location.install(on: dependencies)
        let scope = AppDependencies.install(dependencies)
        let units = UnitsPreferenceStore.current
        UnitsPreferenceStore.current = town.units
        let rows = town.rows(strapSilent: 100 ... 140)
        let feed = FloLiveFeed(snapshots: FloLiveSnapshots(scenario: scenario(town, rows: rows), truths: town.truths(for: rows)), location: location, broker: broker)
        addTeardownBlock { @MainActor in
            feed.stop()
            UnitsPreferenceStore.current = units
            scope.end()
            attempt("FloLiveToolingTests.cleanUp") { try FileManager.default.removeItem(at: directory) }
        }
        for (daysAgo, slower) in [(2, 1.05), (5, 1.1)] {
            try archive.archive(pass(town, rows: town.rows(slower: slower, heartRateBase: 150), daysAgo: daysAgo), skipSameNightMerge: true)
        }
        let registry = AppFactResolverFactory.build(archive: archive, settings: { UserSettings() }, services: FactServices(dependencies))
        return World(town: town, router: CompactToolRouter(registry: registry), location: location, feed: feed, rows: rows, archive: archive, broker: broker)
    }

    private func scenario(_ town: FloLiveTownFixture, rows: [FloLiveScenario.Row]) -> FloLiveScenario {
        FloLiveScenario(
            user: .init(maxHr: 188, restingHr: 52, lthr: 170, units: town.units == .imperial ? "imperial" : "metric", temperatureUnit: "celsius"),
            town: .init(locality: "Testville", administrativeArea: "Test County", country: "Freeland", countryCode: "XA"),
            route: .init(name: town.name, lengthM: town.length),
            weather: .init(temperatureC: 12, apparentTemperatureC: 10, windKmh: 10, windDirectionDegrees: 0, humidityPercent: 60, conditions: "Clear"),
            today: rows, priors: [], sport: town.sport
        )
    }

    private func pass(_ town: FloLiveTownFixture, rows: [FloLiveScenario.Row], daysAgo: Int) throws -> HRVSession {
        let start = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -daysAgo, to: wholeSecondNow()))
        var session = HRVSession(startDate: start, tags: [], sessionType: .workout)
        session.endDate = start.addingTimeInterval(Double(rows.last?.t ?? 0))
        session.state = .complete
        var metadata = WorkoutMetadata(sport: .walk)
        let fixes = rows.map { FloLiveSamples.location($0, heading: -1, at: start.addingTimeInterval(Double($0.t))) }
        metadata.gpsPolyline = WorkoutAnalyzer.encodePolyline(track: fixes)
        metadata.gpsFixTimes = WorkoutAnalyzer.encodeFixTimes(track: fixes)
        metadata.samples = FloLiveSamples.samples(rows[...])
        metadata.recognizedRouteName = town.name
        session.workoutMetadata = metadata
        return session
    }

    /// Seconds of the run at least 40 m from any crossing, so "the next one"
    /// and "the nearest one" have one answer.
    private func clearMoments(_ world: World) -> [Int] {
        stride(from: 20, to: world.rows.count - 20, by: 37).filter { second in
            let (leg, _, point) = world.town.place(at: world.rows[second].distanceM)
            return world.town.crossings(on: leg.street).allSatisfy { simd_distance($0.point, point) > 40 }
        }
    }

    private func record(_ value: FactValue) -> [String: FactValue] {
        if case let .record(fields) = value { return fields }
        return [:]
    }

    private func text(_ value: FactValue?) -> String? {
        if case let .string(text) = value { return text }
        return nil
    }

    private func number(_ value: FactValue?) -> Double? {
        switch value {
        case let .double(number)?: number
        case let .integer(number)?: Double(number)
        default: nil
        }
    }

    // MARK: - Roads ahead

    func testRoadsAheadNamesTheNextCrossingAndHowFar() async throws {
        for town in FloLiveTownFixture.all {
            let world = try world(town)
            for second in clearMoments(world) {
                world.feed.hold(at: second)
                let distance = world.rows[second].distanceM
                guard let ahead = town.crossStreets(at: distance).ahead else { continue }
                // The road tile is loaded first, as a workout's road prewarm loads it,
                // so the tool's own time budget covers the lookup rather than the tile build.
                if let fix = world.location.ambient?.cachedLocation(maxAgeSec: 60) {
                    _ = await world.location.roadGraph.tile(for: fix.coordinate)
                }
                let fields = record(await world.router.resolveTool(name: "location_roads_ahead", argsJSON: "{}"))
                guard case let .list(events)? = fields["events"], case let .record(first)? = events.first else {
                    XCTFail("\(town.name) at \(second) s: no roads ahead, got \(fields)")
                    continue
                }
                // A crossing lists `cross_streets`; where the street ends, `road_ends` lists the streets it meets as `continuations`.
                let listed: [String] = if case let .list(names)? = first["cross_streets"] ?? first["continuations"] { names.compactMap(text) } else { [] }
                let atCrossing = town.crossings(on: town.place(at: distance).leg.street).filter { $0.street == ahead.name }
                let real = town.crossings(on: town.place(at: distance).leg.street)
                    .filter { crossing in atCrossing.contains { simd_distance($0.point, crossing.point) < 0.5 } && town.isNamed(crossing.street) }.map(\.street)
                XCTAssertTrue(listed.allSatisfy(real.contains), "\(town.name) at \(second) s: names only streets that cross there, got \(listed)")
                if !real.isEmpty { XCTAssertTrue(listed.contains { real.contains($0) }, "\(town.name) at \(second) s: expected one of \(real), got \(listed)") }
                XCTAssertEqual(number(first["distance_meters"]) ?? -1, ahead.meters, accuracy: town.gpsNoise + 12, "\(town.name) at \(second) s")
            }
        }
    }

    // MARK: - Cross street

    /// The app's own cross-street lookup over the road graph, not the
    /// geocoder value the live harness seeds.
    func testTheCrossStreetIsTheNearestCrossingOnTheCurrentStreet() async throws {
        for town in FloLiveTownFixture.all {
            let world = try world(town)
            for second in clearMoments(world) {
                let row = world.rows[second]
                let location = FloLiveSamples.location(row, heading: -1, at: Date())
                let found = await world.location.geocoder?.crossStreetFromRoadGraph(at: location, currentRoad: row.road)
                let (leg, _, point) = town.place(at: row.distanceM)
                guard town.isNamed(leg.street) else {
                    XCTAssertNil(found, "\(town.name) at \(second) s: on a way with no name there is no road to cross")
                    continue
                }
                let nearest = town.crossings(on: leg.street).filter { town.isNamed($0.street) }.min { simd_distance($0.point, point) < simd_distance($1.point, point) }
                let away = nearest.map { simd_distance($0.point, point) } ?? .infinity
                if away > 200 + town.gpsNoise { XCTAssertNil(found, "\(town.name) at \(second) s: no crossing within 200 m, so none is named") }
                guard let nearest, away <= 200 - town.gpsNoise else { continue }
                let tied = town.crossings(on: leg.street).filter { simd_distance($0.point, nearest.point) < 0.5 && town.isNamed($0.street) }.map(\.street)
                XCTAssertTrue(tied.contains(found?.name ?? "none"), "\(town.name) at \(second) s on \(leg.street): expected one of \(tied), got \(String(describing: found))")
            }
        }
    }

    // MARK: - Turns

    func testEveryTurnOfTheRouteIsNamedByTheStreetItGoesOnto() async throws {
        for town in FloLiveTownFixture.all {
            let world = try world(town)
            let track = world.rows.map { FloLiveSamples.location($0, heading: -1, at: Date(timeIntervalSince1970: Double($0.t))) }
            let route = Route.fromGPX(name: town.name, track: track)
            let turnNames = RouteTurnNames()
            var names: [Int: String] = [:]
            let deadline = Date().addingTimeInterval(10)
            while names.count < town.legs.count - 1, Date() < deadline {
                names = turnNames.names(for: route, roadGraph: world.location.roadGraph)
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            let turns = WorkoutAIContextBuilder.computeUpcomingTurns(route: route, fromDistanceAlongMeters: 0, roadNames: names)
            let expected = town.turnsAhead(at: 0)
            XCTAssertEqual(turns.map(\.ontoRoadName), expected.map { town.isNamed($0.onto) ? $0.onto : nil }, "\(town.name): the streets the turns go onto, none for a way with no name")
            XCTAssertEqual(turns.map { $0.direction.hasSuffix("left") ? "left" : "right" }, expected.map(\.direction), "\(town.name): which way each turn goes")
            for (turn, truth) in zip(turns, expected) {
                XCTAssertEqual(turn.distanceMeters, truth.meters, accuracy: town.gpsNoise + 20, "\(town.name): where the turn onto \(truth.onto) is")
            }
        }
    }

    // MARK: - The same spot on earlier passes

    func testTheLookbackFindsEachEarlierPassWithItsHeartRateAndTheGap() async throws {
        for town in FloLiveTownFixture.all {
            let world = try world(town)
            for second in clearMoments(world).prefix(6) {
                world.feed.hold(at: second)
                let value = await world.router.resolveTool(name: "get_workout_live", argsJSON: #"{"field":"segment_lookback_at_current_position"}"#)
                guard case let .list(passes) = value else {
                    XCTFail("\(town.name) at \(second) s: no earlier passes, got \(value)")
                    continue
                }
                XCTAssertEqual(passes.count, 2, "\(town.name) at \(second) s: both earlier passes")
                for (fields, slower) in zip(passes.map(record), [1.05, 1.1]) {
                    let thenSecond = Int((world.rows[second].distanceM / (town.speed / slower)).rounded())
                    let ahead = number(fields["seconds_ahead_of_then"]) ?? .nan
                    XCTAssertEqual(ahead, Double(thenSecond - second), accuracy: 2 * town.gpsNoise / town.speed + 5, "\(town.name) at \(second) s, pass \(slower)x: seconds ahead")
                    let thenHR = 150 + Double(thenSecond) / 60
                    XCTAssertEqual(number(fields["hr_bpm_at_point"]) ?? .nan, thenHR, accuracy: 3, "\(town.name) at \(second) s, pass \(slower)x: heart rate there")
                    XCTAssertNotNil(fields["date_weekday"], "each pass names its weekday")
                }
            }
        }
    }

    // MARK: - Pace

    /// Local pace at every corner of an earlier pass, along the path.
    func testThePaceAtEachCornerOfAnEarlierPassIsTheWalkersPace() throws {
        for town in FloLiveTownFixture.all {
            let rows = town.rows(slower: 1.05)
            let fixes = rows.map { FloLiveSamples.location($0, heading: -1, at: Date(timeIntervalSince1970: Double($0.t))) }
            for start in town.legStarts.dropFirst() {
                let index = Int((start / (town.speed / 1.05)).rounded())
                let pace = try XCTUnwrap(WorkoutGeometry.localPace(in: fixes, at: index), "\(town.name): a pace at the corner \(Int(start)) m in")
                XCTAssertEqual(pace, 1_000 / (town.speed / 1.05), accuracy: 1_000 / (town.speed / 1.05) * 0.12, "\(town.name): pace at the corner \(Int(start)) m in")
            }
        }
    }

    // MARK: - The live record

    func testTheLiveRecordSpeaksTheTownsUnitsAndSaysWhenTheWatchStandsIn() async throws {
        for town in FloLiveTownFixture.all {
            let world = try world(town)
            world.feed.hold(at: 60)
            let strapped = record(await world.router.resolveTool(name: "get_workout_live", argsJSON: "{}"))
            let unit = town.units == .imperial ? "mi" : "km"
            XCTAssertTrue(text(strapped["distance_display"])?.hasSuffix(unit) == true, "\(town.name): distance in \(unit), got \(String(describing: strapped["distance_display"]))")
            XCTAssertEqual(text(strapped["hr_source"]), "strap")
            XCTAssertEqual(text(strapped["road"]), world.rows[60].road)
            world.feed.hold(at: 120)
            let silent = record(await world.router.resolveTool(name: "get_workout_live", argsJSON: "{}"))
            XCTAssertEqual(text(silent["hr_source"]), "watch", "\(town.name): the Watch stands in while the strap is silent")
            XCTAssertTrue(text(silent["alpha1_status"])?.hasPrefix("strap silent") == true)
        }
    }

    // MARK: - Indoors

    private func indoor(sport: String, power: Int?, distance: Double, pace: Double?) -> AssistantContext.LiveWorkoutSnapshot {
        AssistantContext.LiveWorkoutSnapshot(
            sport: sport, snapshotAt: Date(), sessionStartAt: Date().addingTimeInterval(-1_200), elapsedSeconds: 1_200, heartRate: 148, peakHR: 161, userMaxHR: 188,
            beatCount: 2_900, distanceMeters: distance, stepCount: 0, cadenceStepsPerMin: 88, elevationGainMeters: 0,
            alpha1: 0.82, alpha1Band: "Easy", alpha1Status: "ok", alpha1FitQualityR2: 0.9, strapConnected: true, strapSilentSec: nil,
            gpsFixCount: 0, gpsAccuracyMeters: nil, currentPaceSecPerKm: pace, currentSpeedMS: pace.map { 1_000 / $0 }, powerWatts: power, currentMETs: nil,
            recentSplitPaces: [], currentLatitude: nil, currentLongitude: nil, currentAltitudeMeters: nil,
            currentHeadingDegrees: nil, currentHeadingCardinal: nil, currentGradePercent: nil, unitsPreference: "metric", targetZone: nil
        )
    }

    /// On a stationary bike or a treadmill there is no position: the live
    /// record gives the effort numbers and no place, and every location tool
    /// says there is no location instead of naming one.
    func testIndoorsTheToolsGiveTheEffortAndSayThereIsNoLocation() async throws {
        let town = FloLiveTownFixture.harborGrid
        let world = try world(town)
        world.feed.stop()
        for (sport, power, distance, pace) in [("Indoor Bike", 182 as Int?, 9_400.0, nil as Double?), ("Treadmill", nil, 3_600.0, 333.0)] {
            world.broker.publish(indoor(sport: sport, power: power, distance: distance, pace: pace))
            let live = record(await world.router.resolveTool(name: "get_workout_live", argsJSON: "{}"))
            XCTAssertEqual(text(live["sport"]), sport)
            XCTAssertEqual(number(live["hr"]), 148)
            XCTAssertEqual(number(live["power_watts"]), power.map(Double.init), "\(sport): power when the sensor gives it")
            XCTAssertEqual(number(live["cadence_spm"]), 88)
            XCTAssertNotNil(live["distance_display"], "\(sport): the distance the sensor counts")
            for key in ["road", "nearest_cross_street", "latitude", "recognized_route", "turns_ahead"] {
                XCTAssertNil(live[key], "\(sport): no \(key) without a position")
            }
            for (tool, args) in [("get_workout_live", #"{"field":"segment_lookback_at_current_position"}"#), ("get_workout_live", #"{"field":"location"}"#)] {
                let value = await world.router.resolveTool(name: tool, argsJSON: args)
                guard case .missing = value else { return XCTFail("\(sport): \(args) names no place indoors, got \(value)") }
            }
            let context = DeterministicIntent.MatchContext(now: Date(), archive: world.archive, userSettings: UserSettings(), liveWorkout: world.broker.currentSnapshot())
            let spoken = DeterministicIntent.tryMatch("where am I", in: context)
            XCTAssertFalse(town.streets.contains { spoken?.contains($0.name) == true }, "\(sport): the spoken answer names no street, got \(spoken ?? "nil")")
        }
    }
}
