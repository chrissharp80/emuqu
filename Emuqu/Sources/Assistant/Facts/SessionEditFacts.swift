import Foundation

// Tags, notes and feelings on a recorded session, when the user asks the
// coach: "tag last night as alcohol", "note that I slept at my parents'",
// "I felt a 2 this morning, sore", "rate yesterday's run a 4". Each is the
// write the app's own screens make (`SessionArchive.update`), so the change
// is saved, the screens refresh and iCloud sync uploads it, as from the
// History, morning-results and workout-summary screens. Every edit asks the
// user first (`DestructiveActionContext.gate`), with the session's date and
// the value in the app's question: the model can be steered by what it read
// into tagging, rating or annotating a night the user never mentioned.
struct SessionEditNamespace: FactNamespaceResolver {
    let namespace = "session"
    let services: FactServices

    var entries: [FactEntry] {
        [sessionEditEntry]
    }

    static let sessionEditDescription = """
    [ACTION] Edits a recorded session, ONLY when the user asks in this turn. `which`: 'night' (default; the overnight reading) or 'workout'; `date` YYYY-MM-DD, or 'latest' \
    (default). `do`: 'add_tag' / 'remove_tag' with `tag` (a tag name from get_tags 'list' or Settings; a new name is added to the user's custom tags), 'set_note' with \
    `note` (replaces the session's note), 'set_feeling' with `feeling` 1–5 and, for a night rated 1 or 2, optional `feeling_tags` (comma-separated: infection, allergies, \
    hangover, stomach, sore, tired, headache, stressed, down) or, for a workout, an optional `note`. Every edit changes nothing on the first call and returns \
    status=confirmation_required with an ask_user question: ask it and end your reply; call again with the same arguments only if their next message is a plain yes. \
    Returns what changed; say it in a few words.
    """

    private var sessionEditEntry: FactEntry {
        .action(
            key: "session.edit",
            description: Self.sessionEditDescription,
            parameters: [
                ActionParam("do", "'add_tag', 'remove_tag', 'set_note' or 'set_feeling'"),
                ActionParam("which", "'night' (default) or 'workout'", required: false),
                ActionParam("date", "YYYY-MM-DD, or 'latest' (default)", required: false),
                ActionParam("tag", "For add_tag / remove_tag", required: false),
                ActionParam("note", "For set_note, or a workout feeling's note", required: false),
                ActionParam("feeling", "For set_feeling: 1 (awful) to 5 (great)", required: false),
                ActionParam("feeling_tags", "For a night's feeling of 1 or 2: comma-separated reasons", required: false)
            ],
            writes: .confirmed
        ) { args in sessionEdit(args) }
    }

    @MainActor
    private func sessionEdit(_ args: [String: String]) -> FactValue {
        let workout = args["which"]?.lowercased() == "workout"
        let session: HRVSession
        switch sessionEditTarget(workout: workout, date: args["date"]) {
        case let .picked(picked): session = picked
        case let .notPicked(reply): return reply
        }
        switch args["do"]?.lowercased() {
        case "add_tag": return sessionEditRetag(session, adding: true, name: args["tag"])
        case "remove_tag": return sessionEditRetag(session, adding: false, name: args["tag"])
        case "set_note": return sessionEditNote(session, args["note"])
        case "set_feeling": return workout ? sessionEditWorkoutFeeling(session, args) : sessionEditMorningFeeling(session, args)
        default: return .missing(reason: .invalidParameter, detail: "`do` must be add_tag, remove_tag, set_note or set_feeling")
        }
    }

    /// The session asked about: the latest or that day's overnight reading,
    /// or the workout `date` selects as every workout lookup does
    /// (`WorkoutSelector`: that day's latest, or the sport and position it
    /// names), the latest workout when it names no day.
    private func sessionEditTarget(workout: Bool, date: String?) -> WorkoutPick {
        let archive = services.sessionArchive
        let day = date.flatMap { $0.lowercased() == "latest" ? nil : $0 }
        guard workout else {
            let night: HRVSession? = day.map { OvernightArchive.anyByDate($0, archive: archive) } ?? OvernightArchive.latest(archive)
            return night.map { WorkoutPick.picked($0) } ?? .notPicked(.missing(reason: .notRecorded, detail: "no overnight reading on \(day ?? "record")"))
        }
        let workouts = WorkoutNamespace(services: services, archive: archive)
        if let day { return workouts.pickWorkout(day) }
        guard let latest = workouts.workoutEntries().first else { return .notPicked(.missing(reason: .notRecorded, detail: "no workout on record")) }
        return workouts.pickWorkout(latest.sessionId.uuidString)
    }

    // MARK: - Tags

    @MainActor
    private func sessionEditRetag(_ session: HRVSession, adding: Bool, name raw: String?) -> FactValue {
        let name = FactTextArgument.singleLine(raw)
        guard !name.isEmpty else {
            return .missing(reason: .invalidParameter, detail: "`tag` is required")
        }
        if let tooLong = Self.tooLong("tag", name, limit: Self.maxTagLength) { return tooLong }
        let known = services.settingsManager.settings.allTags.first { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }
        guard adding || session.tags.contains(where: { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }) else {
            return .missing(reason: .notRecorded, detail: "that session has no '\(name)' tag")
        }
        if adding, let known, session.tags.contains(where: { $0.id == known.id }) {
            return ConfirmationAudit.unchanged("that session already has the '\(known.displayName)' tag")
        }
        if let ask = retagGate(session, adding: adding, name: name) { return ask }
        let tag = known ?? sessionEditNewTag(name)
        let tags = adding
            ? session.tags + [tag]
            : session.tags.filter { $0.displayName.caseInsensitiveCompare(name) != .orderedSame }
        return sessionEditWrite(session, "tags \(adding ? "added" : "removed"): \(tag.displayName)") { $0.tags = tags }
    }

    /// Nil once the user has confirmed adding or removing the tag `name`.
    @MainActor
    private func retagGate(_ session: HRVSession, adding: Bool, name: String) -> FactValue? {
        let day = Self.sessionDay(session)
        let question = adding
            ? String(localized: "Add the tag “\(name)” to your reading from \(day)?", bundle: LanguageManager.appBundle)
            : String(localized: "Remove the tag “\(name)” from your reading from \(day)?", bundle: LanguageManager.appBundle)
        let action = adding ? "session.edit.add_tag" : "session.edit.remove_tag"
        return confirmations.gate(action: action, target: "\(session.id.uuidString) \(name.lowercased())", question: question)
    }

    /// A tag the user named that is not in their catalogue yet, saved there
    /// as the tags screen saves one.
    @MainActor
    private func sessionEditNewTag(_ name: String) -> ReadingTag {
        let tag = ReadingTag(name: name, colorHex: "#5E9CEB")
        services.settingsManager.addCustomTag(tag)
        return tag
    }

    // MARK: - Notes and feelings

    @MainActor
    private func sessionEditNote(_ session: HRVSession, _ raw: String?) -> FactValue {
        let note = FactTextArgument.multiLine(raw)
        if let tooLong = Self.tooLong("note", note, limit: Self.maxNoteLength) { return tooLong }
        let existing = session.notes ?? ""
        guard note != existing else { return ConfirmationAudit.unchanged("that session already has this note") }
        let question = Self.noteQuestion(note, replacing: existing, day: Self.sessionDay(session))
        if let ask = confirmations.gate(action: "session.edit.set_note", target: "\(session.id.uuidString) \(note)", question: question) { return ask }
        return sessionEditWrite(session, note.isEmpty ? "note cleared" : "note saved") { $0.notes = note.isEmpty ? nil : note }
    }

    @MainActor
    private func sessionEditMorningFeeling(_ session: HRVSession, _ args: [String: String]) -> FactValue {
        guard let value = args["feeling"].flatMap(Int.init), (1 ... 5).contains(value) else {
            return .missing(reason: .invalidParameter, detail: "`feeling` must be 1 to 5")
        }
        let tags = value <= 2 ? (args["feeling_tags"] ?? "").split(separator: ",").compactMap { MorningFeelingTag(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) } : []
        let target = "\(session.id.uuidString) \(value) \(tags.map(\.rawValue).joined(separator: ","))"
        let question = Self.morningFeelingQuestion(value, tags: tags, replacing: session.morningFeelingTags ?? [], day: Self.sessionDay(session))
        if let ask = confirmations.gate(action: "session.edit.set_feeling", target: target, question: question) { return ask }
        return sessionEditWrite(session, "morning feeling set to \(value)") { stored in
            stored.morningFeeling = value
            stored.morningFeelingTags = tags.isEmpty ? nil : tags
        }
    }

    @MainActor
    private func sessionEditWorkoutFeeling(_ session: HRVSession, _ args: [String: String]) -> FactValue {
        guard let value = args["feeling"].flatMap(Int.init), (1 ... 5).contains(value) else {
            return .missing(reason: .invalidParameter, detail: "`feeling` must be 1 to 5")
        }
        guard session.workoutMetadata != nil else { return .missing(reason: .notRecorded, detail: "that workout has no summary to rate") }
        // A rating without a note keeps the note the workout holds.
        let note = args["note"].map { FactTextArgument.multiLine($0) }
        if let note, let tooLong = Self.tooLong("note", note, limit: Self.maxNoteLength) { return tooLong }
        let existing = session.workoutMetadata?.workoutFeelingNote ?? ""
        let question = Self.workoutFeelingQuestion(value, note: note, replacing: existing, day: Self.sessionDay(session))
        let target = "\(session.id.uuidString) \(value) \(note ?? "")"
        if let ask = confirmations.gate(action: "session.edit.set_feeling", target: target, question: question) { return ask }
        return sessionEditWrite(session, "workout feeling set to \(value)") { stored in
            stored.workoutMetadata?.workoutFeeling = value
            if let note { stored.workoutMetadata?.workoutFeelingNote = note.isEmpty ? nil : note }
        }
    }

    /// The app's question for a workout rating, naming every field stored:
    /// the rating, and the note when one is given, with the `existing` note
    /// it replaces or removes. With no note, or the note the workout already
    /// holds, the workout's note stays as it is.
    static func workoutFeelingQuestion(_ value: Int, note: String?, replacing existing: String, day: String) -> String {
        guard let note, note != existing else {
            return String(localized: "Rate your workout from \(day) \(value) out of 5?", bundle: LanguageManager.appBundle)
        }
        guard !existing.isEmpty else {
            return String(localized: "Rate your workout from \(day) \(value) out of 5, with the note “\(note)”?", bundle: LanguageManager.appBundle)
        }
        guard !note.isEmpty else {
            return String(localized: "Rate your workout from \(day) \(value) out of 5 and remove its note “\(existing)”?", bundle: LanguageManager.appBundle)
        }
        return String(
            localized: "Rate your workout from \(day) \(value) out of 5, replacing the note “\(existing)” with “\(note)”?", bundle: LanguageManager.appBundle
        )
    }

    /// The app's question for a morning rating, naming every field stored:
    /// the rating, the tags it saves, or the tags it removes from the night.
    static func morningFeelingQuestion(_ value: Int, tags: [MorningFeelingTag], replacing existing: [MorningFeelingTag], day: String) -> String {
        if !tags.isEmpty {
            let names = tags.map(\.localizedLabel).formatted(.list(type: .and))
            return String(localized: "Rate your reading from \(day) \(value) out of 5, tagged \(names)?", bundle: LanguageManager.appBundle)
        }
        if !existing.isEmpty {
            let names = existing.map(\.localizedLabel).formatted(.list(type: .and))
            return String(localized: "Rate your reading from \(day) \(value) out of 5 and remove its tags (\(names))?", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Rate your reading from \(day) \(value) out of 5?", bundle: LanguageManager.appBundle)
    }

    /// The app's question for a note, naming the reading's day and the text
    /// that will be kept: a new note, the note replacing an existing one, or
    /// the note removed.
    static func noteQuestion(_ note: String, replacing existing: String, day: String) -> String {
        if existing.isEmpty {
            return String(localized: "Save the note “\(note)” on your reading from \(day)?", bundle: LanguageManager.appBundle)
        }
        if note.isEmpty {
            return String(localized: "Remove the note “\(existing)” from your reading from \(day)?", bundle: LanguageManager.appBundle)
        }
        return String(localized: "Replace the note “\(existing)” on your reading from \(day) with “\(note)”?", bundle: LanguageManager.appBundle)
    }

    /// A tag is a short label, as a saved route's name is.
    static let maxTagLength = RoutesLibraryNamespace.maxRouteNameLength
    /// The longest note kept, as long as an assistant artifact's text.
    static let maxNoteLength = AssistantMemoryNamespace.maxArtifactBodyLength

    /// The refusal for a `field` longer than `limit` characters, else nil.
    static func tooLong(_ field: String, _ value: String, limit: Int) -> FactValue? {
        guard value.count > limit else { return nil }
        return .missing(reason: .invalidParameter, detail: "\(field) is \(value.count) characters; keep it to \(limit) or fewer and call again")
    }

    private var confirmations: AssistantMemoryNamespace.DestructiveActionContext { .live(services) }

    /// The session's day as the app's question names it, in the app's language.
    static func sessionDay(_ session: HRVSession) -> String {
        session.startDate.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(LanguageManager.appLocale))
    }

    /// The archive write the app's screens make; it posts the change and
    /// requests the iCloud upload.
    private func sessionEditWrite(_ session: HRVSession, _ done: String, _ change: (inout HRVSession) -> Void) -> FactValue {
        let archive = services.sessionArchive
        do {
            try archive.update(archive.archivedId(of: session.id), change)
        } catch {
            return .missing(reason: .internalError, detail: "the change could not be saved: \(error.localizedDescription)")
        }
        return .record(["done": .string(done), "session_date": .date(session.startDate), "session_type": .string(session.sessionType.rawValue)])
    }
}
