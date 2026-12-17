import CoreLocation
import Foundation

/// Turns one archived workout into the engine's input (section 18.2). Clock
/// time is rebuilt from the pause spans first, because sample offsets skip
/// paused time.
enum VO2ArchiveInput {
    static func input(_ session: HRVSession, watchRoute: VO2ArchiveTrack.Track?, streetHeights: VO2StreetHeights?) -> Result<VO2WorkoutInput, VO2NotUsedReason> {
        guard let metadata = session.workoutMetadata, let activity = activity(metadata) else { return .failure(.indoor) }
        var input = base(session, metadata, activity: activity)
        guard activity.isFoot else { return .success(input) }
        return VO2ArchiveTrack.track(session, metadata, watchRoute: watchRoute, streetHeights: streetHeights).map { track in
            input.fixes = track.fixes
            input.altitudes = track.altitudes
            input.profile = track.profile
            input.altitudeGradeSD = track.altitudeGradeSD
            input.streetHeightsDigest = track.streetHeights.map(VO2StreetHeights.digest)
            return input
        }
    }

    /// Everything but the track, which depends on what the workout saved.
    private static func base(_ session: HRVSession, _ metadata: WorkoutMetadata, activity: VO2Activity) -> VO2WorkoutInput {
        let end = session.endDate ?? session.startDate.addingTimeInterval(metadata.activeSeconds ?? 0)
        let tags = metadata.effortTags
        return VO2WorkoutInput(
            id: session.id.uuidString, start: session.startDate, clockDuration: max(0, end.timeIntervalSince(session.startDate)),
            activity: activity, profile: .native, fixes: [], altitudes: [], medianAltitude: medianAltitude(metadata),
            heartRates: heartRates(session, metadata), cadence: timed(metadata, \.cadenceStepsPerMin),
            power: activity == .ride ? timed(metadata) { $0.powerWatts.map(Double.init) } : [],
            pauses: pauses(metadata), temperatureCelsius: metadata.weatherSnapshot?.temperatureC,
            surfaceTag: surface(tags?.surface), packKg: tags?.packKg ?? 0, usedPoles: tags?.usedPoles ?? false,
            isIndoor: false, lowOvernightHRV: false
        )
    }

    /// Section 18.2: walk and hike, run and trail run, rides with power.
    static func activity(_ metadata: WorkoutMetadata) -> VO2Activity? {
        switch metadata.sport {
        case .walk: .walk
        case .hike: .hike
        case .run: .run
        case .trailRun: .trailRun
        case .bike, .indoorBike: .ride
        case .treadmill, .row, .airBike, .crossFit: nil
        }
    }

    static func surface(_ tag: WorkoutSurface?) -> VO2Surface? {
        switch tag {
        case .road: .road
        case .grass: .grass
        case .trail: .trail
        case nil: nil
        }
    }

    static func pauses(_ metadata: WorkoutMetadata) -> [VO2Pause] {
        (metadata.pauseSpans ?? []).map { span in
            let start = metadata.wallClockSeconds(forActiveOffset: span.atElapsed)
            return VO2Pause(start: start, end: start + span.seconds)
        }
    }

    /// Per-second heart rate on the wall clock. Rows listed in
    /// `healthKitHROffsets` are wrist heart rate.
    static func heartRates(_ session: HRVSession, _ metadata: WorkoutMetadata) -> [VO2HeartRateReading] {
        let wrist = Set(metadata.healthKitHROffsets ?? [])
        let shares = VO2CorrectedBeats(session: session)
        return (metadata.samples ?? []).compactMap { sample in
            guard let bpm = sample.heartRate, bpm > 0 else { return nil }
            let time = metadata.wallClockSeconds(forActiveOffset: sample.offsetSec)
            let isWrist = wrist.contains(sample.offsetSec)
            return VO2HeartRateReading(start: time, end: time, bpm: Double(bpm), isWrist: isWrist, correctedBeatShare: isWrist ? nil : shares.share(at: time))
        }
    }

    static func timed(_ metadata: WorkoutMetadata, _ value: (WorkoutSample) -> Double?) -> [VO2TimedValue] {
        (metadata.samples ?? []).compactMap { sample in
            value(sample).map { VO2TimedValue(time: metadata.wallClockSeconds(forActiveOffset: sample.offsetSec), value: $0) }
        }
    }

    /// Height above sea level for the altitude factor: the median location
    /// altitude over the workout.
    static func medianAltitude(_ metadata: WorkoutMetadata) -> Double? {
        let altitudes = (metadata.samples ?? []).compactMap(\.altitudeMeters)
        return altitudes.isEmpty ? nil : VO2Statistics.median(altitudes)
    }
}

/// Share of corrected or artifact beats over the 2 minutes around a moment
/// (section 4.1, native beat quality).
struct VO2CorrectedBeats {
    private let flaggedSeconds: [Int: (beats: Int, flagged: Int)]

    static let halfWindow = 60

    init(session: HRVSession) {
        var bins: [Int: (beats: Int, flagged: Int)] = [:]
        let points = session.rrSeries?.points ?? []
        let flags = session.artifactFlags ?? []
        for (index, point) in points.enumerated() {
            let second = Int((point.wallClockMs ?? point.t_ms) / 1000)
            let isFlagged = index < flags.count && (flags[index].isArtifact || flags[index].corrected)
            let current = bins[second] ?? (0, 0)
            bins[second] = (current.beats + 1, current.flagged + (isFlagged ? 1 : 0))
        }
        flaggedSeconds = bins
    }

    func share(at time: Double) -> Double? {
        let center = Int(time.rounded(.down))
        let window = (center - Self.halfWindow) ... (center + Self.halfWindow)
        let totals = window.compactMap { flaggedSeconds[$0] }.reduce((beats: 0, flagged: 0)) { ($0.beats + $1.beats, $0.flagged + $1.flagged) }
        return totals.beats > 0 ? Double(totals.flagged) / Double(totals.beats) : nil
    }
}
