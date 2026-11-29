import Foundation

// Live readiness: the Dashboard hero's "where am I right now" number. The
// morning recovery score is frozen at the reading; readiness is that score
// moved by everything since (today's training, fatigue still clearing,
// hours of rest). Computed by the same `LiveReadiness.compute` the hero and
// its "why readiness is here" panel call, from the same training cache, so
// the coach and the screen say the same number.
extension RecoveryNamespace {
    var recoveryReadinessLiveEntry: FactEntry {
        .fixed(
            key: "recovery.readiness.live",
            description: """
            Readiness right now (0–100), the number in the Dashboard's hero ring: this morning's recovery score moved by today's training and the fatigue still clearing. \
            Use it for 'how ready am I now', 'should I train this evening', 'did my run knock my readiness down'. Fields: score, morning_recovery (the frozen score it started from), \
            morning_readiness, change_since_morning, pulled_down_by_todays_training, lifted_by_recovery, hours_since_morning, today_trimp, acute_fatigue_load, \
            acute_chronic_ratio, today_primary_workout (type, duration_minutes, intensity), morning_date. The recovery score itself stays this morning's; say which one you mean.
            """,
            valueType: "Record",
            availability: { OvernightArchive.availability(self.archive) },
            resolve: { self.readinessLiveRecord(now: AppClock.now) }
        )
    }

    private func readinessLiveRecord(now: Date) -> FactValue {
        guard let session = OvernightArchive.latest(archive, scoredOnly: true),
              let score01 = session.recoveryScore ?? session.readinessScore else {
            return .missing(reason: .notRecorded, detail: "no scored overnight reading yet")
        }
        let metrics = MainActor.assumeIsolated { trainingMetrics() }
        let live = LiveReadiness.compute(recoveryScore: score01 * 10, morningSession: session, liveMetrics: metrics, now: now)
        return .record(Self.readinessFields(live, session: session))
    }

    private static func readinessFields(_ live: LiveReadiness, session: HRVSession) -> [String: FactValue] {
        var fields: [String: FactValue] = [
            "score": .integer(Int(live.score.rounded())), "morning_recovery": .integer(Int(live.morningRecovery.rounded())),
            "morning_readiness": .integer(Int(live.morningReadiness.rounded())),
            "change_since_morning": .integer(Int(live.score.rounded()) - Int(live.morningReadiness.rounded())),
            "pulled_down_by_todays_training": .boolean(live.pulledDownByTodaysTraining), "lifted_by_recovery": .boolean(live.liftedByRecovery),
            "hours_since_morning": .double((live.hoursSinceMorning * 10).rounded() / 10), "today_trimp": .double(live.todayTrimp.rounded()),
            "acute_fatigue_load": .double(live.acuteFatigueLoad.rounded()),
            "morning_date": .date(session.startDate)
        ]
        if let ratio = live.acuteChronicRatio { fields["acute_chronic_ratio"] = .double((ratio * 100).rounded() / 100) }
        if let workout = live.todayPrimaryWorkout {
            fields["today_primary_workout"] = .record([
                "type": .string(workout.typeLabel), "duration_minutes": .integer(workout.durationMinutes), "intensity": .string(workout.intensityWord)
            ])
        }
        return fields
    }
}
