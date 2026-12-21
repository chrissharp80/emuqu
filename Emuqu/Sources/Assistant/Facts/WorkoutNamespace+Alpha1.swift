import Foundation

// DFA α1 across a workout, as the post-workout threshold cards read it: every
// crossing of the aerobic (0.75) and second (0.50) thresholds with the heart
// rate and pace there (`ThresholdCards.detectAlpha1Crossings`), the time in
// each α1 band (`Alpha1ReportCards.alpha1BandTotals`), and, across
// workouts, the heart rate at the first aerobic-threshold crossing: the
// personal aerobic-threshold estimate the LT1 card shows, as a trend.
extension WorkoutNamespace {
    var alpha1Entries: [FactEntry] {
        [alpha1CrossingsEntry, alpha1ThresholdTrendEntry]
    }

    private var alpha1CrossingsEntry: FactEntry {
        .parameterized(
            pattern: "workout.alpha1_crossings.by_date($date)",
            paramExample: "2026-04-21",
            description: """
            A workout's DFA α1 read as the post-workout threshold cards read it: crossings (each: kind 'down_aerobic' / 'up_aerobic' at 0.75, 'down_second' / 'up_second' at 0.50, \
            offset_sec, alpha1, hr_bpm, pace_sec_per_km), seconds_easy (α1 ≥ 0.75), seconds_moderate_hard (0.50–0.75), seconds_very_hard (< 0.50), and first_aerobic_crossing_hr_bpm \
            (the heart rate where α1 first fell through 0.75 and stayed: this workout's aerobic-threshold estimate). Same selector as workout.by_date.
            """,
            availability: { self.workoutAvailability() },
            resolve: { param, _ in self.alpha1Crossings(param) }
        )
    }

    private func alpha1Crossings(_ date: String) -> FactValue {
        withWorkout(date) { session in alpha1Record(session) }
    }

    @MainActor
    private func alpha1Record(_ session: HRVSession) -> FactValue {
        guard let samples = session.workoutMetadata?.samples, samples.contains(where: { $0.alpha1 != nil }) else {
            return .missing(reason: .notRecorded, detail: "no α1 on this workout (it needs the chest strap's beat-to-beat data)")
        }
        let settings = services.settings
        let bridge = UserSettingsBridge(
            userMaxHR: settings.effectiveMaxHR, weightKg: settings.effectiveBodyWeightKg, ftp: .current(settings),
            profileFromAppleHealth: CloudSessionPayload.ProfileFromAppleHealth(settings)
        )
        let crossings = ThresholdCards(session: session, settings: bridge).detectAlpha1Crossings(samples: samples)
        let bands = Alpha1ReportCards.alpha1BandTotals(samples: samples, shadows: Alpha1ReportCards.ectopicShadows(in: samples))
        var record: [String: FactValue] = [
            "date": .date(session.startDate), "seconds_easy": .integer(bands.belowAT1), "seconds_moderate_hard": .integer(bands.between),
            "seconds_very_hard": .integer(bands.aboveAT2), "crossings": .list(crossings.map(Self.crossingRecord))
        ]
        if let hr = bands.firstCrossing?.1 { record["first_aerobic_crossing_hr_bpm"] = .integer(hr) }
        return .record(record)
    }

    private static func crossingRecord(_ crossing: ThresholdCards.Alpha1Crossing) -> FactValue {
        let kind = switch crossing.kind {
        case .downAT1: "down_aerobic"
        case .upAT1: "up_aerobic"
        case .downAT2: "down_second"
        case .upAT2: "up_second"
        }
        var record: [String: FactValue] = ["kind": .string(kind), "offset_sec": .integer(crossing.offsetSec), "alpha1": .double((crossing.alpha1 * 100).rounded() / 100)]
        if let hr = crossing.hr { record["hr_bpm"] = .integer(hr) }
        if let pace = crossing.paceSecPerKm { record["pace_sec_per_km"] = .double(pace.rounded()) }
        return .record(record)
    }

    private var alpha1ThresholdTrendEntry: FactEntry {
        .parameterized(
            pattern: "workout.alpha1_threshold_trend($period)",
            paramExample: "last_90d",
            description: """
            The user's aerobic-threshold heart rate over a period from DFA α1: for each workout with α1, the heart rate where α1 first fell through 0.75 and stayed, oldest first \
            (workouts: date, sport, hr_bpm), with n, first_hr_bpm, last_hr_bpm, mean_hr_bpm and change_bpm (the mean of the last three minus the mean of the first three). A rising \
            aerobic-threshold heart rate is a sign of aerobic fitness improving. Use for 'is my aerobic threshold going up', 'what's my Zone 2 heart rate'.
            """,
            availability: { self.workoutAvailability() },
            resolve: { param, _ in self.alpha1ThresholdTrend(param) }
        )
    }

    @MainActor
    private func alpha1ThresholdTrend(_ period: String) -> FactValue {
        guard let interval = PeriodParser.interval(for: period, now: services.now) else { return PeriodParser.unknownPeriod(period) }
        let points: [(Date, String, Int)] = workoutEntries().filter { interval.containsBeforeEnd($0.date) }.sorted { $0.date < $1.date }.compactMap { entry in
            guard let session = archive.retrieveLightweightOrLog(entry.sessionId), let samples = session.workoutMetadata?.samples,
                  let hr = Alpha1ReportCards.alpha1BandTotals(samples: samples, shadows: Alpha1ReportCards.ectopicShadows(in: samples)).firstCrossing?.1 else { return nil }
            return (session.startDate, session.workoutMetadata?.sport.rawValue ?? "workout", hr)
        }
        guard let first = points.first, let last = points.last else {
            return .missing(reason: .notRecorded, detail: "no workout in \(period) crossed the aerobic threshold on α1")
        }
        let hrs = points.map { Double($0.2) }
        let change = hrs.suffix(3).reduce(0, +) / Double(min(3, hrs.count)) - hrs.prefix(3).reduce(0, +) / Double(min(3, hrs.count))
        return .record([
            "n": .integer(points.count), "first_hr_bpm": .integer(first.2), "last_hr_bpm": .integer(last.2),
            "mean_hr_bpm": .double((hrs.reduce(0, +) / Double(hrs.count) * 10).rounded() / 10), "change_bpm": .double((change * 10).rounded() / 10),
            "workouts": .list(points.map { .record(["date": .date($0.0), "sport": .string($0.1), "hr_bpm": .integer($0.2)]) })
        ])
    }
}
