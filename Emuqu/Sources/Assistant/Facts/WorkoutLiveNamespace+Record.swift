import Foundation

// The live record's fields beyond the sensor numbers: where the user is and
// what is ahead, the run so far, pause and erg state, the spoken coach's
// cues, the climb forecast, and how today compares with past passes.
extension WorkoutLiveNamespace {
    static let snapshotDescription = """
    Full live-workout state in one record: sport, elapsed, HR, pace, α1, distance, cadence, elevation gain, GPS position + heading + grade, units preference, strap status, plus today_atl/today_ctl/today_tsb and some forecasts. \
    Also where the user is and what is ahead: road, nearest_cross_street, locality, heading_cardinal, recognized_route, route_total_distance_meters, weather_temperature_c, weather_feels_like_c, \
    weather_wind_kmh, weather_humidity_percent, weather_conditions, climbs_ahead and turns_ahead on the saved route (distance_to_start_meters, length_meters, gain_meters, grade_percent, road; distance_meters, \
    direction, onto: the street the turn goes onto), route_ascent_remaining_meters, route_distance_to_peak_meters, and hr_source ('strap', or 'watch' when the strap has gone silent and the Watch's optical heart rate stands in). \
    The run so far: average_pace_sec_per_km (elapsed time over distance), average_hr_bpm, and hr_percent_of_max (the heart rate now as a share of user_max_hr). \
    Also paused and auto_paused; on a rowing erg stroke_rate_spm, stroke_count, drag_factor and split_sec_per_500m; recent_hr_slope_bpm (heart rate rising or falling over the last minute); \
    climb_forecast (when the climb ahead, by what it did on earlier passes, will take the heart rate over the limit: climb_distance_meters, expected_rise_bpm, predicted_hr_bpm, limit_bpm, limit_is) \
    and recent_coach_cues (what the spoken coach said lately, with the rule behind it and seconds_ago: the answer to 'why did you tell me that'). \
    Each distance, elevation, pace, speed and temperature comes with a `…_display` in the user's units. \
    grade_percent is the road's grade where the user is now (negative downhill); alpha1_fit_r2 is the R² of the DFA fit behind α1, how much \
    of that window's variance the fit explains (low when an ectopic beat or an RR artifact dominated the window). \
    From the user's past GPS workouts, with or without a saved route: `climb_ahead_from_past_workouts` (the next climb this way, and `past_hr_rise_bpm`, what it did to their heart \
    rate) and `this_spot_in_past_workouts` (their pace and HR here before); with `threshold_hr` these answer 'should I ease off before this hill'. \
    Use this when answering any 'what's happening right now' question about the active workout. IMPORTANT for training load: `today_atl` / `today_ctl` / `today_tsb` are the CURRENT values the user sees on their Dashboard — those \
    are the answer to 'what's my TSB/ATL/CTL'. `projected_tsb_tomorrow_steady_state` is a FORECAST for tomorrow after rest — NEVER quote it as the current TSB (doing so makes the number look like it swung).
    """

    /// Where the user is, the route recognised, the weather, and which sensor
    /// the heart rate is from, so the one record answers "where am I" and
    /// "is this my strap" as well as the numbers.
    static func placeFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        var rec: [String: FactValue] = ["hr_source": .string(s.heartRateFromWatch == true ? "watch" : "strap")]
        if let road = s.currentRoadName { rec["road"] = .string(road) }
        if let cross = s.currentNearestCrossStreet { rec["nearest_cross_street"] = .string(cross) }
        if let locality = s.currentLocality { rec["locality"] = .string(locality) }
        if let cardinal = s.currentHeadingCardinal { rec["heading_cardinal"] = .string(cardinal) }
        if let route = s.recognizedRouteName { rec["recognized_route"] = .string(route) }
        if let total = s.routeTotalDistanceMeters { rec["route_total_distance_meters"] = .double(total) }
        if let weather = s.weather {
            rec["weather_temperature_c"] = .double(weather.temperatureC)
            if let feels = weather.apparentTemperatureC { rec["weather_feels_like_c"] = .double(feels) }
            rec["weather_wind_kmh"] = .double(weather.windKMH)
            rec["weather_humidity_percent"] = .double(weather.humidityPercent)
            rec["weather_conditions"] = .string(weather.conditions)
        }
        return rec
    }

    /// The run so far: average pace (elapsed time over distance, pauses
    /// included), average heart rate (beats over elapsed minutes), and the
    /// heart rate now as a share of the user's max.
    static func runSoFarFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        var rec: [String: FactValue] = [:]
        if s.distanceMeters >= 100, s.elapsedSeconds > 0 {
            rec["average_pace_sec_per_km"] = .double((Double(s.elapsedSeconds) / s.distanceMeters * 1_000).rounded())
        }
        if s.elapsedSeconds >= 60, s.beatCount > 0 {
            rec["average_hr_bpm"] = .integer(Int((Double(s.beatCount) * 60 / Double(s.elapsedSeconds)).rounded()))
        }
        if let hr = s.heartRate, s.userMaxHR > 0 {
            rec["hr_percent_of_max"] = .integer(Int((Double(hr) / Double(s.userMaxHR) * 100).rounded()))
        }
        return rec
    }

    /// Pause state, the erg's stroke data on a row, the heart-rate slope
    /// over the last minute or so, and what the spoken coach said lately.
    static func sessionStateFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        var rec: [String: FactValue] = [:]
        if let paused = s.workoutPaused { rec["paused"] = .boolean(paused) }
        if let auto = s.workoutAutoPaused { rec["auto_paused"] = .boolean(auto) }
        if let rate = s.ergStrokeRateSPM { rec["stroke_rate_spm"] = .double(rate) }
        if let count = s.ergStrokeCount { rec["stroke_count"] = .integer(count) }
        if let drag = s.ergDragFactor { rec["drag_factor"] = .integer(drag) }
        if s.ergStrokeRateSPM != nil, let speed = s.currentSpeedMS, speed > 0 { rec["split_sec_per_500m"] = .double((500 / speed).rounded()) }
        if let slope = s.recentHRSlopeBpm { rec["recent_hr_slope_bpm"] = .double((slope * 10).rounded() / 10) }
        if !s.recentCoachCues.isEmpty {
            rec["recent_coach_cues"] = .list(s.recentCoachCues.map { cue in
                .record(["said": .string(cue.said), "rule": .string(cue.ruleID), "seconds_ago": .integer(max(0, Int(s.snapshotAt.timeIntervalSince(cue.saidAt))))])
            })
        }
        return rec
    }

    /// Whether the climb ahead, by what it did to the user's heart rate on
    /// earlier passes, will take them over their limit: the user's own
    /// ceiling, else their threshold heart rate. The same forecast the
    /// spoken climb warning uses.
    static func climbForecastFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        let limit = ClimbHeartRateForecast.limit(
            ceilings: s.activeThresholds.compactMap(ClimbHeartRateForecast.Ceiling.init), maxHR: s.userMaxHR,
            thresholdHeartRate: s.thresholdHeartRate, thresholdIsUserSet: s.thresholdHeartRateIsUserSet ?? false
        )
        guard let forecast = ClimbHeartRateForecast.forecast(climb: s.historyClimbAhead, heartRate: s.heartRate, limit: limit) else { return [:] }
        let source = switch forecast.limit.source {
        case .userLimit: "the user's own limit"
        case .threshold: "threshold heart rate"
        case .estimatedThreshold: "estimated threshold heart rate"
        }
        return ["climb_forecast": .record([
            "climb_distance_meters": .double(forecast.climb.distanceMeters), "expected_rise_bpm": .integer(forecast.rise),
            "predicted_hr_bpm": .integer(forecast.predictedHeartRate), "limit_bpm": .integer(forecast.limit.bpm), "limit_is": .string(source)
        ])]
    }

    /// The saved route's climbs and turns ahead, nearest first.
    static func routeAheadFields(_ s: AssistantContext.LiveWorkoutSnapshot) -> [String: FactValue] {
        guard let topology = s.routeTopology else { return [:] }
        var rec: [String: FactValue] = [
            "route_ascent_remaining_meters": .double(topology.totalAscentRemainingMeters),
            "route_distance_to_peak_meters": .double(topology.metersToPeak)
        ]
        rec["climbs_ahead"] = .list(topology.climbsAhead.map { climb in
            var item: [String: FactValue] = [
                "distance_to_start_meters": .double(climb.distanceToStartMeters), "length_meters": .double(climb.lengthMeters),
                "gain_meters": .double(climb.gainMeters), "grade_percent": .double(climb.gradePercent)
            ]
            if let road = climb.roadName { item["road"] = .string(road) }
            return .record(item)
        })
        rec["turns_ahead"] = .list(topology.turnsAhead.map { turn in
            var item: [String: FactValue] = ["distance_meters": .double(turn.distanceMeters), "direction": .string(turn.direction)]
            if let road = turn.ontoRoadName { item["onto"] = .string(road) }
            return .record(item)
        })
        return rec
    }

    /// One past pass with how today compares, computed here so the model
    /// states the gap instead of working it out: `seconds_ahead_of_then`
    /// (positive when today reached this spot sooner into the workout),
    /// `hr_bpm_vs_then` and `pace_sec_per_km_vs_then` (today minus then).
    static func comparedWithNow(_ match: FactValue, live s: AssistantContext.LiveWorkoutSnapshot) -> FactValue {
        guard case var .record(fields) = match else { return match }
        if case let .integer(then)? = fields["offset_sec_at_point"] { fields["seconds_ahead_of_then"] = .integer(then - s.elapsedSeconds) }
        if case let .integer(then)? = fields["hr_bpm_at_point"], let now = s.heartRate { fields["hr_bpm_vs_then"] = .integer(now - then) }
        if case let .double(then)? = fields["pace_sec_per_km_at_point"], let now = s.currentPaceSecPerKm {
            fields["pace_sec_per_km_vs_then"] = .double((now - then).rounded())
        }
        return .record(fields)
    }
}
