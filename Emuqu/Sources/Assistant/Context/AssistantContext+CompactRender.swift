// The compact render the on-device model and the no-tools paths read: profile,
// latest and previous sessions, earlier nights, baselines, trend and summary.

import Foundation

extension AssistantContext {
    private func profileLines() -> [String] {
        var out: [String] = []
        var profileBits: [String] = []
        if let age = userProfile.age { profileBits.append("\(age)y") }
        if let sex = userProfile.biologicalSex { profileBits.append(sex) }
        if let fl = userProfile.fitnessLevel { profileBits.append(fl) }
        if let vo2 = userProfile.vo2Max { profileBits.append("VO2max \(formatNum(vo2, 1))") }
        if let maxHR = userProfile.maxHR { profileBits.append("maxHR \(maxHR)") }
        if let units = userProfile.unitsPreference { profileBits.append(units) }
        if userProfile.onTrainingBreak { profileBits.append("on-break") }
        if let goal = userProfile.trainingGoal { profileBits.append("training goal: \(goal)") }
        if !profileBits.isEmpty { out.append("Profile: " + profileBits.joined(separator: ", ")) }
        out.append(algorithmLine())
        return out
    }

    /// Surface algorithm + Comeback state so the AI
    /// can answer questions like "why did my score look different
    /// last week?" or "why is my Vitals factor at 0%?". Compact
    /// single-line description; the AI reads structured data, this
    /// is the rendered version that lives in the prompt itself.
    private func algorithmLine() -> String {
        let version = userProfile.scoreAlgorithmVersion
        var bits = ["Algorithm: \(version) (\(Self.tierWeightsText))"]
        if userProfile.comebackModeActive {
            // Stored 0-based; the user counts the first day as day 1.
            let day = userProfile.comebackModeDayInWindow.map { " — day \($0 + 1) of 21" } ?? ""
            bits.append("Comeback mode active today\(day) — on a Tier 3 day weights shift to \(ScoreWeightsText.comeback); Tier 2 (no vitals) keeps its usual weights; the SpO₂ penalty still applies. "
                + "A past night was scored with the Comeback status of that night: read its weights from its factor scores")
        }
        if !userProfile.scoreHistoryRecomputed {
            bits.append("Score history NOT yet recomputed under \(version) — older session scores in this context may still be under an earlier algorithm")
        }
        return bits.joined(separator: ". ")
    }

    /// The tier weights the scorer applies, read from `ScoringWeights` so the
    /// prompt cannot drift from the score. Tier 2 includes the dampened split
    /// `ScoreDetailBuilder.buildTier2` uses on a night with HRV more than 1 SD
    /// below baseline and a sleep score under 50.
    private static var tierWeightsText: String {
        "Tier 3: \(ScoreWeightsText.allInputs); Tier 2: \(ScoreWeightsText.withoutVitals), or \(ScoreWeightsText.withoutVitalsDampened) "
            + "on a night with HRV more than 1 SD below baseline and a sleep score under 50; Tier 1: HRV only"
    }

    /// The latest session — the headline numbers the model reaches for
    /// first. Its header names the day it is from (`compactSessionHeader`).
    private func todayLines(formatter: ISO8601DateFormatter) -> [String] {
        guard let today else { return [] }
        return ["", Self.compactSessionHeader(today, now: generatedAt), "Date: \(formatter.string(from: today.startDate))"]
            + todayScoreLines(today)
            + todayPhysiologyLines(today)
            + todayLoadAndFeelingLines(today)
    }

    /// Recovery score and the coach note that goes with it.
    private func todayScoreLines(_ today: SessionSnapshot) -> [String] {
        var out: [String] = []
        if let score = today.recoveryScore {
            out.append(
                "Recovery score: \(Self.shownScoreText(score))" +
                    (today.scoreTier.map { " (Tier \($0))" } ?? "")
            )
        }
        if let msg = today.scoreMessage, !msg.isEmpty {
            out.append("Coach note: \(msg)")
        }
        return out
    }

    /// HRV, overnight heart rate, sleep.
    private func todayPhysiologyLines(_ today: SessionSnapshot) -> [String] {
        todayHRVLines(today) + todayOvernightHRLines(today) + todaySleepLines(today)
    }

    private func todayHRVLines(_ today: SessionSnapshot) -> [String] {
        today.timeDomain.map { [hrvLine($0)] } ?? []
    }

    /// Today's line adds the mean to the shared overnight-HR line.
    private func todayOvernightHRLines(_ today: SessionSnapshot) -> [String] {
        today.overnightHR.map { [overnightHRLine($0) + ", mean \(formatNum($0.meanBPM, 0))"] } ?? []
    }

    private func todaySleepLines(_ today: SessionSnapshot) -> [String] {
        var out: [String] = []
        if let sleep = today.sleep {
            let hours = sleep.totalSleepMinutes / 60
            let mins = sleep.totalSleepMinutes % 60
            out.append(
                "Sleep: \(hours)h \(mins)m, \(sleepEfficiencyClause(sleep))" +
                    (sleep.isShortSleep ? " (short)" : "") +
                    (sleep.isFragmented ? " (fragmented)" : "")
            )
        }
        return out
    }

    /// Training load and the user's own rating of how they feel.
    private func todayLoadAndFeelingLines(_ today: SessionSnapshot) -> [String] {
        var out: [String] = []
        if let training = today.training { out.append(trainingLoadCore(training)) }
        if let feeling = today.morningFeeling {
            let label = MorningFeelingScale.label(for: feeling).map { " (\($0))" } ?? ""
            out.append("Self-rated feeling: \(feeling)/5\(label)")
        }
        return out
    }

    /// The night before the latest session — a rich snapshot so
    /// day-over-day comparisons have real values on both sides rather than
    /// one side and a memory. Headed by the day it is from, like the latest.
    private func yesterdayLines(formatter: ISO8601DateFormatter) -> [String] {
        var out: [String] = []
        if let y = yesterday {
            out.append("")
            out.append(Self.compactSessionHeader(y, now: generatedAt))
            out.append("Date: \(formatter.string(from: y.startDate))")
            out += yesterdayMetricLines(y)
        }
        if let yd = yesterdayDiagnostic {
            out.append("Previous session's summary: \(yd.analysisTitle) — \(yd.analysisExplanation)")
        }
        return out
    }

    /// "--- Session — TODAY ---", "--- Session — YESTERDAY ---", or, for an
    /// older one, "--- Session — MOST RECENT, recorded <yyyy-MM-dd> (4 days
    /// ago, NOT today) ---": the day label `renderLiveStateForCloud` uses,
    /// so the on-device and no-tools paths never present an old night as
    /// this morning's. Measured from `generatedAt`, so the header changes
    /// only when the day does and the render stays cache-stable.
    static func compactSessionHeader(_ session: SessionSnapshot, now: Date) -> String {
        "--- Session — \(liveStateDayLabel(session, now: now).dropLast()) ---"
    }

    /// Score, HRV, overnight HR, sleep, training load, and the self-rating —
    /// each line present only when that half of the night was captured.
    private func yesterdayMetricLines(_ y: SessionSnapshot) -> [String] {
        var out: [String] = []
        if let score = y.recoveryScore {
            let tier = y.scoreTier.map { " (Tier \($0))" } ?? ""
            out.append("Recovery score: \(Self.shownScoreText(score))" + tier)
        }
        if let td = y.timeDomain { out.append(hrvLine(td)) }
        if let oh = y.overnightHR { out.append(overnightHRLine(oh)) }
        if let sleep = y.sleep {
            let (h, m) = (sleep.totalSleepMinutes / 60, sleep.totalSleepMinutes % 60)
            out.append("Sleep: \(h)h \(m)m, \(sleepEfficiencyClause(sleep))")
        }
        if let training = y.training { out.append(trainingLoadLine(training)) }
        if let feeling = y.morningFeeling { out.append("Self-rated feeling: \(feeling)/5") }
        return out
    }

    /// "Overnight HR: nadir 48bpm at 3:14 AM, range 46–71".
    private func overnightHRLine(_ oh: OvernightHRSnapshot) -> String {
        var line = "Overnight HR: nadir \(formatNum(oh.nadirBPM, 0))bpm"
        if let at = oh.nadirAt {
            let df = DateFormatter()
            df.dateFormat = "h:mm a"
            line += " at \(df.string(from: at))"
        }
        return line + ", range \(formatNum(oh.minBPM, 0))–\(formatNum(oh.maxBPM, 0))"
    }

    /// "Training: ATL 44, CTL 29, TSB -15.5, ACWR 1.54, prior-day load 88".
    /// The prior-day figure is the day's load on the TSS scale ATL and CTL
    /// are on, so it is named load, not TRIMP.
    private func trainingLoadLine(_ training: TrainingSnapshot) -> String {
        trainingLoadCore(training) + ", prior-day load \(formatNum(training.yesterdayTrimp, 0))"
    }

    /// "Training: ATL 44, CTL 29, TSB -15.5, ACWR 1.54" — today's line, and
    /// the start of yesterday's.
    private func trainingLoadCore(_ training: TrainingSnapshot) -> String {
        var line = "Training: ATL \(formatNum(training.atl, 0)), CTL \(formatNum(training.ctl, 0)), TSB \(formatNum(training.tsb, 1))"
        if let acwr = training.acwr { line += ", ACWR \(formatNum(acwr, 2))" }
        return line
    }

    /// Earlier overnight sessions (before the ones shown as today and
    /// yesterday), one line each with training too. `recent` also holds
    /// workouts, so it is filtered to nights rather than assuming its first
    /// two entries are today and yesterday.
    private func earlierSessionLines() -> [String] {
        let cutoff = (yesterday ?? today)?.startDate ?? .distantFuture
        let earlier = Array(recent.filter {
            $0.sessionType == SessionType.overnight.rawValue && $0.date < cutoff
        }.prefix(5))
        guard !earlier.isEmpty else { return [] }
        let dateOnly = DateFormatter()
        dateOnly.locale = Locale(identifier: "en_US_POSIX")
        dateOnly.calendar = Calendar(identifier: .gregorian)
        dateOnly.dateFormat = "yyyy-MM-dd"
        return ["", "--- Earlier sessions (most recent first) ---"]
            + earlier.map { earlierSessionLine($0, dateFormatter: dateOnly) }
    }

    /// One earlier session as a single line. Each field appears only when that
    /// night captured it, so a strap-only night still renders cleanly.
    private func earlierSessionLine(_ s: SessionSnapshotLite, dateFormatter: DateFormatter) -> String {
        var line = dateFormatter.string(from: s.date)
        if let r = s.recoveryScore { line += " score \(Self.shownScoreText(r))" }
        if let r = s.rmssd { line += " RMSSD \(formatNum(r, 1))ms" }
        if let h = s.meanHR { line += " HR \(formatNum(h, 0))bpm" }
        if let sl = s.sleepMinutes { line += " sleep \(sl / 60)h\(sl % 60)m" }
        if let deep = s.deepSleepMinutes { line += " deep \(deep)m" }
        if let rem = s.remSleepMinutes { line += " REM \(rem)m" }
        if let dip = s.nocturnalDipPercent { line += " dip \(formatNum(dip, 1))%" }
        if let tsb = s.tsb { line += " TSB \(formatNum(tsb, 1))" }
        if let acwr = s.acwr { line += " ACWR \(formatNum(acwr, 2))" }
        if let yt = s.yesterdayTrimp, yt > 0 { line += " prior-day load \(formatNum(yt, 0))" }
        if let f = s.morningFeeling { line += " feel \(f)/5" }
        return line
    }

    /// Baselines, so "how do I compare to my baseline?" has real numbers behind
    /// it instead of an invitation to guess.
    private func baselineLines() -> [String] {
        var out: [String] = []
        // Baselines so "how do I compare to my baseline?" has real numbers.
        if let b = baselines {
            out.append("")
            out.append("--- Personal baseline (\(b.daysInWindow)-day rolling) ---")
            if let r = b.rmssdBaseline { out.append("RMSSD baseline: \(formatNum(r, 1))ms") }
            if let s = b.sdnnBaseline { out.append("SDNN baseline: \(formatNum(s, 1))ms") }
            if let h = b.meanHRBaseline { out.append("Mean HR baseline: \(formatNum(h, 1))bpm") }
            if let s = b.stressIndexBaseline { out.append("Stress index baseline: \(formatNum(s, 1))") }
        }
        return out
    }

    /// The compressed 7-day summary.
    private func weeklySummaryLines() -> [String] {
        guard let trends = trends7Day else { return [] }
        var out = [
            "",
            "--- 7-day trend (\(trends.dataPointCount) sessions) ---",
            "Overall: \(trends.overallTrend)"
        ]
        out.append(contentsOf: trends.metrics.prefix(4).map(metricTrendLine))
        return out
    }

    private func metricTrendLine(_ metric: TrendSnapshot.MetricTrend) -> String {
        var line = "\(metric.metric): mean \(formatNum(metric.mean, 1)), \(metric.trend.lowercased())"
        if let dev = metric.deviationFromBaseline {
            line += ", \(formatNum(dev, 0))% vs baseline"
        }
        return line
    }

    /// The pre-computed narrative — the heaviest hitter in the dump.
    private func narrativeLines() -> [String] {
        guard let summary = analysisSummary else { return [] }
        var out = ["", "--- Summary ---", "\(summary.analysisTitle) — \(summary.analysisExplanation)"]
        if !summary.probableCauses.isEmpty {
            out.append("Probable causes:")
            out += summary.probableCauses.prefix(3).map {
                "  • [\($0.confidence)] \($0.cause): \($0.explanation)"
            }
        }
        if !summary.keyFindings.isEmpty {
            out.append("Key findings:")
            out += summary.keyFindings.prefix(3).map { "  • \($0)" }
        }
        if !summary.actionableSteps.isEmpty {
            out.append("Suggested actions:")
            out += summary.actionableSteps.prefix(3).map { "  • \($0)" }
        }
        return out
    }

    /// Compact render targeted at Apple's on-device model (~1.5K tokens).
    /// Today's headline numbers + brief 7-day trend + key findings.
    /// Drops per-metric breakdowns and historical session list.
    ///
    /// `includeAmbientLocation`: the 📍 LOCATION line carries
    /// street-level position. On-device (Apple) renders keep it always —
    /// nothing leaves the phone. When this render is bound for a CLOUD
    /// provider (no-tools fallback, Apple-guardrail escalation), callers
    /// must pass the same disclosure-matched gate `renderLiveStateForCloud`
    /// uses: ambient location goes to the cloud only during an active
    /// workout (ProviderConsentSheet promises exactly that).
    /// Each prompt section has its own builder below; `CompactRenderParityTests`
    /// pins the output, since every byte of it is the contract with the
    /// providers.
    /// Deliberately no per-render `Generated:` ISO timestamp:
    /// rebuilt from `Date()` every send, it would make every
    /// provider's prompt-cache fingerprint change minute-by-minute
    /// even when nothing else moved. `nowSnapshot()` in the
    /// variable system block already gives the model the current time,
    /// so the line would be redundant AND the single biggest cache-buster
    /// in `compactRender`, since the dump goes to every provider, not
    /// just Apple.
    func compactRender(includeAmbientLocation: Bool = true) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var out = ["=== Emuqu — User Context (compact) ==="]
        out += unreadableLine.map { [$0] } ?? []
        out += liveWorkoutLines(formatter: formatter)
        out += liveHRVLines()
        out += ambientLocationLines(includeAmbientLocation: includeAmbientLocation)
        out += profileLines()
        out += todayLines(formatter: formatter)
        out += yesterdayLines(formatter: formatter)
        out += compactChangeLines()
        out += earlierSessionLines()
        out += baselineLines()
        out += weeklySummaryLines()
        out += narrativeLines()
        out += recentWorkoutLines()
        return out.joined(separator: "\n")
    }
}
