// The compact render's lines for what is recording now: the live workout
// with its location and HR history, and a live HRV recording.

import Foundation

extension AssistantContext {
    /// The resolved-location line for an active workout.
    ///
    /// Road, locality, heading, speed and accuracy are
    /// populated by `RoadGeocodingService` and `CLLocation`; unless they reach
    /// the compact prompt the AI cannot answer "what street am I on",
    /// "which way am I going", or "how accurate is my fix right now". The model
    /// uses these strings VERBATIM — see the LOCATION RESOLUTION rule in
    /// `toolOverlay` — never "based on coordinate 39.78, -89.65".
    ///
    /// Speed ships as m/s and in the user's road unit (km/h or mph), so the
    /// model never converts it.
    private func liveWorkoutLocationLines(_ live: LiveWorkoutSnapshot) -> [String] {
        var locBits: [String] = []
        if let road = live.currentRoadName { locBits.append("on \(road)") }
        if let cross = live.currentNearestCrossStreet, cross != live.currentRoadName {
            locBits.append("near \(cross)")
        }
        if let locality = live.currentLocality { locBits.append("in \(locality)") }
        if let cardinal = live.currentHeadingCardinal {
            let degrees = live.currentHeadingDegrees.map { " (\(Int($0.rounded()))°)" } ?? ""
            locBits.append("heading \(cardinal)\(degrees)")
        }
        if let speed = live.currentSpeedMS { locBits.append(Self.speedText(speed, imperial: live.unitsPreference == "imperial")) }
        if let acc = live.gpsAccuracyMeters { locBits.append(Self.accuracyText(acc, imperial: live.unitsPreference == "imperial")) }
        guard !locBits.isEmpty else { return [] }
        return ["📍 LIVE LOCATION: " + locBits.joined(separator: ", ")]
    }

    /// The HR-history line for an active workout.
    ///
    /// Without this the HR time-series trace is not visible to the typed
    /// coach, which can't identify in-workout moments like peak HR at top of
    /// climb. The voice coach has live access via the recorder snapshot
    /// provider; the typed Coach otherwise has only current HR + peak HR.
    /// Tool-capable providers can call `workout.live.timeline` for full detail,
    /// but tool-less providers (Apple Intelligence) couldn't see history at all.
    /// So a compact last-10-min summary ships directly in the system prompt so
    /// every provider has it, bounded at 6 buckets to keep the line short —
    /// full per-second data is still available via the timeline tool for
    /// Anthropic / OpenAI / etc. when they want detail.
    private func liveWorkoutHRHistoryLines() -> [String] {
        let recent = liveWorkoutSamples ?? []
        guard recent.count >= 6 else { return [] }
        let summaries = hrBucketSummaries(Array(recent.suffix(min(recent.count, 600))))
        guard !summaries.isEmpty else { return [] }
        return ["📈 LIVE HR HISTORY (min/avg/max bpm per window): " + summaries.joined(separator: " | ")]
    }

    /// Bucket the window (last ~10 min at 1 Hz) into ≤6 spans of roughly equal
    /// length, summarising HR per span as `lo–hi m min/avg/max`.
    private func hrBucketSummaries(_ windowSamples: [WorkoutSample]) -> [String] {
        let bucketCount = min(6, max(2, windowSamples.count / 60))
        let perBucket = windowSamples.count / bucketCount
        var out: [String] = []
        for b in 0 ..< bucketCount {
            let lo = b * perBucket
            let hi = (b == bucketCount - 1) ? windowSamples.count : (b + 1) * perBucket
            let slice = windowSamples[lo ..< hi]
            let hrs = slice.compactMap(\.heartRate)
            guard !hrs.isEmpty else { continue }
            let lowMin = slice.first?.offsetSec ?? 0
            let highMin = slice.last?.offsetSec ?? lowMin
            let avg = Int(Double(hrs.reduce(0, +)) / Double(hrs.count))
            out.append("\(lowMin / 60)–\(highMin / 60)m \(hrs.min() ?? avg)/\(avg)/\(hrs.max() ?? avg)")
        }
        return out
    }

    /// The live-workout block — the most important context when one is active,
    /// which is why it sits at the top of the prompt.
    ///
    /// `CompactRenderParityTests` pins its output: the rendered prompt is the
    /// contract with five LLM providers, so it must stay byte-identical.
    func liveWorkoutLines(formatter: ISO8601DateFormatter) -> [String] {
        guard let live = liveWorkout else { return [] }
        var out = ["🟢 LIVE WORKOUT: " + liveWorkoutBits(live).joined(separator: ", ")]
        out += liveWorkoutLocationLines(live)
        out += liveWorkoutHRHistoryLines()
        return out
    }

    /// Snapshot-age stamp. Apple's
    /// SessionCache reuses the system prompt across turns; if the
    /// signature happens to match (e.g., HR identical to the prior
    /// tick), the AI can answer "what's my HR" with a value sampled
    /// many minutes ago. Stamping `snapshot_age_sec` gives the AI an
    /// honest signal AND the prompt tells it explicitly to
    /// refuse-to-claim-current when the snapshot is older than 15s.
    ///
    /// Peak HR is included so the AI can answer "what was my peak HR at
    /// the top of the climb?" without calling a tool; with only current HR
    /// the typed Coach would have to hedge ("I don't know your peak").
    ///
    /// The α1 status line when α1 is nil. Left silent, the AI
    /// makes up explanations like "warming up" when really the strap has been
    /// silent for minutes; the diagnostic ships so the AI relays the
    /// real reason. Pairs with LiveDFAAnalyzer nulling α1 on
    /// stalled.
    private func liveWorkoutBits(_ live: LiveWorkoutSnapshot) -> [String] {
        var bits = [
            "Sport: \(live.sport)",
            "\(live.elapsedSeconds / 60)m elapsed",
            "snapshot_age_sec=\(max(0, Int(generatedAt.timeIntervalSince(live.snapshotAt))))"
        ]
        if let hr = live.heartRate {
            let pct = live.userMaxHR > 0 ? Int((Double(hr) / Double(live.userMaxHR) * 100).rounded()) : nil
            bits.append(pct.map { "HR \(hr) (\($0)% of max \(live.userMaxHR))" } ?? "HR \(hr)")
        }
        if live.peakHR > 0 { bits.append("peak HR \(live.peakHR)") }
        if live.distanceMeters > 0 { bits.append("dist \(formatNum(live.distanceMeters, 0))m") }
        if live.stepCount > 0 { bits.append("\(live.stepCount) steps") }
        if let alpha = live.alpha1 {
            bits.append("α1 \(formatNum(alpha, 2)) (\(live.alpha1Band))")
        } else {
            bits.append("α1 unavailable: \(live.alpha1Status)")
        }
        return bits
    }

    /// The live-HRV block — independent of any workout.
    ///
    /// A user might be recording HRV overnight with no workout, or quick-
    /// streaming before a run that has not started. Either way the AI needs to
    /// see it, so it can answer "how long has it been recording?" instead of
    /// "I don't have access to a live session."
    func liveHRVLines() -> [String] {
        var out: [String] = []
        // LIVE HRV recording — independent of workout. A user might be
        // recording HRV overnight (no workout), or quick-streaming before
        // a run (workout hasn't started yet). Either way, this makes sure
        // the AI sees it and can answer "how long has it been recording?"
        // instead of "I don't have access to a live session."
        if let hrv = liveHRVSession {
            var bits: [String] = [hrv.phaseDescription]
            if let elapsed = hrv.elapsedSeconds {
                let mins = elapsed / 60
                bits.append("\(mins)m elapsed")
            }
            if hrv.beatCount > 0 { bits.append("\(hrv.beatCount) beats") }
            bits.append(hrv.isCollecting ? "collecting" : "not collecting")
            if let err = hrv.lastErrorDescription, !err.isEmpty {
                bits.append("last error: \(err)")
            }
            out.append("🟢 LIVE RECORDING: " + bits.joined(separator: ", "))
        }
        return out
    }
}
