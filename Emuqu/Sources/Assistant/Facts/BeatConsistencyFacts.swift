import Foundation

// The latest night's beat consistency as the night's detail screen scores
// it: the night's thirty-second windows during sleep against the user's own
// range from up to 28 earlier overnight nights. It describes deviation from
// the user's own range only; the reply carries the screen's own caveat.
struct BeatConsistencyNamespace: FactNamespaceResolver {
    let namespace = "hrv"
    let archive: FactArchive
    let services: FactServices

    var entries: [FactEntry] {
        [
            .fixedAsync(
                key: "hrv.beat_consistency.latest",
                description: """
                The latest overnight's beat consistency, as the night's screen shows it: score 0–100 (higher is steadier), band ('consistent', 'somewhat_variable', \
                'notably_variable'), state ('scored', 'low_confidence', 'calibrating' with nights_collected and nights_needed, 'not_enough_windows'), windows_scored, and caveat. \
                It compares the night with the user's OWN range, never with a norm; it is an observation, not a medical assessment. Always give the caveat with the number, in its words. \
                Use for 'how steady was my heartbeat last night', 'my beat consistency'.
                """,
                valueType: "Record"
            ) { await beatConsistencyLatest() }
        ]
    }

    @MainActor
    private func beatConsistencyLatest() async -> FactValue {
        guard services.featureFlags.value(for: .beatConsistencyCardEnabled) else {
            return .missing(reason: .notRecorded, detail: "beat consistency is switched off in this build")
        }
        guard let night = OvernightArchive.latest(archive) else { return .missing(reason: .notRecorded, detail: "no overnight recording yet") }
        let archive = archive
        let full = await Task.detached(priority: .userInitiated) { archive.retrieveOrLog(night.id) }.value
        guard let full, let series = full.rrSeries, !series.points.isEmpty else {
            return .missing(reason: .notRecorded, detail: "beat consistency needs the raw beat stream from an overnight session")
        }
        let cache = services.beatConsistencyPriorsCache
        let beats = archive.beatStreamArchive
        let priors = await cache.priors(for: BeatConsistencyPriorsCache.priorNightIds(excluding: night.id, in: beats), archive: beats)
        let sleep = BeatConsistency.sleepWindowOnBeatClock(sleepStartMs: full.sleepStartMs, sleepEndMs: full.sleepEndMs, series: series, sessionStart: full.startDate)
        let flags = full.artifactFlags ?? []
        let result = await Task.detached(priority: .userInitiated) {
            BeatConsistency.score(rr: series.points, flags: flags, sleepStartMs: sleep.startMs, sleepEndMs: sleep.endMs, baseline: BeatConsistency.buildBaseline(priorNights: priors))
        }.value
        return Self.beatConsistencyRecord(result, night: full.startDate)
    }

    static func beatConsistencyRecord(_ result: BeatConsistency.NightlyResult, night: Date) -> FactValue {
        let caveat = String(
            localized: "Built from \(result.scoringWindowCount) thirty-second windows during sleep. An observation of deviation from YOUR own range — not a medical assessment. A user whose baseline already carries chronic irregularity will score Consistent because that irregularity has been absorbed into the baseline.",
            bundle: LanguageManager.appBundle
        )
        var record: [String: FactValue] = ["night": .date(night), "windows_scored": .integer(result.scoringWindowCount), "caveat": .string(caveat)]
        if let score = result.score { record["score"] = .integer(score) }
        if let band = result.band { record["band"] = .string(beatConsistencyBandName(band)) }
        record.merge(beatConsistencyStateFields(result.state)) { $1 }
        return .record(record)
    }

    private static func beatConsistencyBandName(_ band: BeatConsistency.Band) -> String {
        switch band {
        case .consistent: "consistent"
        case .somewhatVariable: "somewhat_variable"
        case .notablyVariable: "notably_variable"
        }
    }

    private static func beatConsistencyStateFields(_ state: BeatConsistency.State) -> [String: FactValue] {
        switch state {
        case let .calibrating(collected, needed): ["state": .string("calibrating"), "nights_collected": .integer(collected), "nights_needed": .integer(needed)]
        case let .lowConfidence(collected): ["state": .string("low_confidence"), "nights_collected": .integer(collected)]
        case .normal: ["state": .string("scored")]
        case .insufficientData: ["state": .string("not_enough_windows")]
        }
    }
}

// MARK: - The earlier nights a night is scored against

extension BeatConsistencyPriorsCache {
    /// The overnight sessions a night's beat consistency is scored against:
    /// the newest `BeatConsistencyPriorsWait.priorNights` overnights other
    /// than `id`, from the archive's whole index (a recent-sessions slice
    /// mixed with workouts can hold too few overnights to ever leave
    /// calibration). `entries` is the index's lock-safe snapshot, newest first.
    nonisolated static func priorNightIds(excluding id: UUID, in archive: SessionArchive) -> [UUID] {
        Array(
            archive.store.entries
                .filter { $0.sessionType == .overnight && $0.sessionId != id }
                .prefix(BeatConsistencyPriorsWait.priorNights)
                .map(\.sessionId)
        )
    }
}
