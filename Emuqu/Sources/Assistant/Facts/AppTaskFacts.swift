import CoreLocation
import Foundation

// App tasks the coach does when the user asks, each through the path the
// app's own screen takes: deleting a saved route (the Routes page, which
// also stops a live workout following it), starting, ending or discarding a
// Get Me Back trail (the Fitness tab card, with its safety disclaimer the
// first time), importing a workout Apple Health has and Emuqu doesn't (the
// import sheet), the recording left on the Polar strap (the Record tab's
// Recover Data), and a report opened on the Reports screen (the Dashboard's
// report menu).
struct AppTaskNamespace: FactNamespaceResolver {
    let namespace = "app"
    let services: FactServices

    var entries: [FactEntry] {
        [appTaskEntry]
    }

    static let appTaskDescription = """
        [ACTION] Does an app task, ONLY when the user asks for it in this turn. `do`: \
        'delete_route' with `name` (asks the user first); \
        'start_trail' (Get Me Back: drops a pin here and records the way back; optional `label`, kept only when it is the user's own words from their message, at most 80 characters), 'end_trail' (keeps it in their history; asks first), 'discard_trail' (deletes it, asks first); \
        'list_health_imports' (workouts in Apple Health from the last 30 days that Emuqu doesn't have: from Strava, Garmin, another watch), 'import_health_workout' with `date` YYYY-MM-DD \
        and optional `sport` (imports that one: heart rate, distance and route, no HRV or α1; asks first); \
        'strap_status' (whether a recording is waiting on the Polar strap), 'download_strap_recording' (downloads it, which stops a recording still running on the strap; asks first; the user then reviews and accepts it on the Record tab); \
        'open_report' with `kind` 'recovery' (the latest night), 'workout' (the latest workout) or 'daily' (the latest day with a workout): opens the Reports screen on that report, where the user previews, emails or copies it. \
        Returns what was done; say it in a few words, and never claim a step the result doesn't show.
        """

    /// What each operation may change, and whether the user confirms it first.
    private static let appTaskWrites: ActionWritePolicy = .byOperation(selector: "do", [
        "delete_route": .confirmed,
        "start_trail": .unconfirmed(reason: "starts a Get Me Back trail kept on the phone, which the user ends or discards with one tap; the first one asks, and a label is kept only when the user's latest message names it"),
        "end_trail": .confirmed,
        "discard_trail": .confirmed,
        "list_health_imports": .readOnly,
        "import_health_workout": .confirmed,
        "strap_status": .readOnly,
        "download_strap_recording": .confirmed,
        "open_report": .unconfirmed(reason: "opens the Reports screen on the report; nothing is made or sent until the user taps there")
    ])

    private var appTaskEntry: FactEntry {
        .actionAsync(
            key: "app.task",
            description: Self.appTaskDescription,
            parameters: [
                ActionParam("do", "The task — see description"),
                ActionParam("name", "For delete_route: the saved route's name", required: false),
                ActionParam("label", "For start_trail: an optional name for the trail", required: false),
                ActionParam("date", "For import_health_workout: YYYY-MM-DD", required: false),
                ActionParam("sport", "For import_health_workout: optional sport", required: false),
                ActionParam("kind", "For open_report: 'recovery', 'workout' or 'daily'", required: false)
            ],
            writes: Self.appTaskWrites
        ) { args in await appTaskRun(args) }
    }

    @MainActor
    private func appTaskRun(_ args: [String: String]) async -> FactValue {
        switch args["do"]?.lowercased() {
        case "delete_route": return deleteRoute(args["name"])
        case "start_trail": return startTrail(args["label"])
        case "end_trail": return endTrail()
        case "discard_trail": return discardTrail()
        case "list_health_imports": return await AppTaskHealthImport(services: services).appTaskHealthList()
        case "import_health_workout": return await AppTaskHealthImport(services: services).appTaskHealthImportOne(date: args["date"], sport: args["sport"])
        case "strap_status": return await AppTaskStrap(services: services).appTaskStrapStatus()
        case "download_strap_recording": return await AppTaskStrap(services: services).appTaskStrapDownload()
        case "open_report": return AppTaskReport(services: services).appTaskOpenReport(kind: args["kind"])
        default: return .missing(reason: .invalidParameter, detail: "unknown `do`; see the tool description")
        }
    }

    private var confirmations: AssistantMemoryNamespace.DestructiveActionContext { .live(services) }

    // MARK: - Routes

    @MainActor
    private func deleteRoute(_ raw: String?) -> FactValue {
        guard let name = raw?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
            return .missing(reason: .invalidParameter, detail: "delete_route needs `name`")
        }
        let store = services.savedRouteStore
        let matches = services.savedRoutes.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        if matches.isEmpty, services.withholdsSavedRoute(named: name) { return RoutesLibraryNamespace.routeWithheld(name) }
        guard matches.count == 1, let route = matches.first else {
            return .missing(reason: .invalidParameter, detail: matches.isEmpty ? "no saved route is called \(name)" : "\(matches.count) saved routes are called \(name); rename one first")
        }
        let question = String(localized: "“\(route.name)” is removed from your routes, and the coach stops recognising it on your workouts. This can't be undone.", bundle: LanguageManager.appBundle)
        if let ask = confirmations.gate(action: "app.task.delete_route", target: route.id.uuidString, question: question) { return ask }
        guard store.remove(id: route.id) else { return .missing(reason: .internalError, detail: "the route could not be deleted; nothing changed") }
        services.recorderBox.recorder?.forgetDeletedSavedRoute(route.id)
        return .record(["done": .string("deleted the saved route"), "name": .string(route.name)])
    }

    // MARK: - Get Me Back

    @MainActor
    private func startTrail(_ label: String?) -> FactValue {
        let recorder = services.breadcrumbRecorder
        guard recorder.activeTrail == nil else { return .record(["done": .string("a Get Me Back trail is already recording")]) }
        if !UserDefaults.standard.bool(forKey: FitnessTabView.getMeBackDisclaimerSeenKey) {
            let disclaimer = FitnessTabView.getMeBackDisclaimer
            if let ask = confirmations.gate(action: "app.task.start_trail", target: "first", question: disclaimer) { return ask }
            UserDefaults.standard.set(true, forKey: FitnessTabView.getMeBackDisclaimerSeenKey)
        }
        let kept = Self.trailLabel(label, latestUserMessage: services.assistantViewModel.turns.last { $0.role == .user }?.text)
        guard recorder.engage(label: kept) != .trailNotReadableYet else {
            return .missing(reason: .unreadable, detail: ActiveTrailRead.unlockToContinueDetail)
        }
        var result: [String: FactValue] = [
            "done": .string(recorder.isEngaged ? "started Get Me Back: a pin is dropped here and the way back is being recorded" : "asked for location permission; Get Me Back starts once it is allowed"),
            "how_to_follow": .string("the Fitness tab's Get Me Back card shows a compass arrow and the distance back to the start")
        ]
        if let kept { result["label"] = .string(kept) }
        if kept == nil, label?.isEmpty == false { result["label_note"] = .string("no label kept: the user's message does not name it") }
        return .record(result)
    }

    /// A trail label is a short name, as a saved route's is.
    static let maxTrailLabelLength = RoutesLibraryNamespace.maxRouteNameLength

    /// The label a trail is kept under: the model's `label` on one line
    /// (`FactTextArgument`), cut to `maxTrailLabelLength`, and only when the
    /// user's latest message names it. A trail starts without a question
    /// after the first, and its label is shown on the Get Me Back card and
    /// read back into later prompts, so a label the model took from
    /// something it read is never stored; the trail is then unlabelled and
    /// named by its start point.
    @MainActor
    static func trailLabel(_ raw: String?, latestUserMessage: String?) -> String? {
        guard let latestUserMessage else { return nil }
        let named = AssistantMemoryNamespace.normalizedForQuote(FactTextArgument.singleLine(raw))
        let said = AssistantMemoryNamespace.normalizedForQuote(latestUserMessage)
        guard !named.isEmpty, " \(said) ".contains(" \(named) ") else { return nil }
        return FactTextArgument.label(raw, limit: maxTrailLabelLength)
    }

    /// What a yes to ending or discarding a trail is bound to: the trail
    /// recording when the app asked, by when it started. A yes never ends or
    /// discards a trail started after the question.
    static func trailTarget(_ trail: BreadcrumbTrail) -> String {
        "trail started \(trail.startedAt.timeIntervalSince1970)"
    }

    @MainActor
    private func endTrail() -> FactValue {
        guard let trail = services.breadcrumbRecorder.activeTrail else { return .missing(reason: .notRecorded, detail: "no Get Me Back trail is recording") }
        let question = String(localized: "End this Get Me Back trail? The way back stops being recorded; the trail is kept in your history.", bundle: LanguageManager.appBundle)
        if let ask = confirmations.gate(action: "app.task.end_trail", target: Self.trailTarget(trail), question: question) { return ask }
        guard services.breadcrumbRecorder.endAndArchive() else { return .missing(reason: .internalError, detail: "the trail could not be saved; it is still recording") }
        return .record(["done": .string("ended the trail and kept it in the history")])
    }

    @MainActor
    private func discardTrail() -> FactValue {
        guard let trail = services.breadcrumbRecorder.activeTrail else { return .missing(reason: .notRecorded, detail: "no Get Me Back trail is recording") }
        let question = String(localized: "Discard this Get Me Back trail? It is deleted forever.", bundle: LanguageManager.appBundle)
        if let ask = confirmations.gate(action: "app.task.discard_trail", target: Self.trailTarget(trail), question: question) { return ask }
        guard services.breadcrumbRecorder.clearTrail() else { return .missing(reason: .internalError, detail: "the trail could not be discarded") }
        return .record(["done": .string("discarded the trail")])
    }
}
