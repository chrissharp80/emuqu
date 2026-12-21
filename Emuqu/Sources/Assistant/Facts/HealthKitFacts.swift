import CoreLocation
import Foundation

// The `app.healthkit.*` facts (HealthKit availability, last known heart rate,
// today's activity) and the on-demand `app.help.lookup` reference section.

// MARK: - app.healthkit.* namespace
struct AppHealthKitNamespace: FactNamespaceResolver {
    let namespace = "app"
    let services: FactServices

    var entries: [FactEntry] {
        [
            appHealthkitAvailableEntry,
            appHealthkitHeartRateLatestEntry,
            appHealthkitTodayActivityEntry,
            appHealthkitActivityWeekEntry,
            appHelpLookupTopicEntry,
            appHelpSearchEntry
        ]
    }

    private var appHealthkitAvailableEntry: FactEntry {
        .fixed(
            key: "app.healthkit.available",
            description: "Whether HealthKit is available on this device. False on the simulator and on devices where Apple's framework is missing.",
            valueType: "Bool"
        ) {
            guard let health = services.healthKitManager else { return AppleHealthWithheld.answer("Whether Apple Health is available") }
            return .boolean(health.isHealthKitAvailable)
        }
    }

    // Last known HR outside a workout: the newest HealthKit heart-rate
    // sample from the past 24 hours (usually Watch wrist HR, sometimes strap
    // history or a manual entry). `vitals.hr_now` answers "right now" with a
    // 10-minute window; this one answers "what was my last reading" and
    // reports the sample's age so an hours-old value is never passed off as
    // current.
    private var appHealthkitHeartRateLatestEntry: FactEntry {
        .fixedAsync(
            key: "app.healthkit.heart_rate_latest",
            description: Self.appHealthkitHeartRateLatestDescription,
            valueType: "Record"
        ) { await self.resolveAppHealthkitHeartRateLatest() }
    }

    @MainActor private func resolveAppHealthkitHeartRateLatest() async -> FactValue {
        guard let health = services.healthKitManager else { return AppleHealthWithheld.answer("The last heart rate in Apple Health") }
        guard health.isHealthKitAvailable else {
            return .missing(reason: .notRecorded, detail: "HealthKit not available on this device")
        }
        let now = Date()
        let samples: [HeartRateSample]
        switch await fetchedHeartRateSamples(from: health, since: now.addingTimeInterval(-24 * 60 * 60)) {
        case let .success(fetchedSamples)?: samples = fetchedSamples
        case let .failure(error)?:
            return HealthFactAnswer.missing(forFailure: error, noneDetail: "Apple Health has no heart rate Emuqu can read for the last 24 hours")
        case nil:
            return .missing(reason: .notYetComputed, detail: "HealthKit didn't answer within 3 s — this says nothing about whether there are samples; try again")
        }
        return Self.latestHeartRateRecord(samples, now: now)
    }

    /// The newest of `samples` with its source and age, or `.notRecorded`.
    private static func latestHeartRateRecord(_ samples: [HeartRateSample], now: Date) -> FactValue {
        guard let last = samples.max(by: { $0.date < $1.date }) else {
            return .missing(reason: .notRecorded, detail: "no HR samples in the last 24 hours")
        }
        return .record([
            "bpm": .integer(Int(last.hr.rounded())),
            "source": .string(last.source),
            "age_seconds": .integer(Int(now.timeIntervalSince(last.date)))
        ])
    }

    // `AssistantTimeout.onDeviceRead` ceiling. A thrown HealthKit error reports the query failure; a
    // timeout returns nil, which the caller reports as a timeout.
    @MainActor private func fetchedHeartRateSamples(
        from health: HealthKitManager, since dayAgo: Date
    ) async -> Result<[HeartRateSample], Error>? {
        let now = Date()
        let heartRate = health.heartRate
        return await FactResolveTimeout.withTimeout(.onDeviceRead) {
            do {
                return .success(try await heartRate.fetchHeartRateSamplesDetailed(from: dayAgo, to: now))
            } catch {
                return .failure(error)
            }
        }
    }

    private static let appHealthkitHeartRateLatestDescription = """
    Last known heart rate in Apple Health from the past 24 hours (Watch wrist HR, paired strap history, or manual entry). Returns the bpm value, the source name (e.g. 'Apple Watch', 'Polar H10'), and age_seconds, how long ago \
    the sample was captured; always state that age, since it can be hours old. For 'what's my HR right now' use `vitals.hr_now` (last 10 minutes only); use this for 'what was my last HR reading' or when vitals.hr_now has \
    nothing. Inside a workout, prefer `get_workout_live(field:'hr')`. Returns notRecorded when nothing has been written to HealthKit in the last 24 hours.
    """

    // Today's activity rollup (steps, walking distance, flights climbed).
    // Apple Health already aggregates these across every source (Watch,
    // iPhone pedometer, third-party apps), so this reads and returns them.
    private var appHealthkitTodayActivityEntry: FactEntry {
        .fixedAsync(
            key: "app.healthkit.today_activity",
            description: Self.appHealthkitTodayActivityDescription,
            valueType: "Record"
        ) { await self.resolveAppHealthkitTodayActivity() }
    }

    /// The last seven days of steps, distance and flights, as the Fitness
    /// tab's Daily Activity card shows them.
    private var appHealthkitActivityWeekEntry: FactEntry {
        .fixedAsync(
            key: "app.healthkit.activity_week",
            description: """
            Steps, walking/running distance and flights climbed for each of the last seven days from Apple Health, newest first, as the Fitness tab's Daily Activity card shows them: \
            'how many steps yesterday', 'my steps this week'. Each item: date (the day), step_count, walking_running_distance_meters, flights_climbed. A day Apple Health has nothing for is left out. \
            An item with `unanswered: true` (date only) was not read, because Apple Health failed or timed out for that day; never report it as 0.
            """,
            valueType: "List"
        ) { await self.resolveAppHealthkitActivityWeek() }
    }

    @MainActor private func resolveAppHealthkitActivityWeek() async -> FactValue {
        guard let health = services.healthKitManager else { return AppleHealthWithheld.answer("Steps, distance and flights") }
        guard health.isHealthKitAvailable else {
            return .missing(reason: .notRecorded, detail: "HealthKit not available on this device")
        }
        let vitals = health.vitals
        let days: [HealthKitManager.DayActivityAnswer]? = await FactResolveTimeout.withTimeout(.healthKitHistory) {
            await vitals.fetchDailyActivityAnswer(days: 7)
        }
        return Self.activityWeekValue(days)
    }

    /// `app.healthkit.activity_week` from the day answers (nil: the read
    /// timed out). A day Apple Health did not answer is an item with
    /// `unanswered: true` and no counts; every day unanswered, or the
    /// timeout, is `.notYetComputed`; days with nothing recorded are left out.
    static func activityWeekValue(_ days: [HealthKitManager.DayActivityAnswer]?) -> FactValue {
        guard let days, days.contains(where: { $0.activity != nil }) else { return HealthFactAnswer.unanswered }
        let items = days.compactMap(activityWeekItem)
        guard !items.isEmpty else {
            return .missing(reason: .notRecorded, detail: "Apple Health returned no steps, distance or flights for the last seven days, or Emuqu can't read them; don't report 0 steps")
        }
        return .list(items)
    }

    private static func activityWeekItem(_ answer: HealthKitManager.DayActivityAnswer) -> FactValue? {
        switch answer {
        case let .unanswered(day): return .record(["date": .date(day), "unanswered": .boolean(true)])
        case let .answered(day):
            guard day.stepCount > 0 || day.distanceMeters > 0 || day.flightsClimbed > 0 else { return nil }
            return .record([
                "date": .date(day.date), "step_count": .integer(day.stepCount),
                "walking_running_distance_meters": .double(day.distanceMeters), "flights_climbed": .integer(day.flightsClimbed)
            ])
        }
    }

    @MainActor private func resolveAppHealthkitTodayActivity() async -> FactValue {
        guard let health = services.healthKitManager else { return AppleHealthWithheld.answer("Today's steps, distance and flights") }
        guard health.isHealthKitAvailable else {
            return .missing(reason: .notRecorded, detail: "HealthKit not available on this device")
        }
        let vitals = health.vitals
        let today: HealthKitManager.DayActivityAnswer? = await FactResolveTimeout.withTimeout(.onDeviceRead) {
            await vitals.fetchDailyActivityAnswer(days: 1).first
        }
        return Self.todayActivityValue(today)
    }

    /// `app.healthkit.today_activity` from today's answer: unanswered (or a
    /// read that timed out, nil) is `.notYetComputed`, never 0 steps.
    static func todayActivityValue(_ today: HealthKitManager.DayActivityAnswer?) -> FactValue {
        guard let summary = today?.activity else { return HealthFactAnswer.unanswered }
        return activityValue(summary)
    }

    /// The sums read 0 both for a day with nothing recorded and when Emuqu
    /// cannot read these types, so all three at 0 is not reported as data.
    private static func activityValue(_ summary: HealthKitManager.DailyActivity) -> FactValue {
        guard summary.stepCount > 0 || summary.distanceMeters > 0 || summary.flightsClimbed > 0 else {
            return .missing(reason: .notRecorded, detail: "Apple Health returned no steps, distance or flights for today — either nothing is recorded yet or Emuqu can't read them (Settings → Privacy & Security → Health → Emuqu); don't report 0 steps")
        }
        return .record([
            "step_count": .integer(summary.stepCount),
            "walking_running_distance_meters": .double(summary.distanceMeters),
            "flights_climbed": .integer(summary.flightsClimbed)
        ])
    }

    private static let appHealthkitTodayActivityDescription = """
    Today's HealthKit activity rollup: total step count, total walking/running distance (meters), and total flights climbed (CMPedometer staircase detection — does NOT capture gradual outdoor elevation gain). All values aggregated \
    across every source HealthKit knows about (Apple Watch, iPhone, third-party apps). Use when the user asks 'how many steps today', 'how far have I walked', 'how many flights have I done' — works without an active workout. \
    Returns notRecorded when HealthKit is unavailable, or when steps, distance and flights all come back 0 (nothing recorded yet today, or no read access — \
    say so, don't report 0 steps); notYetComputed when Apple Health fails or doesn't answer within 3 s (retry; never report 0).
    """

    // On-demand app help lookup. The prompt carries only the compact app
    // reference; this tool returns a section of the full
    // `AppKnowledgeBase.reference` when a question needs it, so turns that
    // never ask about the app don't pay for the whole manual.
    /// The Help Center's articles, searched by the user's words.
    private var appHelpSearchEntry: FactEntry {
        .parameterized(
            pattern: "app.help.search($query)",
            paramExample: "get me back",
            description: """
            Searches the Help Center's articles (about fifty: data quality, the analysis window, split sleep, Get Me Back, iCloud sync, import and export, the breathing guide, \
            the AI assistant, and the science of each metric) for the user's words and returns the best two in full: title, summary and text. Use it for how-to and 'what is' \
            questions the app reference doesn't cover. Quote what the article says; don't add steps it doesn't give.
            """,
            resolve: { query, _ in Self.helpSearch(query) }
        )
    }

    /// Words too common in the articles to tell them apart.
    private static let helpSearchFillerWords: Set<String> = ["the", "and", "how", "what", "why", "does", "get", "can", "you", "your", "app", "for", "with", "about", "work", "use"]

    @MainActor static func helpSearch(_ query: String) -> FactValue {
        let phrase = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let words = phrase.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 && !helpSearchFillerWords.contains($0) }
        guard !phrase.isEmpty else { return .missing(reason: .invalidParameter, detail: "pass a few words to search the Help Center for") }
        let scored = HelpContent.englishCategories().flatMap(\.articles).map { ($0, helpSearchScore($0, phrase: phrase, words: words)) }.filter { $0.1 > 0 }
        let best = scored.sorted { $0.1 > $1.1 }.prefix(2).map(\.0)
        guard !best.isEmpty else { return .missing(reason: .notRecorded, detail: "no Help Center article mentions \(query)") }
        return .list(best.map { .record(["title": .string($0.title), "text": .string(String($0.readableText.prefix(3_000)))]) })
    }

    /// The whole phrase in the title counts most, then in the text, then
    /// each word, a title word double.
    private static func helpSearchScore(_ article: HelpArticle, phrase: String, words: [String]) -> Int {
        let title = (article.title + " " + article.summary).lowercased(), text = article.searchableText
        let phraseScore = (title.contains(phrase) ? 20 : 0) + (text.contains(phrase) ? 8 : 0)
        return phraseScore + words.map { (title.contains($0) ? 2 : 0) + (text.contains($0) ? 1 : 0) }.reduce(0, +)
    }

    private var appHelpLookupTopicEntry: FactEntry {
        .parameterized(
            pattern: "app.help.lookup($topic)",
            paramExample: "recovery_score",
            description: """
            On-demand section of the Emuqu app reference manual. Call when the user asks an app-feature, metric-explanation, or navigation question (\"what does DFA mean\", \"how do I export\", \"where's the Fitness tab\", \"what's TRIMP\"). \
            Valid topics: \(AppKnowledgeBase.helpTopics.joined(separator: ", ")). Returns the matching section as a plain-text string. Use \
            'all' to get the entire reference at once (large — only when the user asks a broad 'tell me about the app' question).
            """,
            resolve: { topic, _ in
                .string(AppKnowledgeBase.lookup(topic: topic))
            }
        )
    }
}
