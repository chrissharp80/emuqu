// The compact render's recent-workout block: weekly and 30-day rollups and
// one line per recent workout with its sensor fields.

import Foundation

extension AssistantContext {
    /// One line per recent workout, plus an indented note line when the user
    /// left one — a long comment can't then swallow the metrics line.
    private func recentWorkoutDetailLines(_ recentWindow: ArraySlice<WorkoutHistoryEntry>) -> [String] {
        // Pinned like `earlierSessionLines`, so a device on a non-Gregorian
        // calendar still shows the model one date scheme.
        let dateOnly = DateFormatter()
        dateOnly.locale = Locale(identifier: "en_US_POSIX")
        dateOnly.calendar = Calendar(identifier: .gregorian)
        dateOnly.dateFormat = "yyyy-MM-dd"
        var out: [String] = []
        for w in recentWindow {
            out.append(workoutBits(w, dateFormatter: dateOnly).joined(separator: " · "))
            if let note = w.workoutFeelingNote, !note.isEmpty {
                out.append("    note: \(note)")
            }
        }
        return out
    }

    /// Serializer: one optional-unwrap per workout field. The field count IS
    /// the branch count, so the tables below are data rather than control flow
    /// — the same reasoning already recorded on `WorkoutAIContext.asFactSheet`
    /// and `WorkoutLiveFacts`.
    private func workoutBits(_ w: WorkoutHistoryEntry, dateFormatter: DateFormatter) -> [String] {
        var bits = [dateFormatter.string(from: w.date), w.sport]
        if let dur = w.durationSec {
            let (m, s) = (dur / 60, dur % 60)
            bits.append(s == 0 ? "\(m)min" : "\(m)m\(s)s")
        }
        if let dist = w.distanceMeters, dist >= 100 { bits.append("\(formatNum(dist / 1000.0, 2))km") }
        if let pace = w.averagePaceSecPerKm {
            bits.append(String(format: "%d:%02d/km", Int(pace.rounded()) / 60, Int(pace.rounded()) % 60))
        }
        if let avg = w.averageHR { bits.append("avgHR \(formatNum(avg, 0))") }
        if let mx = w.maxHRInSession { bits.append("maxHR \(mx)") }
        if let trimp = w.trimp { bits.append("TRIMP \(formatNum(trimp, 0))") }
        if let tss = w.hrTSS { bits.append("HRSS \(formatNum(tss, 0))") }
        if let dec = w.decouplingPercent { bits.append("decoupl \(formatNum(dec, 1))%") }
        if let mets = w.avgMETs { bits.append("METs \(formatNum(mets, 1))") }
        if let kcal = w.estimatedCalories { bits.append("\(formatNum(kcal, 0))kcal") }
        if let elev = w.elevationGainMeters, elev > 5 { bits.append("elev \(formatNum(elev, 0))m") }
        return bits + sensorBits(w)
    }

    /// Power, cadence, α1, HRR and the self-rated feeling. Each
    /// is here so the AI can answer about it instead of saying it cannot
    /// see it, and each is gated on its own nil-check so a
    /// walk-with-no-power-meter still renders cleanly; only sessions that
    /// captured these get them spoken aloud in the AI's context dump.
    private func sensorBits(_ w: WorkoutHistoryEntry) -> [String] {
        var bits: [String] = []
        if let np = w.normalizedPowerWatts { bits.append("NP \(formatNum(np, 0))W") }
        if let avgW = w.avgPowerWatts { bits.append("avgP \(formatNum(avgW, 0))W") }
        if let peakW = w.peakPowerWatts { bits.append("peakP \(peakW)W") }
        if let ptss = w.powerTSS { bits.append("powerLoad \(formatNum(ptss, 0))") }
        if let ifVal = w.intensityFactor { bits.append("IF \(formatNum(ifVal, 2))") }
        if let cad = w.avgCadenceSpm { bits.append("cad \(cad)spm") }
        if let a1 = w.alpha1Mean { bits.append("α1 \(formatNum(a1, 2))") }
        let fromPeak = w.hrrMeasuredFrom == .peak ? " from peak" : ""
        if let h1 = w.hrr1MinDrop { bits.append("HRR-1m -\(h1)bpm\(fromPeak)") }
        if let h2 = w.hrr2MinDrop { bits.append("HRR-2m -\(h2)bpm\(fromPeak)") }
        if let feel = w.workoutFeeling { bits.append("felt \(feel)/5") }
        return bits
    }

    /// Recent workouts in full per-session detail, so the AI can answer about a
    /// specific session rather than only about aggregates.
    ///
    /// A one-liner sport histogram ("2 run, 1 bike") cannot answer a
    /// real question about any workout, so this emits one line per
    /// session for the last 14 (≈2 weeks), each with date, sport, duration,
    /// distance, pace, avg/max HR, TRIMP, hrTSS, METs, estimated kcal — every
    /// metric we have. Adds ~14 lines to the prompt at ~80 chars each (~1100
    /// chars), well within budget even for the on-device Apple Foundation
    /// provider.
    func recentWorkoutLines() -> [String] {
        guard !recentWorkouts.isEmpty else { return [] }
        let recentWindow = recentWorkouts.prefix(14)
        var out = [""] + weeklyRollupLines()
        out += recentWorkoutDetailLines(recentWindow)
        if recentWorkouts.count > recentWindow.count {
            out.append("(+ \(recentWorkouts.count - recentWindow.count) older — call workout.list to see them)")
        }
        return out
    }

    /// Quick rollup so the model has aggregate weekly numbers without doing
    /// arithmetic in its head.
    private func weeklyRollupLines() -> [String] {
        let shown = min(recentWorkouts.count, 14)
        let last7Days = recentWorkouts.filter { generatedAt.timeIntervalSince($0.date) / 86400 <= 7 }
        let totalKm7 = last7Days.compactMap { $0.distanceMeters }.reduce(0, +) / 1000.0
        let totalTrimp7 = last7Days.compactMap { $0.trimp }.reduce(0, +)
        let totalDur7Min = last7Days.compactMap { $0.durationSec }.reduce(0, +) / 60
        var out = [
            "--- Recent workouts (last \(shown) shown; " +
                "7-day totals: \(last7Days.count) sessions, \(formatNum(totalKm7, 1))km, " +
                "\(totalDur7Min)min, TRIMP \(formatNum(totalTrimp7, 0))) ---"
        ]
        let sportCounts7 = Dictionary(grouping: last7Days, by: { $0.sport })
            .mapValues(\.count)
            .map { "\($0.value) \($0.key)" }
            .sorted()
            .joined(separator: ", ")
        if !sportCounts7.isEmpty { out.append("Sport mix (7d): \(sportCounts7)") }
        if let monthLine = thirtyDayTotalLine(sevenDayCount: last7Days.count) { out.append(monthLine) }
        return out
    }

    /// The 30-day total, but only when it covers more than the 7-day window
    /// already reported.
    private func thirtyDayTotalLine(sevenDayCount: Int) -> String? {
        let last30Days = recentWorkouts.filter { generatedAt.timeIntervalSince($0.date) / 86400 <= 30 }
        guard last30Days.count > sevenDayCount else { return nil }
        let totalKm30 = last30Days.compactMap { $0.distanceMeters }.reduce(0, +) / 1000.0
        return "30-day total: \(last30Days.count) sessions, \(formatNum(totalKm30, 1))km"
    }
}
