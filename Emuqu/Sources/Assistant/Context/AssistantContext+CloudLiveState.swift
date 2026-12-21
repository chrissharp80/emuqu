// The small live-state block cloud tool-using providers get each turn: the
// latest and previous readings, the analysis line, and the day labels.

import Foundation

extension AssistantContext {
    /// Minimal live-state block for cloud (tool-using)
    /// providers. The system prompt explicitly tells the model to look
    /// for the "📍 LOCATION:" line in static context (see the LOCATION rule in
    /// `AssistantSystemPrompt+Text`)
    /// — but cloud providers' `contextRendered` is set to `""` to
    /// keep the Anthropic / Gemini prompt-prefix cache stable. Without this
    /// block a cloud model never sees the location, however good the
    /// geocoder is.
    ///
    /// This renderer emits ONLY the always-on volatile fields the system
    /// prompt references (location, in the future possibly weather and
    /// "now" snapshot if needed). Heavy session / trend blocks stay in
    /// `compactRender()` for Apple only, where the smaller context
    /// window benefits from the dump. The output ships in the providers'
    /// `<live_state>` user-message-tail block, not the system prefix —
    /// so cache hit-rate on the stable prefix is preserved.
    ///
    /// Privacy: the location line is gated on
    /// an ACTIVE workout. ProviderConsentSheet discloses GPS / street-
    /// name sharing "during a workout" only, so this block must not
    /// attach road / cross-street / heading / speed to every cloud
    /// turn regardless. Gate on `liveWorkout` — the same
    /// LiveWorkoutBroker-sourced snapshot that drives the rest of the
    /// live-workout context (populated by ContextBuilder and overlaid
    /// fresh per request in AssistantContextSource.currentContext(sharing:);
    /// non-nil only while WorkoutRecorder is publishing ticks, 12 s
    /// staleness gate, cleared at stop). Outside a workout the entries
    /// are OMITTED entirely (not blanked) — matches the disclosure and
    /// saves tokens. User-initiated location facts (`location.*`,
    /// `directions.*` tools) are unaffected: the user explicitly asked.
    /// TODAY's high-value facts (recovery, HRV, overnight HR,
    /// sleep) go up front so cloud models answer "how am I / why did my HRV
    /// drop last night" WITHOUT depending on a tool call. With an EMPTY data
    /// block (everything tool-only), a model that doesn't reliably call tools
    /// (e.g. Grok) answers "I don't have that" even though the app clearly
    /// has the reading. This is the hybrid
    /// context pattern — small always-relevant state in the prompt, tools
    /// for the long tail (history/aggregations). Only TODAY + YESTERDAY go
    /// here, with the changes between them and against the baseline the app
    /// computed (`changeLines`); the archive stays behind tools. It lives in the uncached
    /// `<live_state>` tail, so the cached prefix is unaffected.
    /// Each line is labelled by the session's real wake day relative to
    /// `now` (see `liveStateDayLabel`), so a reading from days ago is never
    /// presented as this morning's.
    func renderLiveStateForCloud(now: Date? = nil) -> String {
        let now = now ?? generatedAt
        var out: [String] = []
        if let line = todayLiveStateLine(now: now) { out.append(line) }
        if let line = analysisLiveStateLine() { out.append(line) }
        if let line = unreadableLine { out.append(line) }
        if let y = yesterday, let td = y.timeDomain {
            let rec = y.recoveryScore.map(Self.shownScoreText) ?? "—"
            let label = Self.liveStateDayLabel(y, now: now)
            out.append("\(label) recovery \(rec), HRV RMSSD \(formatNum(td.rmssd, 1))ms\(meanHRClause(td)).")
        }
        out += changeLines()
        if liveWorkout != nil, let loc = ambientLocation {
            let locBits = Self.ambientLocationBits(loc, imperial: userProfile.unitsPreference == "imperial")
            if !locBits.isEmpty { out.append("📍 LOCATION: " + locBits.joined(separator: ", ")) }
        }
        return out.joined(separator: "\n")
    }

    /// Said when recent recordings could not be read, so the model does not
    /// tell the user a night they recorded is missing.
    var unreadableLine: String? {
        guard unreadableRecentSessions > 0 else { return nil }
        return "NOTE: \(unreadableRecentSessions) recent recording(s) could not be read just now; a newer one than shown may exist. Never tell the user they did not record it."
    }

    /// "TODAY:" / "YESTERDAY:" only when the session woke today / yesterday;
    /// otherwise its date and age. A non-overnight session (the fallback
    /// anchor when no night was recorded) also names its type.
    static func liveStateDayLabel(_ session: SessionSnapshot, now: Date) -> String {
        let wake = session.endDate ?? session.startDate
        let calendar = Calendar.current
        let type = session.sessionType == SessionType.overnight.rawValue ? "" : " (\(session.sessionType))"
        let kind = type + (session.tags.contains(DemoSessionSeeder.demoTagName) ? " (Emuqu sample data, not the user's own reading)" : "")
        if calendar.isDate(wake, inSameDayAs: now) { return "TODAY\(kind):" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(wake, inSameDayAs: yesterday) {
            return "YESTERDAY\(kind):"
        }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: wake), to: calendar.startOfDay(for: now)).day ?? 0
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return "MOST RECENT\(kind), recorded \(formatter.string(from: wake)) (\(days) days ago, NOT today):"
    }

    /// Emuqu's own read of the latest reading: the probable causes with their
    /// confidence, the key findings, what to do, and the trend. Cloud tool
    /// turns get no "Pre-computed analysis" section, so without this line
    /// "why is my score low" had only the factor numbers to go on.
    private func analysisLiveStateLine() -> String? {
        guard let summary = analysisSummary else { return nil }
        var parts = ["Why (Emuqu's analysis of that reading): \(summary.analysisTitle)."]
        let causes = summary.probableCauses.prefix(3).map { "\($0.cause) (\($0.confidence.lowercased()) confidence): \($0.explanation)" }
        if !causes.isEmpty { parts.append("Probable causes: " + causes.joined(separator: "; ") + ".") }
        if !summary.keyFindings.isEmpty { parts.append("Findings: " + summary.keyFindings.prefix(3).joined(separator: "; ") + ".") }
        if !summary.actionableSteps.isEmpty { parts.append("What to do: " + summary.actionableSteps.prefix(3).joined(separator: "; ") + ".") }
        if !summary.trendInsight.isEmpty { parts.append("Trend: \(summary.trendInsight)") }
        return parts.joined(separator: " ")
    }

    /// The latest session's one-liner, or nil when nothing has been recorded yet.
    private func todayLiveStateLine(now: Date) -> String? {
        guard let today else { return nil }
        var bits: [String] = [Self.liveStateDayLabel(today, now: now)]
        if let score = today.recoveryScore {
            let tier = today.scoreTier.map { " (tier \($0))" } ?? ""
            bits.append("recovery \(Self.shownScoreText(score))" + tier + ";")
        }
        if let td = today.timeDomain {
            bits.append("HRV RMSSD \(formatNum(td.rmssd, 1))ms\(sdnnClause(td))\(meanHRClause(td));")
        }
        if let oh = today.overnightHR {
            bits.append("overnight HR nadir \(formatNum(oh.nadirBPM, 0))bpm, mean \(formatNum(oh.meanBPM, 0))bpm;")
        }
        if let sleep = today.sleep {
            bits.append("sleep \(sleep.totalSleepMinutes / 60)h\(sleep.totalSleepMinutes % 60)m, \(sleepEfficiencyClause(sleep));")
        }
        if let msg = today.scoreMessage, !msg.isEmpty { bits.append("note: \(msg)") }
        guard bits.count > 1 else { return nil }
        return bits.joined(separator: " ")
    }
}
