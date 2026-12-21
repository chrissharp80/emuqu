// The Coach Report's comparison with recent workouts: pace crossed with
// heart rate against the sport-wide baseline, and laps of the same route.

import CoreLocation
import Foundation

extension CoachReportGenerator {
    /// Nil when there is no history to compare against.
    static func historyComparison(
        session: HRVSession,
        meta: WorkoutMetadata,
        pastWorkouts: [HRVSession],
        units: UnitsPreference,
        userMaxHR: Int
    ) -> String? {
        guard !pastWorkouts.isEmpty else { return nil }
        return comparisonParagraph(
            session: session, meta: meta, pastWorkouts: pastWorkouts, units: units, userMaxHR: userMaxHR
        )
    }

    /// The cause-and-effect matrix: pace delta crossed with HR delta.
    ///
    /// Six combinations, each meaning something different — slower *and*
    /// higher HR is a freshness or heat signal; faster *and* lower HR is
    /// adaptation. The whole point of the section is that neither number means
    /// much without the other, which is why this reads as one table rather than
    /// two independent checks.
    static func paceVsHeartRateSentences(
        paceDeltaSecPerKm: Double?,
        hrDelta: Double?,
        todayPaceSecPerKm: Double?,
        todayAvgHR: Double?,
        sport _: Sport,
        units: UnitsPreference
    ) -> [String] {
        guard let pd = paceDeltaSecPerKm else { return [] }
        guard let hd = hrDelta else { return [paceOnlySentence(pd, units: units)] }
        let sentence = combinationSentence(
            pace: PaceDelta(secPerKm: pd, units: units), hrDelta: hd,
            todayPaceSecPerKm: todayPaceSecPerKm, todayAvgHR: todayAvgHR, units: units
        )
        return sentence.map { [$0] } ?? []
    }

    /// A pace difference in the user's unit, ready to quote ("12 sec/km").
    struct PaceDelta {
        let secPerKm: Double
        let text: String

        init(secPerKm: Double, units: UnitsPreference) {
            self.secPerKm = secPerKm
            // `.auto` follows the locale, as every other pace does.
            let imperial = units.resolved == .imperial
            let seconds = abs(Int((imperial ? secPerKm * 1.609344 : secPerKm).rounded()))
            text = imperial
                ? String(localized: "\(seconds) sec/mi", bundle: LanguageManager.appBundle)
                : String(localized: "\(seconds) sec/km", bundle: LanguageManager.appBundle)
        }

        var isFaster: Bool { secPerKm < 0 }
    }

    /// With no HR to cross it against, pace alone is all that can be said.
    private static func paceOnlySentence(_ pd: Double, units: UnitsPreference) -> String {
        let delta = PaceDelta(secPerKm: pd, units: units).text
        return pd < 0
            ? String(localized: "Pace was \(delta) faster than usual for this sport.", bundle: LanguageManager.appBundle)
            : String(localized: "Pace was \(delta) slower than usual for this sport.", bundle: LanguageManager.appBundle)
    }

    /// The six-way matrix. Each cell means something different, which is the
    /// whole point of the section — neither number says much without the other.
    private static func combinationSentence(
        pace: PaceDelta,
        hrDelta hd: Double,
        todayPaceSecPerKm: Double?,
        todayAvgHR: Double?,
        units: UnitsPreference
    ) -> String? {
        let pd = pace.secPerKm
        if abs(pd) < 5, abs(hd) < 2 {
            let paceText = units.formatPace(secondsPerMeter: (todayPaceSecPerKm ?? 0) / 1_000) ?? "—"
            let bpm = Int(round(todayAvgHR ?? 0))
            return String(localized: "Both your pace (\(paceText)) and HR (\(bpm) bpm) were right on your usual numbers for this sport. Boring is good — it means recovery is steady.", bundle: LanguageManager.appBundle)
        }
        if abs(pd) >= 5, abs(hd) >= 2 { return bothChangedSentence(pace: pace, hrDelta: hd) }
        if abs(pd) >= 5 { return paceOnlyChangedSentence(pace: pace) }
        if abs(hd) >= 2 { return heartRateOnlyChangedSentence(hrDelta: hd) }
        return nil
    }

    /// Pace and HR both moved: four cells, one per direction pair.
    private static func bothChangedSentence(pace: PaceDelta, hrDelta hd: Double) -> String {
        let delta = pace.text, bpm = Int(abs(hd.rounded()))
        switch (pace.isFaster, hd > 0) {
        case (false, true):
            return String(localized: "Your pace was \(delta) slower AND your HR was \(bpm) bpm higher — that combination is a freshness or environmental signal. Either you came in fatigued (TSB negative), it was hotter or more humid than your average session, or you didn't fuel as well. The body had to ask the heart to work harder for less output.", bundle: LanguageManager.appBundle)
        case (false, false):
            return String(localized: "You were \(delta) slower but your HR was actually \(bpm) bpm lower — that's a deliberate-easy signal. You held back, and the body responded with less cardiac demand. Good sign of autonomic recovery.", bundle: LanguageManager.appBundle)
        case (true, false):
            return String(localized: "You were \(delta) faster AND your HR was \(bpm) bpm lower — that's a clean fitness signal. Same effort, more output. This is what training adaptation looks like.", bundle: LanguageManager.appBundle)
        case (true, true):
            return String(localized: "You went \(delta) faster but it cost you \(bpm) bpm more HR — you pushed harder than usual. Acceptable for a key session, less so for what was supposed to be easy.", bundle: LanguageManager.appBundle)
        }
    }

    private static func paceOnlyChangedSentence(pace: PaceDelta) -> String {
        let delta = pace.text
        return pace.isFaster
            ? String(localized: "Pace was \(delta) faster than usual for this sport. HR was within normal range, so the change is likely intentional pacing rather than a physiology shift.", bundle: LanguageManager.appBundle)
            : String(localized: "Pace was \(delta) slower than usual for this sport. HR was within normal range, so the change is likely intentional pacing rather than a physiology shift.", bundle: LanguageManager.appBundle)
    }

    private static func heartRateOnlyChangedSentence(hrDelta hd: Double) -> String {
        let bpm = Int(abs(hd.rounded()))
        return hd > 0
            ? String(localized: "Pace was on baseline but HR was \(bpm) bpm higher — for the same workload, that suggests lingering fatigue, heat, or under-fueling. Worth comparing with how you felt.", bundle: LanguageManager.appBundle)
            : String(localized: "Pace was on baseline but HR was \(bpm) bpm lower — for the same workload, that suggests you came in fresher than usual. Worth comparing with how you felt.", bundle: LanguageManager.appBundle)
    }

    /// Like-for-like comparison against previous laps of the same recognised
    /// route in the same sport, where terrain is identical and the read is
    /// therefore cleaner than the sport-wide baseline above. A ride on the
    /// route a run is compared with is not a lap of it.
    static func routeComparisonSentences(
        session: HRVSession,
        meta: WorkoutMetadata,
        pastWorkouts: [HRVSession],
        units: UnitsPreference
    ) -> [String] {
        guard let routeName = meta.recognizedRouteName, !routeName.isEmpty else { return [] }
        let routePeers = pastWorkouts.filter { isSameRoute($0, routeName: routeName, sport: meta.sport) }.prefix(20)
        guard routePeers.count >= 2 else {
            return [String(localized: "First (or near-first) outing on \(routeName) — once you have 3-4 sessions there, route-specific comparisons get reliable.", bundle: LanguageManager.appBundle)]
        }
        guard let dist = meta.distanceMeters, dist > 100,
              let dur = session.activeWorkoutSeconds, dur > 60,
              let routeAvgPace = averageRoutePace(Array(routePeers))
        else { return [] }
        return [routeLapSentence(
            routeName: routeName,
            pace: PaceDelta(secPerKm: dur * 1_000.0 / dist - routeAvgPace, units: units)
        )]
    }

    /// Whether `candidate` is an earlier lap of `routeName`: the recogniser
    /// matched it to the same named route, and, when `sport` is given, it was
    /// the same sport.
    static func isSameRoute(_ candidate: HRVSession, routeName: String, sport: Sport?) -> Bool {
        guard let meta = candidate.workoutMetadata, meta.recognizedRouteName == routeName else { return false }
        return sport.map { meta.sport == $0 } ?? true
    }

    /// Distance-weighted average pace across prior laps of the same route. Nil
    /// when none of them recorded enough distance to be worth comparing.
    private static func averageRoutePace(_ routePeers: [HRVSession]) -> Double? {
        var totalDist: Double = 0
        var totalDur: Double = 0
        for prior in routePeers {
            guard let pd = prior.workoutMetadata?.distanceMeters, pd > 100,
                  let pdur = prior.activeWorkoutSeconds, pdur > 60 else { continue }
            totalDist += pd
            totalDur += pdur
        }
        guard totalDist > 100 else { return nil }
        return totalDur * 1_000.0 / totalDist
    }

    /// Within five seconds of the usual lap reads as "the same", not as a
    /// change worth narrating.
    private static func routeLapSentence(routeName: String, pace: PaceDelta) -> String {
        guard abs(pace.secPerKm) >= 5 else {
            return String(localized: "On \(routeName), you were within seconds of your typical lap — a like-for-like read since the terrain is identical.", bundle: LanguageManager.appBundle)
        }
        let delta = pace.text
        return pace.isFaster
            ? String(localized: "On \(routeName) specifically, you were \(delta) faster than your typical lap on this exact route — that's a like-for-like comparison since terrain is identical.", bundle: LanguageManager.appBundle)
            : String(localized: "On \(routeName) specifically, you were \(delta) slower than your typical lap on this exact route — that's a like-for-like comparison since terrain is identical.", bundle: LanguageManager.appBundle)
    }

    static func comparisonParagraph(
        session: HRVSession,
        meta: WorkoutMetadata,
        pastWorkouts: [HRVSession],
        units: UnitsPreference,
        userMaxHR _: Int
    ) -> String? {
        let sportPeers = pastWorkouts.filter { $0.workoutMetadata?.sport == meta.sport }.prefix(30)
        guard sportPeers.count >= 2 else { return thinHistoryParagraph(meta: meta, pastWorkouts: pastWorkouts) }
        let baselines = WorkoutHistoryBaselines.compute(from: Array(sportPeers), sport: meta.sport, limit: 30)
        guard baselines.sampleCount >= 2 else { return nil }
        let deltas = comparisonDeltas(session: session, meta: meta, baselines: baselines)
        let sentences = paceVsHeartRateSentences(
            paceDeltaSecPerKm: deltas.paceDelta, hrDelta: deltas.hrDelta,
            todayPaceSecPerKm: deltas.todayPace, todayAvgHR: deltas.todayAvgHR,
            sport: meta.sport, units: units
        ) + routeComparisonSentences(session: session, meta: meta, pastWorkouts: pastWorkouts, units: units)
        guard !sentences.isEmpty else { return nil }
        let body = sentences.joined(separator: " ")
        return String(localized: "**How it compared:** \(body)", bundle: LanguageManager.appBundle)
    }

    /// Sport history too thin for a baseline. The route is called a first
    /// outing only when no earlier workout of any sport is on it; otherwise
    /// the route sentence's "first (or near-first)" wording is used.
    static func thinHistoryParagraph(meta: WorkoutMetadata, pastWorkouts: [HRVSession]) -> String? {
        guard let routeName = meta.recognizedRouteName, !routeName.isEmpty else { return nil }
        guard pastWorkouts.contains(where: { isSameRoute($0, routeName: routeName, sport: nil) }) else {
            return String(localized: "**How it compared:** first time on \(routeName) in your archive, so no route baseline yet. Sport-wide history is also too thin to compare confidently — give it a few more sessions.", bundle: LanguageManager.appBundle)
        }
        let body = String(localized: "First (or near-first) outing on \(routeName) — once you have 3-4 sessions there, route-specific comparisons get reliable.", bundle: LanguageManager.appBundle)
        return String(localized: "**How it compared:** \(body)", bundle: LanguageManager.appBundle)
    }

    /// Today's session measured against the sport-wide baseline. Any field can
    /// be nil when the session didn't record enough to compare.
    struct ComparisonDeltas {
        let paceDelta: Double?
        let hrDelta: Double?
        let todayPace: Double?
        let todayAvgHR: Double?
    }

    /// Today's pace and HR against the sport-wide baseline.
    private static func comparisonDeltas(
        session: HRVSession,
        meta: WorkoutMetadata,
        baselines: WorkoutHistoryBaselines
    ) -> ComparisonDeltas {
        let todayAvgHR = meanHeartRate(meta)
        var todayPace: Double?
        var paceDelta: Double?
        if let p = baselines.avgPaceSecPerKm,
           let dist = meta.distanceMeters, dist > 100,
           let dur = session.activeWorkoutSeconds, dur > 60 {
            todayPace = dur * 1_000.0 / dist
            paceDelta = (todayPace ?? 0) - p
        }
        let hrDelta = (baselines.avgHR).flatMap { base in todayAvgHR.map { $0 - base } }
        return ComparisonDeltas(paceDelta: paceDelta, hrDelta: hrDelta, todayPace: todayPace, todayAvgHR: todayAvgHR)
    }
}
