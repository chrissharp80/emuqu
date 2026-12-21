import Foundation
import HealthKit

// MARK: - HRR Capture Service
//
// Heart-rate recovery capture follows a three-tier fallback:
//   1. Strap — Polar still streaming in the 60–120s window after stop.
//      Gives beat-accurate HR at the sample point.
//   2. Watch HR samples — if the strap has dropped but an Apple Watch was
//      writing HR to HealthKit during the post-stop window.
//   3. Apple's computed value — HealthKit's
//      `heartRateRecoveryOneMinute` quantity, written automatically after a
//      Watch-tracked workout session. HealthKit returns it only when the
//      type is in `HealthKitManager`'s optional read set and the user
//      granted it; otherwise the query comes back empty and this tier
//      contributes nothing.
//
// Capture is opportunistic: the user is never prompted to "keep the strap on"
// and a missed HRR is not a failure. Whatever tiers succeed are added to the
// session's workoutMetadata with provenance tags. An Apple Health read that
// failed or timed out is not "no reading": a capture that read nothing and had
// such a read comes back nil, so it is not kept as "tried, got nothing".
@MainActor
final class HRRCaptureService {
    private let strapLink: StrapLinkState
    private let strapStream: StrapStreamSession
    /// The start of the finished workout's own stream; nil when the workout
    /// did not run on the strap. Tier 1 reads the stream only while it is
    /// still this one: a stream started since (the next workout, a quick
    /// reading, an overnight) carries another session's heart rate.
    private let ownStreamStart: Date?
    private let access: HealthKitAccess
    private let heartRate: HeartRateHealthQueries
    private let captureWindowSec: Int

    init(
        strapLink: StrapLinkState, strapStream: StrapStreamSession, ownStreamStart: Date?,
        access: HealthKitAccess, heartRate: HeartRateHealthQueries, captureWindowSec: Int = 120
    ) {
        self.strapLink = strapLink
        self.strapStream = strapStream
        self.ownStreamStart = ownStreamStart
        self.access = access
        self.heartRate = heartRate
        self.captureWindowSec = captureWindowSec
    }

    // MARK: - Entry point

    /// Collect HRR samples across all available tiers. Runs until
    /// `captureWindowSec` + 15 s after `stopDate` (the end of the Watch
    /// query window), plus the HealthKit queries. Each drop is measured from
    /// `stopHR`, the heart rate at Stop (Cole 1999), which is also stored as
    /// the sample's `peakHR`. Returns the merged sample list ordered by offset,
    /// or nil when it is empty and an Apple Health tier went unanswered
    /// (`kept(_:)`).
    func captureHRR(
        stopDate: Date,
        stopHR: Int
    ) async -> [HRRSample]? {
        guard stopHR >= Self.minimumStopHRForRecovery else {
            debugLog("[HRRCaptureService] skipping capture — stopHR=\(stopHR) is below \(Self.minimumStopHRForRecovery); not a recovery from exercise")
            return []
        }
        guard captureWindowSec > 0 else {
            debugLog("[HRRCaptureService] skipping capture — captureWindowSec=\(captureWindowSec)")
            return []
        }
        var capture = await captureStrapAndWatchSamples(stopDate: stopDate, stopHR: stopHR)
        await appendAppleHRRIfMissing(&capture, stopDate: stopDate, stopHR: stopHR)
        capture.samples = finalise(capture.samples)
        return Self.kept(capture)
    }

    /// The lowest rate at Stop a recovery is measured from (bpm). A stop near
    /// resting heart rate has no exercise to recover from, and the 12 bpm
    /// judgement's source (Cole 1999) is symptom-limited exercise. No
    /// published floor; registered as `hrr-minimum-stop-rate`
    /// (awaiting-validation).
    nonisolated static let minimumStopHRForRecovery = 60

    /// What the tiers of one capture read.
    struct Capture: Sendable {
        var samples: [HRRSample]
        /// An Apple Health tier's read failed or timed out.
        var healthUnanswered: Bool
    }

    /// The samples to keep: nil when there are none and an Apple Health tier
    /// went unanswered, since the Watch or Apple may hold a reading the
    /// capture could not get; otherwise the samples, empty included.
    nonisolated static func kept(_ capture: Capture) -> [HRRSample]? {
        capture.samples.isEmpty && capture.healthUnanswered ? nil : capture.samples
    }

    /// Tiers 1 and 2, with Watch samples deduped against strap samples that
    /// already cover the same offset.
    private func captureStrapAndWatchSamples(stopDate: Date, stopHR: Int) async -> Capture {
        // Tier 1 — strap window. Sample HR at +60s and +120s; a target the
        // strap gave nothing for is left to Tier 2/3.
        let strapSamples = await captureStrapSamples(stopDate: stopDate, stopHR: stopHR)
        debugLog("[HRRCaptureService] tier 1 done — \(strapSamples.count) strap sample(s)")
        // Tier 2 — Watch HR samples from HealthKit. Tier 1 can end before
        // the query window does (cancelled, or a window shorter than it), so
        // wait out the rest of it first: a Watch sample near +120 s cannot
        // exist before then.
        await waitForWatchWindowEnd(stopDate: stopDate)
        guard let watchSamples = await captureWatchSamples(stopDate: stopDate, stopHR: stopHR) else {
            return Capture(samples: strapSamples, healthUnanswered: true)
        }
        let dedupedWatch = Self.watchSamples(watchSamples, notReadBy: strapSamples)
        debugLog("[HRRCaptureService] tier 2 done — \(watchSamples.count) watch sample(s) (after dedupe vs tier 1: +\(dedupedWatch.count))")
        return Capture(samples: strapSamples + dedupedWatch, healthUnanswered: false)
    }

    /// A Watch reading for a target the strap already read is the same
    /// reading at a slightly different time, not another one.
    nonisolated private static func watchSamples(_ watch: [HRRSample], notReadBy strap: [HRRSample]) -> [HRRSample] {
        watch.filter { sample in
            !strap.contains { $0.provenance == .strap && $0.target == sample.target }
        }
    }

    /// Sleeps until the end of the Watch query window
    /// (`captureWindowSec` + 15 s after `stopDate`); returns at once when it
    /// has already passed. A cancelled wait is logged and the query runs on
    /// whatever has been written by then.
    private func waitForWatchWindowEnd(stopDate: Date) async {
        let windowEnd = stopDate.addingTimeInterval(TimeInterval(captureWindowSec) + Self.watchWindowSlackSec)
        let remaining = windowEnd.timeIntervalSinceNow
        guard remaining > 0 else { return }
        do {
            try await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
        } catch {
            debugLog("[HRRCaptureService] tier 2 — wait for the window end cancelled; querying now")
        }
    }

    /// The Watch query reaches this far past the capture window, for a sample
    /// stamped just after the last target, as late as a reading may be
    /// (`HRRSample.targetToleranceSec`).
    private static let watchWindowSlackSec = TimeInterval(HRRSample.targetToleranceSec)

    /// Tier 3 — Apple's precomputed HRR, if a Watch workout detected the
    /// session. Added only when neither strap nor Watch produced a 1-minute
    /// reading, by the rule the summary reads it with (`bestAtOneMinute`).
    /// A read Apple Health did not answer marks the capture unanswered.
    private func appendAppleHRRIfMissing(_ capture: inout Capture, stopDate: Date, stopHR: Int) async {
        guard capture.samples.bestAtOneMinute == nil, HKHealthStore.isHealthDataAvailable() else { return }
        guard let found = await appleCardioRecoverySamples(stopDate: stopDate) else {
            debugLog("[HRRCaptureService] tier 3 — Apple Health did not answer the heartRateRecoveryOneMinute read", level: .warning)
            capture.healthUnanswered = true
            return
        }
        guard let sample = found.first else {
            debugLog("[HRRCaptureService] tier 3 — no Apple-computed HRR available (no Watch workout in ±5 min window)")
            return
        }
        let appleHRR = Self.appleHRRSample(sample, stopHR: stopHR)
        capture.samples.append(appleHRR)
        debugLog("[HRRCaptureService] tier 3 — recovered Apple's heartRateRecoveryOneMinute (drop=\(appleHRR.drop))")
    }

    /// Every reading the tiers took, in offset order (`inOffsetOrder`).
    ///
    /// The all-tiers-empty log is deliberately not `.warning`. For a
    /// user without a Watch who dismisses the summary quickly (so Polar
    /// disconnects before the +60 s mark), all three tiers empty is the
    /// expected outcome — they simply won't have an HRR number for this
    /// session. Surfacing it as a Problem makes the troubleshooting list look
    /// broken to the user every time they finish a walk.
    private func finalise(_ samples: [HRRSample]) -> [HRRSample] {
        let final = Self.inOffsetOrder(samples)
        if final.isEmpty {
            debugLog("[HRRCaptureService] all 3 tiers empty — see tier-by-tier logs above for cause")
        }
        return final
    }

    /// The readings in offset order, none left out. Recovery is the fall
    /// from the rate at Stop to the reading (Cole 1999), so a reading is
    /// kept however it compares: a rise above the stop rate is a drop below
    /// zero, and a later reading under an earlier one is what was measured.
    /// A filter on how a reading looks would leave out only the poor ones.
    nonisolated static func inOffsetOrder(_ samples: [HRRSample]) -> [HRRSample] {
        samples.sorted { $0.offsetSec < $1.offsetSec }
    }

    // MARK: - Tier 1 — Strap

    /// Reads the strap at each target in the window. A target the strap
    /// gave no heart rate for is skipped and the next one is still read.
    private func captureStrapSamples(stopDate: Date, stopHR: Int) async -> [HRRSample] {
        var reads: [StrapRead] = []
        for target in HRRSample.targetOffsetsSec where target <= captureWindowSec {
            let wait = await reachTarget(target, stopDate: stopDate)
            if wait == .cancelled { break }
            guard wait == .ready else { continue }
            let hr = strapHR(at: target)
            reads.append(StrapRead(target: target, offsetSec: Self.measuredOffsetSec(since: stopDate), hr: hr))
        }
        return Self.strapSamples(from: reads, stopHR: stopHR)
    }

    /// What the strap gave at one target: the heart rate, or nil when it
    /// supplied none, and when it was read.
    struct StrapRead: Sendable {
        let target: Int
        let offsetSec: Int
        let hr: Int?
    }

    /// One strap sample per target read with a heart rate within the
    /// tolerance the summary reads it by. A target without one is skipped,
    /// not the end of the capture: a strap value missing at +60 s does not
    /// lose the +120 s reading.
    nonisolated static func strapSamples(from reads: [StrapRead], stopHR: Int) -> [HRRSample] {
        reads.compactMap { read in
            guard let hr = read.hr else {
                debugLog("[HRRCaptureService] tier 1 — no strap HR at +\(read.target)s; the next target is still read")
                return nil
            }
            guard HRRSample.isReading(atOffset: read.offsetSec, for: read.target) else { return nil }
            return HRRSample(offsetSec: read.offsetSec, hr: hr, drop: stopHR - hr, peakHR: stopHR, provenance: .strap)
        }
    }

    private enum TargetWait { case ready, missed, cancelled }

    /// The seconds since Stop at which a reading was actually taken. A read
    /// that runs late (`lateReadToleranceSec`) is stored at its own time, so
    /// `bestAtOneMinute` / `bestAtTwoMinutes` judge it by when it was taken,
    /// not by the target it was aiming for.
    nonisolated static func measuredOffsetSec(since stopDate: Date, now: Date = Date()) -> Int {
        max(0, Int(now.timeIntervalSince(stopDate).rounded()))
    }

    /// A target already passed by at most this much is still read now: the
    /// tolerance every tier stores a reading by and the summary reads it with.
    private static let lateReadToleranceSec = HRRSample.targetToleranceSec

    /// Sleeps until `target` s after `stopDate`. `.ready` to read now (also
    /// when the target passed less than `lateReadToleranceSec` ago, so a
    /// capture that starts late does not lose the offset), `.missed` when it
    /// passed longer ago, `.cancelled` when the sleep was cancelled.
    private func reachTarget(_ target: Int, stopDate: Date) async -> TargetWait {
        let secondsToWait = target - Int(Date().timeIntervalSince(stopDate))
        guard secondsToWait > 0 else { return -secondsToWait <= Self.lateReadToleranceSec ? .ready : .missed }
        do {
            try await Task.sleep(nanoseconds: UInt64(secondsToWait) * 1_000_000_000)
            return .ready
        } catch {
            debugLog("[HRRCaptureService] tier 1 — sleep cancelled at +\(target)s, breaking")
            return .cancelled
        }
    }

    /// The strap's current HR, or nil when it is not supplying one — that
    /// target is left to Tier 2/3, and the next target is still read.
    ///
    /// Diagnostic logging. A silent failure (`0 samples` in the
    /// workout-stop log with no indication of which tier failed or why)
    /// cannot be diagnosed. Each exit names itself, so a failure log
    /// tells us strap-dropped vs strap-streaming-but-buffer-empty vs auth.
    ///
    /// These are NOT `.warning` (which surfaces as "Recent Problems" in
    /// Troubleshooting); users find that confusing — they're not
    /// actionable. The strap not being connected / not streaming post-workout
    /// is often expected (user dismissed the summary and Polar disconnected;
    /// user wasn't wearing the strap). HRR capture failing because there's no
    /// data source isn't an app malfunction, so they log at `.info`.
    func strapHR(at target: Int) -> Int? {
        guard strapLink.connectionState == .connected else {
            debugLog("[HRRCaptureService] tier 1 — strap not connected at +\(target)s (state=\(strapLink.connectionState))")
            return nil
        }
        guard strapStream.isBuffering(startedAt: ownStreamStart) else {
            debugLog("[HRRCaptureService] tier 1: the workout's own strap stream is not running at +\(target)s")
            return nil
        }

        guard let hr = currentHRFromBuffer() else {
            debugLog("[HRRCaptureService] tier 1 — strap streaming but RR buffer empty/invalid at +\(target)s (buffer count=\(strapStream.streamedRRPoints.count))")
            return nil
        }
        return hr
    }

    /// Median HR over the tail of the Polar streaming buffer
    /// (`medianHeartRateBPM`, the rule the live HR display uses): single-beat
    /// HR from raw rr_ms swings 40-140 from the same heart rate, but the
    /// median of the last ~8 beats reads like a real HR. Nil when the newest
    /// beat is stale (`freshTailBeats`), so a stalled stream is not stored as
    /// the HR at +60/+120 s, and outside the heart rates a person can have
    /// (`WatchPayloadBounds.heartRateRange`).
    private func currentHRFromBuffer() -> Int? {
        WatchPayloadBounds.plausibleHeartRate(freshTailBeats()?.medianHeartRateBPM)
    }

    /// A newest beat older than this at the read is a stalled stream.
    private static let maxBeatAgeSec: TimeInterval = 5

    /// The buffer's last 8 positive beats when the newest one arrived within
    /// `maxBeatAgeSec` of now (by its wall-clock stamp from the stream start);
    /// nil when it is older, or its arrival time is unknown.
    private func freshTailBeats() -> [RRPoint]? {
        let tail = strapStream.streamedRRPoints.suffix(8).filter { $0.rr_ms > 0 }
        guard let start = strapStream.streamingStartTime, let lastMs = tail.last?.wallClockMs else { return nil }
        let age = Date().timeIntervalSince(start.addingTimeInterval(Double(lastMs) / 1_000))
        guard age <= Self.maxBeatAgeSec else {
            debugLog("[HRRCaptureService] tier 1 — newest strap beat is \(Int(age)) s old; stream stalled, not reading HR")
            return nil
        }
        return Array(tail)
    }

    // MARK: - Tier 2 — Apple Watch HR samples

    /// Nil when the Watch read failed or timed out.
    private func captureWatchSamples(stopDate: Date, stopHR: Int) async -> [HRRSample]? {
        guard HKHealthStore.isHealthDataAvailable() else {
            debugLog("[HRRCaptureService] tier 2 — HKHealthStore not available on this device", level: .warning)
            return []
        }
        guard let samples = await watchHeartRateSamples(stopDate: stopDate) else { return nil }
        guard !samples.isEmpty else { return [] }
        return watchHRRSamples(from: samples, stopDate: stopDate, stopHR: stopHR)
    }

    /// Every HK heart-rate sample in the post-workout window.
    ///
    /// The read-auth status is logged explicitly. HK's
    /// `authorizationStatus(for:)` on a READ type only tells us if the user
    /// explicitly DENIED; it returns `notDetermined` even when access has been
    /// granted (Apple's privacy quirk). So an empty result set can mean (a)
    /// auth never requested, (b) auth denied, or (c) auth granted but no Watch
    /// HR samples — logging the status narrows the diagnosis.
    ///
    /// The empty-result log is deliberately not `.warning`: as a "Recent
    /// Problems" entry it is confusing, because no HK HR samples in
    /// the post-workout window is the common case for users without a Watch,
    /// not an error. Nil when the read failed or timed out.
    private func watchHeartRateSamples(stopDate: Date) async -> [HKQuantitySample]? {
        let start = stopDate
        let end = stopDate.addingTimeInterval(TimeInterval(captureWindowSec) + Self.watchWindowSlackSec)
        let hrType = HKQuantityType(.heartRate)
        let authStatus = access.store.authorizationStatus(for: hrType)
        debugLog("[HRRCaptureService] tier 2 — HR read auth status=\(authStatus.rawValue) (0=notDetermined, 1=denied, 2=granted)")
        let samples = await runHeartRateQuery(type: hrType, start: start, end: end)
        if samples?.isEmpty == true {
            debugLog("[HRRCaptureService] tier 2 — no HK heart-rate samples in [\(start), \(end)]. Likely: Watch not worn, HR read auth not granted, or Watch hasn't synced yet.")
        }
        return samples
    }

    /// Nil when the query failed (other than for authorization) or timed out.
    private func runHeartRateQuery(type hrType: HKQuantityType, start: Date, end: Date) async -> [HKQuantitySample]? {
        // This app writes the strap's HR series to HealthKit; reading it back
        // would label the strap's own beats as Watch samples.
        let predicate = heartRate.hrReadExcludingOwnWrites(dateRange: HKQuery.predicateForSamples(withStart: start, end: end))
        let samples: [HKQuantitySample]? = await access.runBoundedQuery(timeout: HealthKitAccess.hrvQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: hrType,
                predicate: predicate,
                limit: HKObjectQueryNoLimit,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: true)]
            ) { _, results, error in
                resolve(Self.answeredSamples(results, error, tier: "tier 2"))
            }
        }
        if samples == nil { debugLog("[HRRCaptureService] tier 2 — Apple Health did not answer the heart rate read", level: .warning) }
        return samples
    }

    /// The query's samples (`HeartRateHealthQueries.answeredSamples`): none
    /// when the app may not read them, nil for any other error, which is
    /// logged.
    nonisolated private static func answeredSamples(_ results: [HKSample]?, _ error: (any Error)?, tier: String) -> [HKQuantitySample]? {
        if let error {
            debugLog("[HRRCaptureService] \(tier) — HK query error: \(error.localizedDescription)", level: .warning)
        }
        return HeartRateHealthQueries.answeredSamples(results, error)
    }

    /// The nearest HK sample to each target offset, stored at the offset it
    /// was taken at, rejecting anything more than 15 s away — the Watch's passive sampling can be sparse during rest
    /// — and any reading at or above `stopHR`: HR that has not fallen since
    /// Stop (the user moving) is not a recovery and would store a negative drop.
    private func watchHRRSamples(
        from samples: [HKQuantitySample],
        stopDate: Date,
        stopHR: Int
    ) -> [HRRSample] {
        var results: [HRRSample] = []
        var rejected = 0
        for target in HRRSample.targetOffsetsSec where target <= captureWindowSec {
            guard let (hr, takenAt) = Self.nearestHR(in: samples, at: stopDate.addingTimeInterval(TimeInterval(target))),
                  stopHR - hr > 0 else {
                rejected += 1
                continue
            }
            results.append(HRRSample(
                offsetSec: Self.measuredOffsetSec(since: stopDate, now: takenAt), hr: hr, drop: stopHR - hr,
                peakHR: stopHR, provenance: .watchSamples
            ))
        }
        if results.isEmpty, rejected > 0 {
            debugLog("[HRRCaptureService] tier 2 — \(samples.count) HK samples present but none within 15s of a target with HR below stop HR (\(rejected) rejected)")
        }
        return results
    }

    /// The bpm of the sample nearest `targetTime` and when it was taken, or
    /// nil when none lies within `HRRSample.targetToleranceSec` of it.
    private static func nearestHR(in samples: [HKQuantitySample], at targetTime: Date) -> (Int, Date)? {
        guard let nearest = samples.min(by: {
            abs($0.startDate.timeIntervalSince(targetTime)) < abs($1.startDate.timeIntervalSince(targetTime))
        }), abs(nearest.startDate.timeIntervalSince(targetTime)) <= TimeInterval(HRRSample.targetToleranceSec) else { return nil }
        return (Int(nearest.quantity.doubleValue(for: HKUnit(from: "count/min")).rounded()), nearest.startDate)
    }

    // MARK: - Tier 3 — Apple's computed heartRateRecoveryOneMinute

    /// Apple's one-minute recovery as a reading measured from the rate at Stop.
    private static func appleHRRSample(_ sample: HKQuantitySample, stopHR: Int) -> HRRSample {
        // Apple encodes the sample as a drop in BPM over 1 minute.
        let drop = Int(sample.quantity.doubleValue(for: HKUnit(from: "count/min")).rounded())
        return HRRSample(
            offsetSec: 60,
            hr: max(0, stopHR - drop),
            drop: drop,
            peakHR: stopHR,
            provenance: .healthKitComputed
        )
    }

    /// Apple's cardio recovery sample is attached to a workout, so it is looked
    /// for in a ±5 minute window around the stop. Nil when the read failed
    /// or timed out.
    private func appleCardioRecoverySamples(stopDate: Date) async -> [HKQuantitySample]? {
        let type = HKQuantityType(.heartRateRecoveryOneMinute)
        let predicate = HKQuery.predicateForSamples(
            withStart: stopDate.addingTimeInterval(-5 * 60),
            end: stopDate.addingTimeInterval(5 * 60)
        )
        return await access.runBoundedQuery(timeout: HealthKitAccess.hrvQueryTimeoutSec) { resolve in
            HKSampleQuery(
                sampleType: type,
                predicate: predicate,
                limit: 1,
                sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]
            ) { _, results, error in
                resolve(Self.answeredSamples(results, error, tier: "tier 3"))
            }
        }
    }
}

// MARK: - Measured from the workout's reference

/// The heart rates a workout's recovery is measured from, fixed at Stop.
struct HRRReference: Sendable, Equatable {
    /// The heart rate at Stop (`WorkoutRecorder.heartRateAtStop`); the
    /// capture measures every drop from it.
    let stopHR: Int
    /// The workout's highest per-second heart rate, or the rate at Stop when
    /// that is higher.
    let peakHR: Int
    /// Whether a heart rate the readings keep (`stopHR` or `peakHR`) is the
    /// Apple Watch's wrist HR.
    let fromWatch: Bool
}

extension [HRRSample] {
    /// The captured samples with the workout's `reference`: each keeps its
    /// drop from the rate at Stop and the workout's peak, so either can be
    /// shown (`WorkoutMetadata.hrrReadings(shownFrom:)`). Every reading is
    /// kept (`HRRCaptureService.inOffsetOrder`), a rise after Stop included.
    ///
    /// When a rate the readings keep is the Apple Watch's wrist HR
    /// (`reference.fromWatch`), every drop is measured from Apple Watch
    /// heart rate, so a strap sample is marked `.watchSamples` like the
    /// Watch's own: it is not a strap-only reading, and the iCloud copy
    /// leaves it out (`CloudSessionPayload`).
    func measured(from reference: HRRReference) -> [HRRSample] {
        map { sample in
            let provenance = reference.fromWatch && sample.provenance == .strap ? .watchSamples : sample.provenance
            return HRRSample(
                offsetSec: sample.offsetSec, hr: sample.hr, drop: sample.drop, peakHR: sample.peakHR,
                provenance: provenance, sessionPeakHR: reference.peakHR
            )
        }
    }
}
