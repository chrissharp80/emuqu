import CoreLocation
@testable import Emuqu
import Foundation

/// A live-eval question: one or more turns of one conversation, each asked
/// at a second of the run, typed or spoken. The last turn's reply is graded
/// against `expected`, by the history eval's rules.
struct FloLiveQuestion: Sendable {
    struct Turn: Sendable {
        let text: String
        let atSecond: Int
        let voice: Bool
    }

    let id: String
    let category: String
    let turns: [Turn]
    let expected: EvalJSON
    let gradingNote: String

    /// As the history eval's question, for its grader and report.
    var graded: FloEvalQuestion {
        FloEvalQuestion(
            id: id, category: category, question: turns.map(\.text).joined(separator: " / "),
            asOf: "run+\(turns.last?.atSecond ?? 0)s", expected: expected, gradingNote: gradingNote
        )
    }

    static func load(from url: URL) throws -> [FloLiveQuestion] {
        guard case let .array(items)? = try EvalJSON.load(from: url)["questions"] else { throw EvalSeedError.malformed("questions") }
        return try items.map(question)
    }

    private static func question(_ item: EvalJSON) throws -> FloLiveQuestion {
        guard let id = item["id"]?.string, let category = item["category"]?.string, case let .array(turns)? = item["turns"],
              let expected = item["expected"] else { throw EvalSeedError.malformed("live question") }
        let parsed = try turns.map { turn -> Turn in
            guard let text = turn["text"]?.string, let second = turn["at_sec"]?.number else { throw EvalSeedError.malformed("turn of \(id)") }
            return Turn(text: text, atSecond: Int(second), voice: turn["voice"]?.bool ?? false)
        }
        guard !parsed.isEmpty else { throw EvalSeedError.malformed("\(id) has no turns") }
        return FloLiveQuestion(id: id, category: category, turns: parsed, expected: expected, gradingNote: item["grading_note"]?.string ?? "")
    }
}

/// One pass over the live questions. Each is a fresh conversation; before
/// each turn the app's live state is held at that turn's second of the run.
/// A spoken turn first goes where the app sends one, the answers the app
/// gives without a model (`DeterministicIntent`), and reaches the provider
/// only when none of them answers.
@MainActor
struct FloLiveRun {
    let config: FloEvalConfig
    let world: FloEvalWorld
    let feed: FloLiveFeed

    func answerAll() async throws -> [FloEvalOutcome] {
        let questions = try FloLiveQuestion.load(from: config.seedDirectory.appendingPathComponent("questions.json"))
        let splits = FloEvalSplit.assign(questions.map(\.graded))
        let provider = world.provider()
        guard let model = world.model(of: provider) else { throw EvalSeedError.malformed("no model for \(provider.id.rawValue)") }
        let driver = FloEvalTurnDriver(services: ChatServices(world.dependencies), provider: provider, model: model, directory: world.directory)
        let info = FloEvalRunInfo(provider: provider.id.rawValue, model: model.apiID, startedAt: ISO8601DateFormatter().string(from: Date()), questionCount: questions.count)
        let grader = FloEvalGrader(datasetNumbers: "")
        var outcomes: [FloEvalOutcome] = []
        for question in questions.sorted(by: { $0.id < $1.id }) {
            let transcript = await conversation(question, driver: driver)
            outcomes.append(FloEvalOutcome(
                question: question.graded, split: splits[question.id] ?? .heldout, transcript: transcript, grade: grader.grade(question.graded, transcript: transcript)
            ))
            try FloEvalReport.write(outcomes, run: info, to: config.outputDirectory)
        }
        feed.stop()
        return outcomes
    }

    private func conversation(_ question: FloLiveQuestion, driver: FloEvalTurnDriver) async -> FloEvalTranscript {
        var history: [ChatTurn] = []
        var last = FloEvalTranscript()
        for turn in question.turns {
            feed.hold(at: turn.atSecond)
            last = await answer(turn, history: history, driver: driver)
            history += [ChatTurn(role: .user, text: turn.text), ChatTurn(role: .assistant, text: last.reply)]
        }
        return last
    }

    /// In the order `AssistantViewModel.send` takes: the medical guard, then
    /// for a spoken turn the app's own answers, then the provider.
    private func answer(_ turn: FloLiveQuestion.Turn, history: [ChatTurn], driver: FloEvalTurnDriver) async -> FloEvalTranscript {
        if let reply = driver.medicalGuardReply(turn.text) {
            return FloEvalTranscript(reply: reply, answeredOnDevice: true)
        }
        if turn.voice, let reply = DeterministicIntent.tryMatch(turn.text, in: DeterministicIntent.MatchContext(
            now: Date(), archive: world.archive, userSettings: world.settings.settings, liveWorkout: feed.broker.currentSnapshot()
        )) {
            var transcript = FloEvalTranscript(reply: reply)
            transcript.answeredByApp = true
            transcript.toolResults = [await liveRecordJSON()]
            return transcript
        }
        return await driver.ask(turn.text, history: history, voice: turn.voice)
    }
}

extension FloLiveRun {
    /// The live record the app's own answer was built from, as the model's
    /// tool would return it, so the grader checks that answer's numbers
    /// against the same data.
    func liveRecordJSON() async -> String {
        let registry = AppFactResolverFactory.build(
            archive: world.archive, settings: { [settings = world.settings.settings] in settings }, services: FactServices(world.dependencies)
        )
        return await CompactToolRouter(registry: registry).resolveTool(name: "get_workout_live", argsJSON: "{}").toolResultJSON(asOf: registry.now())
    }
}

/// The earlier runs of the same loop, archived as the app's own workouts:
/// GPS track, a sample a second, distance, climb, splits and the recognised
/// route's name, so the live facts that compare with earlier runs read them.
@MainActor
enum FloLivePriors {
    static func archive(_ scenario: FloLiveScenario, into archive: SessionArchive) throws {
        let midnight = Calendar.current.startOfDay(for: Date())
        for prior in scenario.priors {
            guard let day = Calendar.current.date(byAdding: .day, value: -prior.daysAgo, to: midnight) else { continue }
            let start = day.addingTimeInterval(prior.startLocalHour * 3_600)
            _ = try archive.archive(session(prior.rows, start: start, route: scenario.route.name), skipSameNightMerge: true)
        }
    }

    private static func session(_ rows: [FloLiveScenario.Row], start: Date, route: String) -> HRVSession {
        let duration = Double(rows.last?.t ?? 0)
        var session = HRVSession(startDate: start, tags: [], sessionType: .workout)
        session.endDate = start.addingTimeInterval(duration)
        session.state = .complete
        var metadata = WorkoutMetadata(sport: .run)
        let fixes = stride(from: 0, to: rows.count, by: 5).map { FloLiveSamples.location(rows[$0], heading: -1, at: start.addingTimeInterval(Double(rows[$0].t))) }
        metadata.gpsPolyline = WorkoutAnalyzer.encodePolyline(track: fixes)
        metadata.gpsFixTimes = WorkoutAnalyzer.encodeFixTimes(track: fixes)
        metadata.samples = FloLiveSamples.samples(rows[...])
        metadata.distanceMeters = rows.last?.distanceM
        metadata.elevationGainMeters = zip(rows, rows.dropFirst()).map { max(0, $1.altM - $0.altM) }.reduce(0, +)
        metadata.activeSeconds = duration
        metadata.splits = splits(rows)
        metadata.recognizedRouteName = route
        session.workoutMetadata = metadata
        return session
    }

    private static func splits(_ rows: [FloLiveScenario.Row]) -> [Split] {
        let total = Int((rows.last?.distanceM ?? 0) / 1_000)
        return (0 ..< total).compactMap { index -> Split? in
            let lap = rows.filter { $0.distanceM >= Double(index) * 1_000 && $0.distanceM < Double(index + 1) * 1_000 }
            guard let first = lap.first, let last = lap.last else { return nil }
            let seconds = Double(last.t - first.t + 1)
            return Split(
                index: index + 1, distanceMeters: 1_000, durationSeconds: seconds,
                averageHR: lap.map(\.hr).reduce(0, +) / Double(lap.count), averagePaceSecPerKm: seconds, elevationGainMeters: nil
            )
        }
    }
}
