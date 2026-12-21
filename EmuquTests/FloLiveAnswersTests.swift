import CoreLocation
@testable import Emuqu
import XCTest

/// The hill ahead from past workouts, the heart-rate forecast on it, the
/// spoken warning, and the mid-workout questions answered without a model.
@MainActor
final class FloLiveAnswersTests: XCTestCase {
    private let foot = CLLocationCoordinate2D(latitude: 39.781, longitude: -89.652)
    /// Metres per degree of latitude, for laying tracks out north.
    private let metersPerDegree = UnitConstants.metersPerDegreeLatitude

    // MARK: - The climb ahead, from past tracks

    func testPastPassesThatAgreeFindTheClimbAndItsHeartRateRise() throws {
        let tracks = [track(daysAgo: 2, startHR: 140, topHR: 158), track(daysAgo: 5, startHR: 142, topHR: 162), track(daysAgo: 9, startHR: 138, topHR: 152)]
        let climb = try XCTUnwrap(PlaceHistory.climbAhead(in: tracks, at: location(metersBeforeFoot: 300), heading: 0))
        XCTAssertEqual(climb.passes, 3)
        XCTAssertEqual(climb.distanceMeters, 300, accuracy: 15)
        XCTAssertEqual(climb.gainMeters, 30, accuracy: 1)
        XCTAssertEqual(climb.gradePercent, 10, accuracy: 1)
        XCTAssertEqual(climb.heartRateRise, 18, "the median of 18, 20 and 14")
    }

    func testAClimbIsFollowedToItsTopPastTheLookAhead() throws {
        let tracks = [track(daysAgo: 2, startHR: 140, topHR: 158), track(daysAgo: 5, startHR: 142, topHR: 162)]
        let climb = try XCTUnwrap(PlaceHistory.climbAhead(in: tracks, at: location(metersBeforeFoot: 700), heading: 0))
        XCTAssertEqual(climb.lengthMeters, 300, accuracy: 15, "the top lies 1 km on, past the 800 m look-ahead")
        XCTAssertEqual(climb.gainMeters, 30, accuracy: 1)
    }

    func testGoingTheOtherWayFindsNoClimb() {
        let tracks = [track(daysAgo: 2, startHR: 140, topHR: 158), track(daysAgo: 5, startHR: 142, topHR: 162)]
        XCTAssertNil(PlaceHistory.climbAhead(in: tracks, at: location(metersBeforeFoot: 300), heading: 180))
    }

    func testOnePassIsNotEnoughToClaimAClimb() {
        XCTAssertNil(PlaceHistory.climbAhead(in: [track(daysAgo: 2, startHR: 140, topHR: 158)], at: location(metersBeforeFoot: 300), heading: 0))
    }

    func testPassesThatWentThisWayWithoutAClimbOutvoteOneThatSawIt() {
        let tracks = [track(daysAgo: 2, startHR: 140, topHR: 158), track(daysAgo: 4, startHR: 140, topHR: 158), flatTrack(daysAgo: 5), flatTrack(daysAgo: 6), flatTrack(daysAgo: 7)]
        XCTAssertNil(PlaceHistory.climbAhead(in: tracks, at: location(metersBeforeFoot: 300), heading: 0))
    }

    func testVisitsHereGiveTheLatestAndTheMedian() throws {
        let tracks = [track(daysAgo: 2, startHR: 140, topHR: 158), track(daysAgo: 5, startHR: 150, topHR: 162), track(daysAgo: 9, startHR: 130, topHR: 152)]
        let visits = try XCTUnwrap(PlaceHistory.visits(in: tracks, at: location(metersBeforeFoot: 0), heading: 0))
        XCTAssertEqual(visits.count, 3)
        XCTAssertEqual(visits.latestHeartRate, 140)
        XCTAssertEqual(visits.medianHeartRate, 140)
    }

    func testAPastWorkoutBecomesATrackWithItsSamplesAtEachFix() throws {
        let start = wholeSecondNow().addingTimeInterval(-86_400)
        let built = try XCTUnwrap(PlaceHistory.track(from: session(start: start, hillHR: 166)))
        XCTAssertEqual(built.date, start)
        let onHill = try XCTUnwrap(built.points.first { $0.heartRate == 166 })
        XCTAssertNotNil(onHill.altitudeMeters)
        XCTAssertGreaterThan(onHill.distanceAlongMeters, 0)
    }

    // MARK: - The forecast

    func testTheLowestLimitTheUserSetWins() {
        let limit = ClimbHeartRateForecast.limit(
            ceilings: [.init(metric: .heartRateBPM, condition: .greaterThan, value: 165), .init(metric: .heartRateZone, condition: .greaterThan, value: 3)],
            maxHR: 190, thresholdHeartRate: 167, thresholdIsUserSet: true
        )
        XCTAssertEqual(limit, .init(bpm: 152, source: .userLimit), "the top of zone 3 is 0.80 × 190")
    }

    func testWithoutALimitTheThresholdIsUsedAndSaysWhenItIsAnEstimate() {
        let limit = ClimbHeartRateForecast.limit(ceilings: [], maxHR: 190, thresholdHeartRate: 167, thresholdIsUserSet: false)
        XCTAssertEqual(limit, .init(bpm: 167, source: .estimatedThreshold))
    }

    func testAForecastNeedsTheRiseToCrossALimitTheUserIsUnder() {
        let limit = ClimbHeartRateForecast.Limit(bpm: 160, source: .threshold)
        let climb = climbAhead(distance: 250, rise: 16)
        XCTAssertEqual(ClimbHeartRateForecast.forecast(climb: climb, heartRate: 150, limit: limit)?.predictedHeartRate, 166)
        XCTAssertNil(ClimbHeartRateForecast.forecast(climb: climb, heartRate: 140, limit: limit), "140 + 16 stays under 160")
        XCTAssertNil(ClimbHeartRateForecast.forecast(climb: climb, heartRate: 162, limit: limit), "already over: the breach alert's job")
        XCTAssertNil(ClimbHeartRateForecast.forecast(climb: climbAhead(distance: 250, rise: 3), heartRate: 158, limit: limit), "a 3-beat rise is noise")
    }

    // MARK: - The spoken cue

    func testTheCueIsSpokenBeforeTheClimbWhenTheRiseWouldCrossTheThreshold() throws {
        var ctx = context(heartRate: 150, speed: 1.4)
        ctx.historyClimbAhead = climbAhead(distance: 140, rise: 16)
        ctx.thresholdHeartRate = 160
        ctx.thresholdHeartRateIsUserSet = true
        let engine = WorkoutTriggerEngine(rules: [WorkoutTriggerEngine.climbHeartRateForecastRule()])
        let event = try XCTUnwrap(engine.evaluate(context: ctx).first)
        XCTAssertEqual(event.ruleID, "climb.heartRateForecast")
        XCTAssertEqual(event.tier, .spoken)
        XCTAssertEqual(event.message, "Hill in 150 meters, about 10 percent. It has taken your heart rate up 16 beats before, which would put you at 166, over your threshold of 160. Ease off now.")
    }

    func testTheCueWaitsUntilTheClimbIsAboutTwoMinutesAway() {
        XCTAssertFalse(WorkoutTriggerEngine.inSpeakingWindow(400, speed: 1.4), "a walker is about 5 minutes from it")
        XCTAssertTrue(WorkoutTriggerEngine.inSpeakingWindow(400, speed: 3.5))
        XCTAssertFalse(WorkoutTriggerEngine.inSpeakingWindow(30, speed: 3.5), "too late to ease off")
    }

    // MARK: - Mid-workout questions without a model

    func testLiveQuestionsMatchOnlyDuringAWorkout() {
        for question in ["How am I doing on this hill compared to last time?", "Should I ease off?", "Is it just the climb?", "What's ahead?", "Where am I?", "What's my heart rate?"] {
            XCTAssertNotNil(DeterministicIntent.matchedPattern(for: question, live: true), question)
        }
        XCTAssertNil(DeterministicIntent.matchedPattern(for: "Should I ease off?"), "no workout: the model answers")
    }

    func testHowAmIDoingMeansTheWorkoutDuringOne() {
        XCTAssertEqual(DeterministicIntent.matchedPattern(for: "how am I doing", live: true)?.pattern.id, "live_summary")
        XCTAssertEqual(DeterministicIntent.matchedPattern(for: "how am I doing")?.pattern.id, "recovery_score_today")
    }

    func testThisSpotIsComparedWithThePastPasses() throws {
        var live = snapshot(heartRate: 158, paceSecPerKm: 340)
        live.visitsHere = PlaceHistory.Visits(count: 4, medianPaceSecPerKm: 360, medianHeartRate: 164, latestDate: Date(), latestPaceSecPerKm: 355, latestHeartRate: 166)
        let answer = try XCTUnwrap(DeterministicIntent.tryMatch("how am I doing on this hill compared to the last two weeks", in: matchContext(live)))
        XCTAssertTrue(answer.contains("Over your last 4 passes here"), answer)
        XCTAssertTrue(answer.contains("faster than usual"), answer)
        XCTAssertTrue(answer.contains("Heart rate 6 beats lower."), answer)
    }

    func testEaseOffSaysTheClimbWillTakeYouOver() throws {
        var live = snapshot(heartRate: 150, paceSecPerKm: 340)
        live.historyClimbAhead = climbAhead(distance: 300, rise: 16)
        live.thresholdHeartRate = 160
        live.thresholdHeartRateIsUserSet = false
        let answer = try XCTUnwrap(DeterministicIntent.tryMatch("should I ease off", in: matchContext(live)))
        XCTAssertTrue(answer.contains("over your estimated threshold of 160"), answer)
    }

    func testEaseOffSaysYoureFineWhenNothingWillCrossTheLimit() throws {
        var live = snapshot(heartRate: 140, paceSecPerKm: 340)
        live.thresholdHeartRate = 160
        live.thresholdHeartRateIsUserSet = true
        let answer = try XCTUnwrap(DeterministicIntent.tryMatch("should I ease off", in: matchContext(live)))
        XCTAssertEqual(answer, "You're fine. Heart rate 140, 20 under your threshold of 160.")
    }

    func testItsTheClimbWhenTheGradeExplainsThePace() throws {
        var live = snapshot(heartRate: 158, paceSecPerKm: 340, grade: 6)
        live.gradeAdjustedPaceSecPerKm = 302
        let answer = try XCTUnwrap(DeterministicIntent.tryMatch("is it just the climb", in: matchContext(live)))
        XCTAssertTrue(answer.hasPrefix("It's the climb."), answer)
    }

    func testWithoutTheNumbersTheQuestionGoesToTheModel() {
        XCTAssertNil(DeterministicIntent.tryMatch("how am I doing on this hill compared to last time", in: matchContext(snapshot(heartRate: 150, paceSecPerKm: 340))))
    }

    // MARK: - The live record

    /// The one record the model reads mid-run says where the user is, what is
    /// ahead on the route, the weather, and that the heart rate is the
    /// Watch's once the strap goes silent; each distance and speed comes in
    /// the user's units too.
    func testTheLiveRecordSaysWhereTheUserIsWhatIsAheadAndWhichSensorTheHeartRateIsFrom() async throws {
        var live = snapshot(heartRate: 171, paceSecPerKm: 393, grade: 4.5)
        live.currentRoadName = "Lighthouse Road"
        live.currentNearestCrossStreet = "Mill Street"
        live.recognizedRouteName = "Harbor Loop"
        live.heartRateFromWatch = true
        live.routeTopology = .init(
            climbsAhead: [.init(distanceToStartMeters: 200, lengthMeters: 1_000, gainMeters: 45, gradePercent: 4.5, roadName: "Lighthouse Road")],
            totalAscentRemainingMeters: 45, peakAltitudeMeters: 55, altitudeAboveRouteMinMeters: 0, steepestGradeAheadPercent: 4.5,
            metersToPeak: 1_200, turnsAhead: [.init(distanceMeters: 1_200, bearingChangeDegrees: -90, direction: "left")]
        )
        let (broker, services) = isolatedLive()
        broker.publish(live)
        let registry = AppFactResolverFactory.build(archive: SessionArchive(directory: temporaryDirectory()), settings: { UserSettings() }, services: services)
        let value = await CompactToolRouter(registry: registry).resolveTool(name: "get_workout_live", argsJSON: #"{"field":"snapshot"}"#)
        guard case let .record(fields) = value else { return XCTFail("expected the live record, got \(value)") }
        XCTAssertEqual(text(fields["road"]), "Lighthouse Road")
        XCTAssertEqual(text(fields["nearest_cross_street"]), "Mill Street")
        XCTAssertEqual(text(fields["recognized_route"]), "Harbor Loop")
        XCTAssertEqual(text(fields["hr_source"]), "watch")
        guard case let .list(climbs)? = fields["climbs_ahead"], case let .record(climb)? = climbs.first else { return XCTFail("the climb ahead is named") }
        XCTAssertEqual(text(climb["road"]), "Lighthouse Road")
        XCTAssertNotNil(climb["distance_to_start_display"], "the climb's distance comes in the user's units")
        XCTAssertNotNil(fields["distance_display"], "distance_meters comes in the user's units")
        XCTAssertNotNil(fields["current_speed_display"], "speed comes in the user's units")
        guard case let .list(splits)? = fields["recent_split_pace_displays"] else { return XCTFail("each split pace comes in the user's units") }
        XCTAssertEqual(splits.count, 2)
        guard case let .list(turns)? = fields["turns_ahead"], case let .record(turn)? = turns.first else { return XCTFail("the turn ahead is listed") }
        XCTAssertNil(turn["onto"], "a turn whose street is unknown names none")
        XCTAssertEqual(number(fields["average_pace_sec_per_km"]), 336, "840 s over 2.5 km")
        XCTAssertEqual(number(fields["average_hr_bpm"]), 157, "2,200 beats over 14 minutes")
        XCTAssertEqual(number(fields["hr_percent_of_max"]), 91, "171 of 188")
    }

    /// Paused, the erg's strokes, the heart-rate slope, what the spoken coach
    /// said and whether the climb ahead will cross the limit all reach the
    /// one record the model reads.
    func testTheLiveRecordCarriesPauseErgSlopeCoachCuesAndTheClimbForecast() async throws {
        var live = snapshot(heartRate: 160, paceSecPerKm: 400)
        live.workoutPaused = true
        live.workoutAutoPaused = false
        live.ergStrokeRateSPM = 28
        live.ergStrokeCount = 412
        live.ergDragFactor = 118
        live.recentHRSlopeBpm = 1.23
        live.recentCoachCues = [LiveCoachCue(said: "Heart rate is drifting up.", ruleID: "hr.drift", saidAt: live.snapshotAt.addingTimeInterval(-30))]
        live.historyClimbAhead = climbAhead(distance: 250, rise: 15)
        live.thresholdHeartRate = 170
        let (broker, services) = isolatedLive()
        broker.publish(live)
        let registry = AppFactResolverFactory.build(archive: SessionArchive(directory: temporaryDirectory()), settings: { UserSettings() }, services: services)
        guard case let .record(fields) = await CompactToolRouter(registry: registry).resolveTool(name: "get_workout_live", argsJSON: "{}") else { return XCTFail("expected the live record") }
        guard case .boolean(true)? = fields["paused"] else { return XCTFail("paused") }
        XCTAssertEqual(number(fields["stroke_rate_spm"]), 28)
        XCTAssertEqual(number(fields["stroke_count"]), 412)
        XCTAssertEqual(number(fields["drag_factor"]), 118)
        XCTAssertEqual(number(fields["split_sec_per_500m"]), 172, "500 m at 2.9 m/s")
        XCTAssertEqual(number(fields["recent_hr_slope_bpm"]), 1.2)
        guard case let .list(cues)? = fields["recent_coach_cues"], case let .record(cue)? = cues.first else { return XCTFail("the coach's last cue") }
        XCTAssertEqual(text(cue["said"]), "Heart rate is drifting up.")
        XCTAssertEqual(text(cue["rule"]), "hr.drift")
        XCTAssertEqual(number(cue["seconds_ago"]), 30)
        guard case let .record(forecast)? = fields["climb_forecast"] else { return XCTFail("160 bpm plus a 15 bpm climb crosses 170") }
        XCTAssertEqual(number(forecast["predicted_hr_bpm"]), 175)
        XCTAssertEqual(number(forecast["limit_bpm"]), 170)
    }

    private func number(_ value: FactValue?) -> Double? {
        switch value {
        case let .double(number)?: number
        case let .integer(number)?: Double(number)
        default: nil
        }
    }

    // MARK: - Workout controls

    /// The coach can pause, mute and add alerts only while a workout is
    /// recording, and an alert added mid-workout joins the others.
    func testWorkoutControlsNeedARecordingAndAnAddedAlertJoinsTheOthers() async throws {
        let registry = AppFactResolverFactory.build(archive: SessionArchive(directory: temporaryDirectory()), settings: { UserSettings() }, services: FactServices(.current))
        XCTAssertTrue(CompactToolRouter.schema(registry: registry).contains { $0.name == "workout_control" }, "the control is offered to the model")
        let value = await CompactToolRouter(registry: registry).resolveTool(name: "workout_control", argsJSON: #"{"do":"pause"}"#)
        if FactServices(.current).recorderBox.recorder.map({ if case .recording = $0.lifecycle.phase { true } else { false } }) != true {
            guard case .missing(.notRecorded, _) = value else { return XCTFail("nothing to pause without a recording, got \(value)") }
        }
        let first = try XCTUnwrap(WorkoutThreshold.parsePlainText("keep my heart rate under 150"))
        var watch = WorkoutThresholdWatch(thresholds: [first])
        watch.record(first, breached: true)
        let added = try XCTUnwrap(WorkoutThreshold.parsePlainText("tell me at 5 miles"))
        watch.add(added)
        XCTAssertEqual(watch.thresholds.map(\.id), [first.id, added.id])
        XCTAssertEqual(watch.breachSec[first.id], 1, "adding an alert keeps the others' breach counts")
    }

    // MARK: - Turns by name

    /// A route east along Harbor Street that turns north up Lighthouse Road:
    /// the road graph names the street the turn goes onto, and the turns
    /// ahead carry it.
    func testATurnIsNamedByTheStreetItGoesOnto() async throws {
        let base = CLLocationCoordinate2D(latitude: 36.5, longitude: -45.0)
        let perLon = metersPerDegree * cos(base.latitude * .pi / 180)
        func point(east: Double, north: Double) -> CLLocation {
            CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: base.latitude + north / metersPerDegree, longitude: base.longitude + east / perLon),
                altitude: 10, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: Date(timeIntervalSince1970: east + north)
            )
        }
        let track = stride(from: 0.0, through: 300, by: 10).map { point(east: $0, north: 0) } + stride(from: 10.0, through: 300, by: 10).map { point(east: 300, north: $0) }
        let route = Route.fromGPX(name: "corner", track: track)
        let graph = RoadGraphService(overpass: OverpassClient(minRequestGap: 0, transport: Self.overpass(cornerAt: base, perLon: perLon)))
        let turnNames = RouteTurnNames()
        XCTAssertEqual(turnNames.names(for: route, roadGraph: graph), [:], "the names are looked up in the background")
        var names: [Int: String] = [:]
        let deadline = Date().addingTimeInterval(10)
        while names.isEmpty, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            names = turnNames.names(for: route, roadGraph: graph)
        }
        let turns = WorkoutAIContextBuilder.computeUpcomingTurns(route: route, fromDistanceAlongMeters: 0, roadNames: names)
        XCTAssertTrue(turns.first?.direction.hasSuffix("left") == true, "a left turn, got \(String(describing: turns.first?.direction))")
        XCTAssertEqual(turns.first?.ontoRoadName, "Lighthouse Road")

        let other = Route.fromGPX(name: "another corner", track: track)
        XCTAssertNotEqual(other.id, route.id, "the fixture expects a second route")
        XCTAssertEqual(turnNames.names(for: other, roadGraph: graph), [:])
        XCTAssertEqual(turnNames.names(for: route, roadGraph: graph), [:], "the names of a route no longer asked about were kept")
    }

    /// Harbor Street running east from `base` and Lighthouse Road running
    /// north from 300 m along it, as the Overpass reply the road graph reads.
    private static func overpass(cornerAt base: CLLocationCoordinate2D, perLon: Double) -> HTTPTransport {
        let degreesNorth = 300 / UnitConstants.metersPerDegreeLatitude
        let corner = (base.latitude, base.longitude + 300 / perLon)
        let nodes: [(Int, Double, Double)] = [(1, base.latitude, base.longitude), (2, corner.0, corner.1), (3, corner.0 + degreesNorth, corner.1)]
        let geometry = { (ids: [Int]) in ids.map { id in nodes.first { $0.0 == id }.map { #"{"lat":\#($0.1),"lon":\#($0.2)}"# } ?? "" }.joined(separator: ",") }
        let ways = [
            #"{"type":"way","id":11,"nodes":[1,2],"geometry":[\#(geometry([1, 2]))],"tags":{"highway":"residential","name":"Harbor Street"}}"#,
            #"{"type":"way","id":12,"nodes":[2,3],"geometry":[\#(geometry([2, 3]))],"tags":{"highway":"residential","name":"Lighthouse Road"}}"#
        ]
        let points = nodes.map { #"{"type":"node","id":\#($0.0),"lat":\#($0.1),"lon":\#($0.2),"tags":{}}"# }
        let body = Data(#"{"version":0.6,"elements":[\#((ways + points).joined(separator: ","))]}"#.utf8)
        return HTTPTransport { request in
            (body, HTTPURLResponse(url: request.url ?? URL(fileURLWithPath: "/"), statusCode: 200, httpVersion: nil, headerFields: nil) ?? URLResponse())
        }
    }

    /// A broker of the test's own, in a container of its own, so no other
    /// test's live workout reaches this one.
    private func isolatedLive() -> (LiveWorkoutBroker, FactServices) {
        let dependencies = AppDependencies()
        let broker = LiveWorkoutBroker()
        dependencies.overrides.liveWorkoutBroker = broker
        return (broker, FactServices(dependencies))
    }

    private func text(_ value: FactValue?) -> String? {
        if case let .string(text) = value { return text }
        return nil
    }

    // MARK: - The live memory, end to end

    func testTheLiveMemoryReadsHistoryOffTheMainActorAndFindsTheClimb() async throws {
        let archive = SessionArchive(directory: temporaryDirectory())
        for (daysAgo, hillHR) in [(2, 166), (5, 164), (8, 168)] {
            try archive.archive(session(start: wholeSecondNow().addingTimeInterval(Double(-daysAgo) * 86_400), hillHR: hillHR), skipSameNightMerge: true)
        }
        let memory = LivePlaceMemory()
        let here = location(metersBeforeFoot: 300)
        var now = Date()
        let deadline = Date().addingTimeInterval(10)
        while memory.climbAhead == nil, Date() < deadline {
            memory.update(location: here, heading: 0, sessionStart: Date(), archive: archive, now: now)
            now = now.addingTimeInterval(LivePlaceMemory.refreshInterval)
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let climb = try XCTUnwrap(memory.climbAhead, "no climb found from three past runs")
        XCTAssertEqual(climb.passes, 3)
        XCTAssertNotNil(memory.visitsHere)
        let shaped = try XCTUnwrap(memory.climbAheadWithoutAppleHealth, "strap runs with GPS are the same as a training provider sees them")
        assertSameClimb(shaped, climb)
        XCTAssertEqual(memory.visitsHereWithoutAppleHealth, memory.visitsHere)
        memory.reset()
        XCTAssertNil(memory.climbAhead)
        XCTAssertNil(memory.climbAheadWithoutAppleHealth)
        XCTAssertNil(memory.visitsHereWithoutAppleHealth)
    }

    func testRunsAppleHealthSuppliedStayOutOfTheTrainingProvidersClimbAndVisits() async throws {
        let archive = SessionArchive(directory: temporaryDirectory())
        for (daysAgo, hillHR) in [(2, 166), (5, 164), (8, 168)] {
            var imported = session(start: wholeSecondNow().addingTimeInterval(Double(-daysAgo) * 86_400), hillHR: hillHR)
            imported.deviceProvenance = DeviceProvenance(
                deviceId: "healthkit-import", deviceModel: "Apple Health", firmwareVersion: nil,
                recordingMode: .imported, appVersion: "1", osVersion: "1", capturedAt: imported.startDate
            )
            try archive.archive(imported, skipSameNightMerge: true)
        }
        let memory = LivePlaceMemory()
        let here = location(metersBeforeFoot: 300)
        var now = Date()
        let deadline = Date().addingTimeInterval(10)
        while memory.climbAhead == nil, Date() < deadline {
            memory.update(location: here, heading: 0, sessionStart: Date(), archive: archive, now: now)
            now = now.addingTimeInterval(LivePlaceMemory.refreshInterval)
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNotNil(memory.climbAhead, "the whole history still finds the climb")
        XCTAssertNil(memory.climbAheadWithoutAppleHealth)
        XCTAssertNil(memory.visitsHereWithoutAppleHealth)
    }

    // MARK: - Heart rate paired with where it was taken

    func testWithoutStoredFixTimesAStopDoesNotShiftTheHeartRateOffTheHill() throws {
        try assertPairedWhereTaken(stopAndClimbSession(recordFixTimes: false, pausedAtStop: false))
    }

    func testStoredFixTimesArePutOnTheSampleClockAcrossAPause() throws {
        try assertPairedWhereTaken(stopAndClimbSession(recordFixTimes: true, pausedAtStop: true))
    }

    func testWithoutFixTimesAPauseStillPairsByAltitude() throws {
        try assertPairedWhereTaken(stopAndClimbSession(recordFixTimes: false, pausedAtStop: true))
    }

    /// Sample distance is the larger of GPS and pedometer: a pedometer that
    /// counted 100 m before the GPS locked and reads 25 % long throws a match
    /// by distance off, and the fixes' altitudes still place every one.
    func testAPedometerLedDistanceDoesNotMovePairingByAltitude() throws {
        try assertPairedWhereTaken(stopAndClimbSession(recordFixTimes: false, pausedAtStop: false, sampleDistance: { $0 * 1.25 + 100 }))
    }

    func testWithoutAltitudesTheFixesArePlacedByDistance() throws {
        try assertPairedWhereTaken(stopAndClimbSession(recordFixTimes: false, pausedAtStop: true, samplesCarryAltitude: false))
    }

    func testWithoutAltitudesADistanceThatDisagreesWithTheTrackPairsNothing() throws {
        let session = stopAndClimbSession(recordFixTimes: false, pausedAtStop: false, sampleDistance: { $0 * 1.5 }, samplesCarryAltitude: false)
        let built = try XCTUnwrap(PlaceHistory.track(from: session))
        XCTAssertTrue(built.points.allSatisfy { $0.heartRate == nil })
    }

    func testASpotOnTheHillReadsTheHeartRateTakenThere() throws {
        let session = stopAndClimbSession(recordFixTimes: false, pausedAtStop: false)
        let spot = CLLocation(latitude: foot.latitude + 150 / metersPerDegree, longitude: foot.longitude)
        let found = try XCTUnwrap(SegmentPointSampler.match(in: session, near: spot, radius: 30))
        guard case let .record(record) = found, case let .integer(heartRate) = record["hr_bpm_at_point"] else {
            return XCTFail("no heart rate at the spot: \(found)")
        }
        XCTAssertEqual(heartRate, 166)
    }

    // MARK: - Fixtures

    /// Every fix on the middle of the climb carries the climb's heart rate,
    /// and every fix on the approach the approach's.
    private func assertPairedWhereTaken(_ session: HRVSession, file: StaticString = #filePath, line: UInt = #line) throws {
        let built = try XCTUnwrap(PlaceHistory.track(from: session), file: file, line: line)
        for point in built.points {
            let pastFoot = point.distanceAlongMeters - 900
            if (20...280).contains(pastFoot) { XCTAssertEqual(point.heartRate, 166, "\(Int(pastFoot)) m up the hill", file: file, line: line) }
            if pastFoot < -20 { XCTAssertEqual(point.heartRate, 148, "\(Int(-pastFoot)) m before the hill", file: file, line: line) }
        }
    }

    /// Where a walk is `second`s in on the wall clock, in metres past the
    /// foot, and its heart rate: 300 s north at 3 m/s to the foot, a 300 s
    /// stop there, the 300 m climb in 100 s, then 300 s flat.
    private func stopAndClimb(at second: Int) -> (along: Double, heartRate: Int) {
        switch second {
        case ..<300: return (Double(second - 300) * 3, 148)
        case ..<600: return (0, 120)
        case ..<700: return (Double(second - 600) * 3, 166)
        default: return (Double(second - 600) * 3, 148)
        }
    }

    /// The stop-then-climb walk recorded: fixes every 10 s on the move and
    /// every 60 s while stopped, so evenly spread times would misplace them,
    /// and a sample every second, none while paused when the stop was a pause.
    /// Each sample carries the latest fix's altitude, as the recorder's do,
    /// and `sampleDistance` of the metres walked.
    private func stopAndClimbSession(
        recordFixTimes: Bool, pausedAtStop: Bool, sampleDistance: (Double) -> Double = { $0 }, samplesCarryAltitude: Bool = true
    ) -> HRVSession {
        let start = wholeSecondNow().addingTimeInterval(-86_400)
        var fixes: [CLLocation] = []
        var samples: [WorkoutSample] = []
        for second in 0..<1_000 {
            let (along, heartRate) = stopAndClimb(at: second)
            let stopped = (300..<600).contains(second)
            if second.isMultiple(of: stopped ? 60 : 10) {
                let coordinate = CLLocationCoordinate2D(latitude: foot.latitude + along / metersPerDegree, longitude: foot.longitude)
                let altitude = 150 + min(max(along, 0), 300) / 10 + Double(second % 7) * 0.3
                fixes.append(CLLocation(coordinate: coordinate, altitude: altitude, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: start.addingTimeInterval(Double(second))))
            }
            if stopped, pausedAtStop { continue }
            samples.append(WorkoutSample(
                offsetSec: pausedAtStop && second >= 600 ? second - 300 : second, heartRate: heartRate,
                distanceMeters: sampleDistance(along + 900), paceSecPerKm: stopped ? nil : 333,
                cadenceStepsPerMin: nil, altitudeMeters: samplesCarryAltitude ? fixes.last?.altitude : nil, alpha1: nil, mets: nil, powerWatts: nil
            ))
        }
        var session = HRVSession(startDate: start, tags: [], sessionType: .workout)
        session.endDate = start.addingTimeInterval(1_000)
        session.state = .complete
        var metadata = WorkoutMetadata(sport: .walk)
        metadata.gpsPolyline = WorkoutAnalyzer.encodePolyline(track: fixes)
        metadata.gpsFixTimes = recordFixTimes ? WorkoutAnalyzer.encodeFixTimes(track: fixes) : nil
        metadata.pauseSpans = pausedAtStop ? [WorkoutPauseSpan(atElapsed: 300, seconds: 300)] : nil
        metadata.samples = samples
        session.workoutMetadata = metadata
        return session
    }

    private func location(metersBeforeFoot meters: Double) -> CLLocation {
        CLLocation(latitude: foot.latitude - meters / metersPerDegree, longitude: foot.longitude)
    }

    /// A pass north: 600 m flat to the foot, 300 m at 10 % (30 m up) with
    /// the heart rate rising from `startHR` to `topHR`, then 200 m flat.
    private func track(daysAgo: Int, startHR: Int, topHR: Int) -> PlaceHistory.Track {
        let points = stride(from: -800.0, through: 500, by: 10).map { along -> PlaceHistory.Point in
            let climbed = min(max(along, 0), 300)
            let heartRate = startHR + Int(Double(topHR - startHR) * climbed / 300)
            return PlaceHistory.Point(
                latitude: foot.latitude + along / metersPerDegree, longitude: foot.longitude, altitudeMeters: 150 + climbed / 10,
                distanceAlongMeters: along + 800, heartRate: heartRate, paceSecPerKm: 360
            )
        }
        return PlaceHistory.Track(date: Date().addingTimeInterval(Double(-daysAgo) * 86_400), points: points)
    }

    private func flatTrack(daysAgo: Int) -> PlaceHistory.Track {
        let points = stride(from: -600.0, through: 500, by: 10).map { along in
            PlaceHistory.Point(
                latitude: foot.latitude + along / metersPerDegree, longitude: foot.longitude, altitudeMeters: 150,
                distanceAlongMeters: along + 600, heartRate: 140, paceSecPerKm: 360
            )
        }
        return PlaceHistory.Track(date: Date().addingTimeInterval(Double(-daysAgo) * 86_400), points: points)
    }

    private func climbAhead(distance: Double, rise: Int) -> PlaceHistory.ClimbAhead {
        PlaceHistory.ClimbAhead(distanceMeters: distance, lengthMeters: 300, gainMeters: 30, passes: 3, heartRateRise: rise, peakHeartRate: 160)
    }

    /// A 30-minute run north at 3 m/s with the same 10 % climb, recorded as
    /// a workout: GPS fixes every 10 s and a sample every second.
    private func session(start: Date, hillHR: Int) -> HRVSession {
        var fixes: [CLLocation] = []
        var samples: [WorkoutSample] = []
        for second in 0...1_800 {
            let along = Double(second) * 3 - 900
            let altitude = 150 + min(max(along, 0), 300) / 10
            let onHill = along >= 0 && along <= 300
            if second.isMultiple(of: 10) {
                let coordinate = CLLocationCoordinate2D(latitude: foot.latitude + along / metersPerDegree, longitude: foot.longitude)
                fixes.append(CLLocation(coordinate: coordinate, altitude: altitude, horizontalAccuracy: 5, verticalAccuracy: 5, timestamp: start.addingTimeInterval(Double(second))))
            }
            samples.append(WorkoutSample(
                offsetSec: second, heartRate: onHill ? hillHR : 148, distanceMeters: Double(second) * 3, paceSecPerKm: 333,
                cadenceStepsPerMin: 168, altitudeMeters: altitude, alpha1: nil, mets: nil, powerWatts: nil
            ))
        }
        var session = HRVSession(startDate: start, tags: [], sessionType: .workout)
        session.endDate = start.addingTimeInterval(1_800)
        session.state = .complete
        var metadata = WorkoutMetadata(sport: .run)
        metadata.gpsPolyline = WorkoutAnalyzer.encodePolyline(track: fixes)
        metadata.gpsFixTimes = WorkoutAnalyzer.encodeFixTimes(track: fixes)
        metadata.samples = samples
        // Saved with its rows marked, none of them the pedometer's: every
        // pace is the GPS's.
        metadata.pedometerOffsets = []
        session.workoutMetadata = metadata
        return session
    }

    /// The same climb, its distances read within a centimeter: each copy's
    /// distances are summed by `CLLocation.distance(from:)`, which does not
    /// return bit-identical results for the same coordinates on every call.
    private func assertSameClimb(_ shaped: PlaceHistory.ClimbAhead, _ whole: PlaceHistory.ClimbAhead, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(shaped.distanceMeters, whole.distanceMeters, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(shaped.lengthMeters, whole.lengthMeters, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(shaped.gainMeters, whole.gainMeters, file: file, line: line)
        XCTAssertEqual(shaped.passes, whole.passes, file: file, line: line)
        XCTAssertEqual(shaped.heartRateRise, whole.heartRateRise, file: file, line: line)
        XCTAssertEqual(shaped.peakHeartRate, whole.peakHeartRate, file: file, line: line)
    }

    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FloLiveAnswersTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                // swallow-ok: a test that archived nothing leaves no directory to remove.
            }
        }
        return directory
    }

    private func matchContext(_ live: AssistantContext.LiveWorkoutSnapshot) -> DeterministicIntent.MatchContext {
        DeterministicIntent.MatchContext(now: Date(), archive: SessionArchive(directory: temporaryDirectory()), userSettings: UserSettings(), liveWorkout: live)
    }

    private func snapshot(heartRate: Int, paceSecPerKm: Double, grade: Double? = nil) -> AssistantContext.LiveWorkoutSnapshot {
        AssistantContext.LiveWorkoutSnapshot(
            sport: "Run", snapshotAt: Date(), sessionStartAt: Date().addingTimeInterval(-840), elapsedSeconds: 840, heartRate: heartRate, peakHR: heartRate, userMaxHR: 188,
            beatCount: 2_200, distanceMeters: 2_500, stepCount: 2_350, cadenceStepsPerMin: 168, elevationGainMeters: 18,
            alpha1: nil, alpha1Band: "Unknown", alpha1Status: "warmup", alpha1FitQualityR2: nil, strapConnected: true, strapSilentSec: nil,
            gpsFixCount: 84, gpsAccuracyMeters: 5, currentPaceSecPerKm: paceSecPerKm, currentSpeedMS: 2.9, powerWatts: nil, currentMETs: nil,
            recentSplitPaces: [328, 331], currentLatitude: foot.latitude, currentLongitude: foot.longitude, currentAltitudeMeters: 150,
            currentHeadingDegrees: 0, currentHeadingCardinal: "N", currentGradePercent: grade, unitsPreference: "metric", targetZone: nil
        )
    }

    private func context(heartRate: Int, speed: Double) -> WorkoutAIContext {
        WorkoutAIContext(
            sport: .run, nowAt: Date(), sessionStart: Date().addingTimeInterval(-600), elapsedSeconds: 600, heartRate: heartRate, peakHR: heartRate, userMaxHR: 190,
            hrDriftPercent: nil, alpha1: nil, band: .unknown, alpha1FitQuality: nil, alpha1Status: .warmup(fractionReady: 0), distanceMeters: 1_000,
            currentPaceSecPerKm: 700, currentSpeedMS: speed, cadenceStepsPerMin: nil, powerWatts: nil, footPodActive: false, currentMETs: nil, recentSplitPaces: [],
            currentLatitude: nil, currentLongitude: nil, currentAltitudeMeters: nil, currentHeadingDegrees: 0, gpsAccuracyMeters: nil, elevationGainMeters: 0,
            currentGradePercent: nil, upcomingClimb: nil, routeTopology: nil, weather: nil, strapConnected: true, strapSilentSec: nil, wristHeartRateLive: false,
            currentRoadName: nil, currentLocality: nil, currentAdministrativeArea: nil, currentCountryCode: nil, currentCompactAddress: nil,
            currentNearestCrossStreet: nil, currentNearestIntersection: nil, sessionAverageHR: nil, reverseSplitDeltaSecPerKm: nil, liveHRDriftPercent: nil,
            recentHRSlopeBpm: nil, aerobicDecouplingPercent: nil, cadenceDriftSpm: nil, gradeAdjustedPaceSecPerKm: nil, recentSplitGradeAdjustedPaces: [],
            projectedMinutesUntilFade: nil, historicalSportAvgPaceSecPerKm: nil, historicalSportAvgHR: nil, historicalSportAvgAlpha1: nil, historicalSportSampleCount: 0,
            todayRecoveryScore: nil, todayTrainingReadiness: nil, todayATL: nil, todayCTL: nil, todayTSB: nil, projectedDaysUntilFresh: nil,
            projectedTSBTomorrowSteadyState: nil, recoveryHoursNeeded: nil, zone1Sec: 0, zone2Sec: 0, zone3Sec: 0, zone4Sec: 0, zone5Sec: 0, dominantZone: nil,
            predictedRaceTime5KSec: nil, predictedRaceTime10KSec: nil, predictedRaceTimeHalfSec: nil, predictedRaceTimeMarathonSec: nil, userUnits: .metric,
            targetZone: nil, activeThresholds: [], thresholdBreachSec: [:]
        )
    }
}
