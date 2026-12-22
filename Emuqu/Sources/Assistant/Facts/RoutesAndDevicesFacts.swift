import CoreLocation
import Foundation

// The routes-library, app.now and app.devices namespaces: saved routes, the
// user's clock and time zone, and connected hardware.

// MARK: - routes.library.* namespace
//
// Surfaces the user's curated route library to the AI as both readable
// facts ("what routes do I have?", "tell me about Daily 1") AND
// mutation actions ("rename Daily 1 to Morning Loop", "save today's
// walk as Long Loop"). Mutations are gated by the system-prompt rule
// that mutation tools require explicit user instruction with the new
// value — the registry can't read intent, so the prompt enforces it.
//
// SavedRouteStore is @MainActor (it is `@Observable` and publishes route
// mutations to the Settings → My Routes view); the namespace and its
// resolvers are main-actor isolated (`FactNamespaceResolver`), so the
// compiler checks every read and write.
//
// Save-workout's implicit subject is the newest workout with a GPS
// polyline: "save my last walk as Daily 1" means the one just finished,
// even if an indoor ride came after it. For "save the walk from Tuesday"
// the model passes the optional `date` arg to the `routes.library.save_workout`
// action, which adds the route to the library.
struct RoutesLibraryNamespace: FactNamespaceResolver {
    let namespace = "routes"
    let services: FactServices
    let archive: FactArchive

    /// The saved routes this provider may see: under `.withoutAppleHealth`
    /// none read, or perhaps read, from Apple Health (`FactServices.savedRoutes`).
    private func currentRoutes() -> [SavedRoute] {
        services.savedRoutes
    }

    /// The answer for a saved route called `name` this provider is not given
    /// (`FactServices.withholdsSavedRoute`): it exists, and the user can
    /// manage it in the app.
    static func routeWithheld(_ name: String) -> FactValue {
        .missing(reason: .notSharedWithProvider, detail: "the user has a saved route called '\(name)', but it was, or may have been, \(withheldRouteDetail)")
    }

    /// Where a saved route not given to this provider was, or may have been,
    /// read from, and what is left to do.
    private static let withheldRouteDetail = """
        read from an Apple Watch workout in Apple Health. \(AppleHealthWithheld.appleRule) Nothing was read or \
        changed. The user can manage it in the app's route library
        """

    /// The answer while the saved-route library cannot be read: its list
    /// would read as empty and a change would not be saved. Nil when readable.
    private func libraryUnreadable() -> FactValue? {
        let readable = services.savedRouteStore.isLibraryReadable()
        guard !readable else { return nil }
        return .missing(
            reason: .notRecorded,
            detail: "the saved-route library can't be read right now (phone not unlocked since a restart, or the file is damaged); nothing was read or changed — ask again after unlocking the phone"
        )
    }

    /// Workouts that could be saved, newest first: the ones started on
    /// `dateISO`, read by the day rule every workout lookup uses
    /// (`WorkoutNamespace.entriesOnDay`), or without a date the
    /// `recentRouteCandidates` most recent.
    private func workoutCandidates(matching dateISO: String?) -> [SessionArchiveEntry] {
        let workouts = WorkoutNamespace(services: services, archive: archive)
        guard let dateISO else { return Array(workouts.workoutEntries().prefix(Self.recentRouteCandidates)) }
        return workouts.entriesOnDay(dateISO).reversed()
    }

    /// How many recent workouts a save without a date looks through.
    private static let recentRouteCandidates = 20

    /// The first candidate whose session has a GPS polyline, as a route.
    private func firstSavableRoute(
        in candidates: [SessionArchiveEntry], name: String
    ) -> (route: SavedRoute, entry: SessionArchiveEntry)? {
        for entry in candidates {
            guard let session = archive.retrieveLightweightOrLog(entry.sessionId),
                  let route = SavedRoute.from(session: session, name: name) else { continue }
            return (route, entry)
        }
        return nil
    }

    private func renderRouteSummary(_ route: SavedRoute) -> FactValue {
        let dateFmt = ISO8601DateFormatter()
        dateFmt.formatOptions = [.withInternetDateTime]
        return .record([
            "id": .string(route.id.uuidString),
            "name": .string(route.name),
            "sport": .string(route.sport.rawValue),
            "created_at": .string(dateFmt.string(from: route.createdAt)),
            "distance_meters": .double(route.totalDistanceMeters),
            "ascent_meters": .double(route.totalAscentMeters),
            "descent_meters": .double(route.totalDescentMeters),
            "climb_count": .integer(route.climbCount)
        ])
    }

    var entries: [FactEntry] {
        [
            routesLibraryCountEntry,
            routesLibraryListEntry,
            routesLibraryRenameEntry,
            routesLibrarySaveWorkoutEntry,
            // Engages a saved route as the active turn-by-turn session: a step
            // list built from the saved polyline (turn detection + OSM road
            // names via SavedRouteStepBuilder), run by ActiveRouteSession.
            routesLibraryEngageEntry
        ]
    }

    // ── Reads ─────────────────────────────────────────────────
    private var routesLibraryCountEntry: FactEntry {
        .fixed(
            key: "routes.library.count",
            description: "How many routes the user has saved in their route library. Cheap; call this first if you only need a count.",
            valueType: "Int"
        ) {
            if let unreadable = self.libraryUnreadable() { return unreadable }
            return .integer(self.currentRoutes().count)
        }
    }

    private var routesLibraryListEntry: FactEntry {
        .fixed(
            key: "routes.library.list",
            description: """
            All routes the user has saved in their library, newest-saved first. Each entry has id, name, sport, created_at, distance_meters, ascent_meters, descent_meters, climb_count. Use the 'name' field when speaking about a specific \
            route to the user — IDs are UUIDs and not user-facing.
            """,
            valueType: "List"
        ) { self.resolveRoutesLibraryList() }
    }

    /// The routes this provider may see, newest first; when it may see none
    /// of a library that holds some, that they are not shared.
    private func resolveRoutesLibraryList() -> FactValue {
        if let unreadable = libraryUnreadable() { return unreadable }
        let routes = currentRoutes().sorted { $0.createdAt > $1.createdAt }
        guard routes.isEmpty else { return .list(routes.map(renderRouteSummary)) }
        guard services.savedRouteStore.routes.isEmpty else {
            return .missing(reason: .notSharedWithProvider, detail: "the user has saved routes, but each was, or may have been, \(Self.withheldRouteDetail)")
        }
        return .missing(reason: .notRecorded, detail: "user has no saved routes")
    }

    // ── Actions (mutations) ───────────────────────────────────
    private var routesLibraryRenameEntry: FactEntry {
        .action(
            key: "routes.library.rename",
            description: """
            [ACTION] Rename one of the user's saved routes. ONLY call this when the user explicitly asks for a rename and supplies the new name in the current turn — never on inference. Matches `current_name` case-insensitively. Errors \
            if no route matches, or if multiple routes share that name (saved-route names aren't unique). Returns a confirmation record with the old + new name on success. \
            The first call renames nothing and returns status=confirmation_required with an ask_user question: ask it and end your reply; call again with the same arguments only if their next message \
            is a plain yes.
            """,
            parameters: [
                ActionParam("current_name", "The exact current name of the saved route to rename (case-insensitive). Example: 'Daily 1'."),
                ActionParam("new_name", "The new name the user has asked for. Example: 'Morning Loop'.")
            ],
            writes: .confirmed
        ) { args in self.resolveRoutesLibraryRename(args) }
    }

    private func resolveRoutesLibraryRename(_ args: [String: String]) -> FactValue {
        guard let current = args["current_name"]?.trimmingCharacters(in: .whitespaces),
              !current.isEmpty
        else {
            return .missing(reason: .invalidParameter, detail: "current_name is required and must be non-empty")
        }
        let new = FactTextArgument.singleLine(args["new_name"])
        guard !new.isEmpty else {
            return .missing(reason: .invalidParameter, detail: "new_name is required and must be non-empty")
        }
        if let problem = Self.routeNameProblem(new) { return problem }
        if let unreadable = libraryUnreadable() { return unreadable }
        let matches = self.currentRoutes().filter { $0.name.caseInsensitiveCompare(current) == .orderedSame }
        guard matches.count == 1 else {
            return ambiguousRoute(name: current, matches: matches.count)
        }
        return renameUnconfirmed(matches[0], to: new) ?? renamed(matches[0], to: new)
    }

    /// The answer asking the user first, else nil once they confirmed this
    /// rename. A name the model took from what it read (a web page, a
    /// contact's notes) is shown to the user before it replaces theirs.
    private func renameUnconfirmed(_ target: SavedRoute, to new: String) -> FactValue? {
        AssistantMemoryNamespace.DestructiveActionContext.live(services).gate(
            action: "routes.library.rename", target: "\(target.id.uuidString) \(new)",
            question: String(localized: "Rename your route “\(target.name)” to “\(new)”?", bundle: LanguageManager.appBundle)
        )
    }

    private func renamed(_ target: SavedRoute, to new: String) -> FactValue {
        let saved = services.savedRouteStore.rename(id: target.id, to: new)
        guard saved else {
            return libraryUnreadable() ?? .missing(reason: .notRecorded, detail: "the rename could not be saved; nothing was changed")
        }
        return .record([
            "status": .string("renamed"),
            "id": .string(target.id.uuidString),
            "old_name": .string(target.name),
            "new_name": .string(new)
        ])
    }

    private var routesLibrarySaveWorkoutEntry: FactEntry {
        .action(
            key: "routes.library.save_workout",
            description: """
            [ACTION] Save a recent workout to the user's route library under the given name. ONLY call this when the user explicitly asks to save a workout and supplies the new route name in the current turn — never on inference. Without \
            a `date`, saves the newest of the 20 most recent workouts that has a GPS polyline, skipping indoor / no-fix sessions. With `date` (yyyy-MM-dd), saves that day's latest workout with a polyline. Errors if none has one. If that \
            workout's route is already in the library, returns status 'already_saved' with the existing route's name instead of adding a copy. Names are at most 80 characters. \
            The first call saves nothing and returns status=confirmation_required with an ask_user question: ask it and end your reply; call again with the same arguments only if their next message \
            is a plain yes.
            """,
            parameters: [
                ActionParam("name", "The name the user has asked to save the route under. Example: 'Daily 1'."),
                ActionParam("date", "Optional yyyy-MM-dd date of the workout to save. Omit (or pass empty string) to save the newest GPS workout among the \(Self.recentRouteCandidates) most recent.", required: false)
            ],
            writes: .confirmed
        ) { args in self.resolveRoutesLibrarySaveWorkout(args) }
    }

    private func resolveRoutesLibrarySaveWorkout(_ args: [String: String]) -> FactValue {
        let name = FactTextArgument.singleLine(args["name"])
        guard !name.isEmpty else { return .missing(reason: .invalidParameter, detail: "name is required and must be non-empty") }
        if let problem = Self.routeNameProblem(name) ?? libraryUnreadable() { return problem }
        let candidates = workoutCandidates(matching: requestedDate(args))
        guard !candidates.isEmpty else {
            let detail = requestedDate(args).map { "no workout on \($0)" } ?? "no recent workouts in archive"
            return .missing(reason: .notRecorded, detail: detail)
        }
        guard let found = firstSavableRoute(in: candidates, name: name) else {
            return .missing(reason: .invalidParameter, detail: "no GPS polyline on the matching workouts — indoor or no-fix sessions can't be saved as routes")
        }
        return Self.saveWorkoutRoute(
            found.route, workout: (found.entry.sessionId, found.entry.date),
            store: services.savedRouteStore, sharing: services.sharing, context: .live(services)
        )
    }

    /// Route names are shown in lists and read back into later prompts by
    /// `routes.library.list`, so a name stays a short label.
    static let maxRouteNameLength = 80

    /// Why a route name can't be stored, or nil when it is short enough.
    static func routeNameProblem(_ name: String) -> FactValue? {
        guard name.count > maxRouteNameLength else { return nil }
        return .missing(
            reason: .invalidParameter,
            detail: "the route name is \(name.count) characters; keep it to \(maxRouteNameLength) or fewer and call again"
        )
    }

    /// Adds the workout's route under the model's name once the user, shown
    /// that name by the app, confirmed it, unless the library already holds
    /// the same recorded path (a second copy would leave two same-named
    /// routes, which rename and engage refuse as ambiguous). The name can
    /// come from what the model read, and `routes.library.list` reads it
    /// back into later prompts. The request is bound to the workout and the
    /// name, since the route's own id is new on every call. A copy already
    /// held that `sharing` may not be given is not named (`savedRoutes`).
    @MainActor
    static func saveWorkoutRoute(
        _ route: SavedRoute, workout: (id: UUID, date: Date), store: SavedRouteStore, sharing: HealthDataSharing,
        context: AssistantMemoryNamespace.DestructiveActionContext
    ) -> FactValue {
        let workoutDate = ISO8601DateFormatter().string(from: workout.date)
        if let existing = store.routes.first(where: { $0.encodedPolyline == route.encodedPolyline }) {
            return alreadySaved(existing, workoutDate: workoutDate, sharing: sharing)
        }
        if let problem = routeNameProblem(route.name) { return problem }
        let day = workout.date.formatted(date: .abbreviated, time: .omitted)
        let question = String(localized: "Save your workout from \(day) as the route “\(route.name)”?", bundle: LanguageManager.appBundle)
        if let unconfirmed = context.gate(
            action: "routes.library.save_workout", target: "\(workout.id.uuidString) \(route.name)", question: question
        ) { return unconfirmed }
        store.add(route)
        guard store.routes.contains(where: { $0.id == route.id }) else { return routeNotSaved }
        return .record(savedRouteRecord(route, workoutDate: workoutDate))
    }

    /// The answer for a workout whose route the library already holds as
    /// `existing`: its name and id, unless `sharing` may not be given it.
    private static func alreadySaved(_ existing: SavedRoute, workoutDate: String, sharing: HealthDataSharing) -> FactValue {
        guard !HealthDataShaping.savedRoutes([existing], sharing: sharing).isEmpty else {
            return .record([
                "status": .string("already_saved"), "changed": .boolean(false), "from_workout_date": .string(workoutDate),
                "name": .missing(reason: .notSharedWithProvider, detail: "this workout's route is already in the library, but that copy was, or may have been, \(withheldRouteDetail)")
            ])
        }
        return .record([
            "status": .string("already_saved"), "changed": .boolean(false), "id": .string(existing.id.uuidString),
            "name": .string(existing.name), "from_workout_date": .string(workoutDate)
        ])
    }

    /// A confirmed save the library refused (`SavedRouteStore.add`).
    private static let routeNotSaved = FactValue.missing(
        reason: .notRecorded,
        detail: "the route could not be saved: the saved-route library can't be read right now; nothing was changed"
    )

    private func requestedDate(_ args: [String: String]) -> String? {
        let dateArg = args["date"]?.trimmingCharacters(in: .whitespaces)
        return (dateArg?.isEmpty == false) ? dateArg : nil
    }

    private static func savedRouteRecord(_ saved: SavedRoute, workoutDate: String) -> [String: FactValue] {
        [
            "status": .string("saved"),
            "id": .string(saved.id.uuidString),
            "name": .string(saved.name),
            "sport": .string(saved.sport.rawValue),
            "distance_meters": .double(saved.totalDistanceMeters),
            "ascent_meters": .double(saved.totalAscentMeters),
            "climb_count": .integer(saved.climbCount),
            "from_workout_date": .string(workoutDate)
        ]
    }

    private var routesLibraryEngageEntry: FactEntry {
        .actionAsync(
            key: "routes.library.engage",
            description: Self.routesLibraryEngageDescription,
            parameters: [
                ActionParam("name", "The exact name of the saved route to engage (case-insensitive). Match against the names returned by routes.library.list. Example: 'Daily 1', 'Saturday loop', 'Morning hill'.")
            ],
            writes: .confirmed
        ) { args in await self.resolveRoutesLibraryEngage(args) }
    }

    @MainActor private func resolveRoutesLibraryEngage(_ args: [String: String]) async -> FactValue {
        guard let name = args["name"]?.trimmingCharacters(in: .whitespaces),
              !name.isEmpty
        else {
            return .missing(reason: .invalidParameter, detail: "name is required and must be non-empty — match against routes.library.list")
        }
        let matches = self.currentRoutes().filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard matches.count == 1 else {
            return ambiguousRoute(name: name, matches: matches.count)
        }
        // Need a current location fix to infer direction
        // and to engage the session.
        guard let userLoc = services.ambientLocationService.cachedLocation(maxAgeSec: 60) else {
            return .missing(reason: .notRecorded, detail: "couldn't find the user's location to start the route from — opening the app or starting a workout lets the phone find it")
        }
        return await engageSavedRoute(matches[0], from: userLoc)
    }

    @MainActor private func engageSavedRoute(
        _ saved: SavedRoute,
        from userLoc: CLLocation
    ) async -> FactValue {
        if let unusable = Self.unusableRoute(saved) { return unusable }
        let engaged = services.activeRouteSession.snapshot()
        let follow = String(localized: "Follow your saved route “\(saved.name)” from here?", bundle: LanguageManager.appBundle)
        let question = WorkoutLiveCoachingNamespace.replacing(engaged, services: services, then: follow)
        let target = WorkoutLiveCoachingNamespace.engagedTarget(saved.id.uuidString, replacing: engaged?.destinationLabel)
        let context = AssistantMemoryNamespace.DestructiveActionContext.live(services)
        if let ask = context.gate(action: "routes.library.engage", target: target, question: question) { return ask }
        guard let result = await buildSyntheticRoute(saved, from: userLoc) else {
            return .missing(
                reason: .notRecorded,
                detail: "still building '\(saved.name)' — OSM tile prefetch in progress. Ask again in a few seconds; the cache will be warm."
            )
        }
        engage(result, fromAppleHealth: saved.mayBeFromAppleHealth)
        return .record(engagedRouteRecord(result))
    }

    /// The builder returns nil both for a route with under two points and on
    /// the 3 s timeout; only the timeout is worth retrying, so a route that
    /// can never build is answered here.
    @MainActor private static func unusableRoute(_ saved: SavedRoute) -> FactValue? {
        guard saved.toRoute().trackpoints.count < 2 else { return nil }
        return .missing(
            reason: .notRecorded,
            detail: "saved route '\(saved.name)' has no usable GPS path and can't be followed; asking again won't help — the user can save it again from a GPS workout"
        )
    }

    /// `fromAppleHealth` when the saved route was, or may have been, read
    /// from Apple Health, so a provider not given it is not told its steps
    /// or its name.
    @MainActor private func engage(_ result: SavedRouteStepBuilder.BuildResult, fromAppleHealth: Bool) {
        // Already on the MainActor (awaitable resolver body).
        services.activeRouteSession.engageSyntheticRoute(
            steps: result.steps,
            totalDistance: result.totalDistanceMeters,
            totalDuration: result.totalDurationSeconds,
            destinationLabel: result.routeName,
            destinationCoord: result.destinationCoordinate,
            fromAppleHealth: fromAppleHealth
        )
    }

    private func ambiguousRoute(name: String, matches: Int) -> FactValue {
        guard matches > 1 else {
            if services.withholdsSavedRoute(named: name) { return Self.routeWithheld(name) }
            return .missing(reason: .notRecorded, detail: "no saved route named '\(name)' — call routes.library.list to see available names")
        }
        return .missing(
            reason: .invalidParameter,
            detail: "multiple saved routes share the name '\(name)' (\(matches) matches) — disambiguate by asking the user which one (e.g. by date or distance)"
        )
    }

    // The step build is async (OSM tile fetch). It must not
    // be a sync→async semaphore bridge invoked from
    // `runToolUseLoop` on @MainActor — that BLOCKS THE MAIN
    // THREAD, and iOS App Watchdog kills the app (and the
    // workout in progress) at ~10 s of unresponsive main.
    //
    // Capped at `AssistantTimeout.onDeviceRead`. If OSM tile
    // fetches can't complete in time we fall back gracefully:
    // the build keeps running so the tile cache fills,
    // then we ask the user to try again. Subsequent calls
    // hit the warm cache and complete instantly.
    //
    // The cap is a suspending timeout race, not a
    // semaphore bridge, and it keeps the timed-out build
    // running (`.keepRunning`), so it still warms the cache
    // as described above. Main suspends instead of parking.
    @MainActor private func buildSyntheticRoute(
        _ saved: SavedRoute,
        from userLoc: CLLocation
    ) async -> SavedRouteStepBuilder.BuildResult? {
        await FactResolveTimeout.withTimeout(.onDeviceRead, onDeadline: .keepRunning) {
            await SavedRouteStepBuilder.build(
                savedRoute: saved,
                currentLocation: userLoc.coordinate,
                roadGraph: services.roadGraphService
            )
        }
    }

    private func engagedRouteRecord(_ result: SavedRouteStepBuilder.BuildResult) -> [String: FactValue] {
        [
            "status": .string("engaged"),
            "name": .string(result.routeName),
            "direction": .string(result.direction.rawValue),
            "distance_meters": .double(result.totalDistanceMeters),
            "estimated_duration_seconds": .double(result.totalDurationSeconds),
            "step_count": .integer(result.steps.count),
            "has_unnamed_turns": .boolean(result.hasUnnamedTurns),
            "first_instruction": .string(result.steps.first?.instructions ?? "")
        ]
    }

    private static let routesLibraryEngageDescription = """
    [ACTION] Load one of the user's saved routes into navigation mode and follow IT (their exact recorded path), not whatever Apple's walking router would compute. Turn alerts (when `enableTurnByTurnAlerts` is on) and post-turn \
    split updates (when `enableTurnMarkerUpdates` is on) fire on each detected turn. Direction is auto-inferred from the user's current position — the engine picks whichever end of the saved polyline the user is closer to, then \
    routes them toward the other end. Returns the route name, distance, estimated duration, step count, direction (forward / reverse), and a `has_unnamed_turns` flag (true when some turns lack OSM road names, e.g. on unnamed \
    footpaths or in regions like Japan / Korea where most residential streets aren't named). Use when the user says 'load my Saturday loop' / 'engage Daily 1' / 'follow my morning route'. Calls routes.library.list first if the \
    user names a route you don't recognise. The first call engages nothing and returns status=confirmation_required with an ask_user question: ask it and end your reply; call \
    again with the same name only if their next message is a plain yes.
    """
}

// MARK: - app.now.* namespace
//
// "What time is it for the user?" — surprisingly often the AI guesses
// wrong about TZ when the question depends on it. Three small facts
// close that gap.
struct AppNowNamespace: FactNamespaceResolver {
    let namespace = "app"
    /// The moment these facts state as now, read on each resolve.
    let now: @Sendable () -> Date

    var entries: [FactEntry] {
        [
            appNowIsoEntry,
            appNowLocalDateEntry,
            appNowTimezoneEntry,
            appNowDayOfWeekEntry
        ]
    }

    private var appNowIsoEntry: FactEntry {
        .fixed(
            key: "app.now.iso",
            description: "Current wall-clock timestamp in ISO8601 (UTC). Use this to anchor relative-time math instead of guessing.",
            valueType: "Date"
        ) {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return .string(f.string(from: self.now()))
        }
    }

    private var appNowLocalDateEntry: FactEntry {
        .fixed(
            key: "app.now.local_date",
            description: "Today's date in the user's local timezone, yyyy-MM-dd. Use this when the user asks about 'today' / 'yesterday' / a relative day so date math respects their TZ.",
            valueType: "String"
        ) {
            .string(FactLocalDay.formatter().string(from: self.now()))
        }
    }

    private var appNowTimezoneEntry: FactEntry {
        .fixed(
            key: "app.now.timezone",
            description: "User's current timezone identifier (e.g. 'America/Chicago'). Pair with app.now.iso when you need to render a local time.",
            valueType: "String"
        ) {
            .string(TimeZone.current.identifier)
        }
    }

    private var appNowDayOfWeekEntry: FactEntry {
        .fixed(
            key: "app.now.day_of_week",
            description: "Today's day of week in the user's locale ('Monday', 'Tuesday', …).",
            valueType: "String"
        ) {
            let f = DateFormatter()
            f.dateFormat = "EEEE"
            f.locale = Locale.current
            return .string(f.string(from: self.now()))
        }
    }
}

// MARK: - app.devices.* namespace (Polar + foot-pod + rower + Zwift)
//
// Sensor-and-device state visible to the AI any time, regardless of
// whether a workout is active. Polar state comes from the canonical
// app's recording collector (`CollectorBox`, bound at launch); foot-pod / rower /
// broadcaster come from their existing singletons.
struct AppDevicesNamespace: FactNamespaceResolver {
    let namespace = "app"
    let services: FactServices

    private func polar() -> PolarManager? {
        services.collectorBox.collector?.polarManager
    }

    /// The Polar manager only while a strap is linked. What it holds after a
    /// drop describes no connected device: the device type survives a
    /// mid-stream drop and the recording-hours counter survives every one.
    private func connectedPolar() -> PolarManager? {
        guard let p = services.collectorBox.collector?.polarManager, p.linkState.connectionState == .connected else { return nil }
        return p
    }

    var entries: [FactEntry] {
        [
            appDevicesPolarConnectedEntry,
            appDevicesPolarBatteryPercentEntry,
            polarHoursSinceChargeEntry,
            appDevicesPolarSpecCapacityHoursEntry,
            appDevicesPolarDeviceTypeEntry,
            appDevicesPolarFirmwareEntry,
            appDevicesPolarKnownCountEntry,
            appDevicesFootPodConnectedEntry,
            appDevicesFootPodKnownCountEntry,
            appDevicesFootPodSnapshotEntry,
            appDevicesPm5ConnectedEntry,
            appDevicesPm5KnownCountEntry,
            appDevicesZwiftBroadcastAdvertisingEntry,
            zwiftSubscriberCountEntry
        ]
    }

    // ── Polar strap / Verity ──────────────────────────────────
    private var appDevicesPolarConnectedEntry: FactEntry {
        .fixed(
            key: "app.devices.polar.connected",
            description: "Whether a Polar device (H10 or Verity Sense) is currently connected over BLE.",
            valueType: "Bool"
        ) {
            guard let p = self.polar() else { return .boolean(false) }
            return .boolean(p.linkState.connectionState == .connected)
        }
    }

    private var appDevicesPolarBatteryPercentEntry: FactEntry {
        .fixed(
            key: "app.devices.polar.battery_percent",
            description: "Last battery level (0–100) the connected Polar reported. May be stale — Polar's BLE SDK reports opportunistically and the level moves in coarse steps. For time left, see app.devices.polar.spec_capacity_hours.",
            valueType: "Int"
        ) {
            guard let p = self.connectedPolar() else {
                return .missing(reason: .notRecorded, detail: "no Polar connected")
            }
            let lvl = p.linkState.batteryLevel
            return .from(lvl, detail: "battery never reported")
        }
    }

    private var polarHoursSinceChargeEntry: FactEntry {
        .fixed(
            key: "app.devices.polar.recording_hours_since_charge",
            description: "Hours the connected Polar has recorded since it last reported a CHANGED battery level — not since a full charge: the counter restarts at every new level (80 % to 79 % included). Time spent at the current battery_percent so far.",
            valueType: "Double"
        ) {
            guard let p = self.connectedPolar() else {
                return .missing(reason: .notRecorded, detail: "no Polar connected")
            }
            let h = p.battery.hoursRecordedSinceBatteryChanged
            return .double(h)
        }
    }

    private var appDevicesPolarSpecCapacityHoursEntry: FactEntry {
        .fixed(
            key: "app.devices.polar.spec_capacity_hours",
            description: """
            Manufacturer-published recording capacity of a full battery for the connected Polar (H10 ≈ 400 h, Verity Sense ≈ 30 h). \
            Estimate time left as spec_capacity_hours × battery_percent / 100 minus recording_hours_since_charge; never as spec_capacity_hours minus recording_hours_since_charge.
            """,
            valueType: "Double"
        ) {
            guard let p = self.connectedPolar(),
                  let t = p.linkState.connectedDeviceType
            else {
                return .missing(reason: .notRecorded, detail: "no Polar connected")
            }
            return .double(t.specRecordingHours)
        }
    }

    private var appDevicesPolarDeviceTypeEntry: FactEntry {
        .fixed(
            key: "app.devices.polar.device_type",
            description: "Connected Polar device type: 'Polar H10' (chest strap) or 'Polar Verity Sense' (optical armband).",
            valueType: "String"
        ) {
            guard let p = self.connectedPolar(), let t = p.linkState.connectedDeviceType else {
                return .missing(reason: .notRecorded, detail: "no Polar connected")
            }
            return .string(t.displayName)
        }
    }

    private var appDevicesPolarFirmwareEntry: FactEntry {
        .fixed(
            key: "app.devices.polar.firmware",
            description: "Firmware/software revision string of the connected Polar device.",
            valueType: "String"
        ) {
            guard let p = self.connectedPolar() else {
                return .missing(reason: .notRecorded, detail: "no Polar connected")
            }
            let fw = p.linkState.firmwareVersion
            return .from(fw, detail: "firmware not yet read")
        }
    }

    private var appDevicesPolarKnownCountEntry: FactEntry {
        .fixed(
            key: "app.devices.polar.known_count",
            description: "Number of Polar devices the user has paired (across H10 + Verity). The user's library; not all of them need be connected right now.",
            valueType: "Int"
        ) {
            guard let p = self.polar() else { return .integer(0) }
            return .integer(p.pairings.knownDevices.count)
        }
    }

    // ── Stryd / FTMS bike (FootPodManager wraps both) ─────────
    private var appDevicesFootPodConnectedEntry: FactEntry {
        .fixed(
            key: "app.devices.foot_pod.connected",
            description: "Whether a Stryd-style foot pod (or any FTMS-spec bike trainer) is currently connected over BLE. Source for running power and FTMS bike power.",
            valueType: "Bool"
        ) {
            .boolean(services.footPodManager.connectionState == .connected)
        }
    }

    private var appDevicesFootPodKnownCountEntry: FactEntry {
        .fixed(
            key: "app.devices.foot_pod.known_count",
            description: "Number of paired foot pods / FTMS devices in the user's library.",
            valueType: "Int"
        ) {
            .integer(services.footPodManager.knownDevices.count)
        }
    }

    private var appDevicesFootPodSnapshotEntry: FactEntry {
        .fixed(
            key: "app.devices.foot_pod.snapshot",
            description: """
            One-record summary of foot pod state — what the user means when they ask 'is my foot pod working'. Returns connection state, paired-device count, last status string, and the LIVE values currently streaming (instant power \
            watts, cadence steps/min, instant speed m/s) when available. Use this in preference to the per-field facts when the user asks an open question about foot pod / Stryd / FTMS sensor health.
            """,
            valueType: "Record"
        ) { self.resolveAppDevicesFootPodSnapshot() }
    }

    private func resolveAppDevicesFootPodSnapshot() -> FactValue {
        let m = services.footPodManager
        return .record([
            "connection_state": .string(String(describing: m.connectionState)),
            "is_connected": .boolean(m.connectionState == .connected),
            "known_device_count": .integer(m.knownDevices.count),
            "last_status_line": .string(m.lastStatusLine),
            "instant_power_watts": .from(m.instantaneousPowerWatts),
            "cadence_spm": .from(m.cadenceStepsPerMin),
            "instant_speed_ms": .from(m.instantaneousSpeedMS),
            "stride_length_m": .from(m.strideLengthMeters)
        ])
    }

    // ── Concept2 PM5 rower ────────────────────────────────────
    private var appDevicesPm5ConnectedEntry: FactEntry {
        .fixed(
            key: "app.devices.pm5.connected",
            description: "Whether a Concept2 PM5 rower is currently connected over BLE.",
            valueType: "Bool"
        ) {
            .boolean(services.concept2Manager.connectionState == .connected)
        }
    }

    private var appDevicesPm5KnownCountEntry: FactEntry {
        .fixed(
            key: "app.devices.pm5.known_count",
            description: "Number of paired Concept2 PM5 rowers in the user's library.",
            valueType: "Int"
        ) {
            .integer(services.concept2Manager.knownDevices.count)
        }
    }

    // ── Zwift / TrainerRoad / Rouvy broadcaster ───────────────
    private var appDevicesZwiftBroadcastAdvertisingEntry: FactEntry {
        .fixed(
            key: "app.devices.zwift_broadcast.advertising",
            description: "Whether Emuqu is currently advertising itself as a BLE Heart Rate + Cycling Power peripheral so Zwift / TrainerRoad / Rouvy can pair to it. Off by default; gated on the Settings → Broadcast as BLE sensor toggle.",
            valueType: "Bool"
        ) {
            .boolean(services.zwiftPeripheralBroadcaster.isAdvertising)
        }
    }

    private var zwiftSubscriberCountEntry: FactEntry {
        .fixed(
            key: "app.devices.zwift_broadcast.subscriber_count",
            description: "How many BLE centrals (Zwift / TrainerRoad / etc.) are currently subscribed to the Emuqu broadcast.",
            valueType: "Int"
        ) {
            .integer(services.zwiftPeripheralBroadcaster.subscriberCount)
        }
    }
}
