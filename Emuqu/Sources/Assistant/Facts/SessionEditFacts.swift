import Foundation

// Tags, notes and feelings on a recorded session, when the user asks the
// coach: "tag last night as alcohol", "note that I slept at my parents'",
// "I felt a 2 this morning, sore", "rate yesterday's run a 4". Each is the
// write the app's own screens make (`SessionArchive.update`), so the change
// is saved, the screens refresh and iCloud sync uploads it, as from the
// History, morning-results and workout-summary screens.
struct SessionEditNamespace: FactNamespaceResolver {
    let namespace = "session"
    let services: FactServices

    var entries: [FactEntry] {
        [sessionEditEntry]
    }

    private var sessionEditEntry: FactEntry {
        .action(
            key: "session.edit",
            description: """
            [ACTION] Edits a recorded session, ONLY when the user asks in this turn. `which`: 'night' (default; the overnight reading) or 'workout'; `date` YYYY-MM-DD, or 'latest' \
            (default). `do`: 'add_tag' / 'remove_tag' with `tag` (a tag name from get_tags 'list' or Settings; a new name is added to the user's custom tags), 'set_note' with \
            `note` (replaces the session's note: the first call asks the user and changes nothing; call again only after a plain yes), 'set_feeling' with `feeling` 1–5 and, for a \
            night rated 1 or 2, optional `feeling_tags` (comma-separated: infection, allergies, hangover, stomach, sore, tired, headache, stressed, down) or, for a workout, an \
            optional `note`. Returns what changed; say it in a few words.
            """,
            parameters: [
                ActionParam("do", "'add_tag', 'remove_tag', 'set_note' or 'set_feeling'"),
                ActionParam("which", "'night' (default) or 'workout'", required: false),
                ActionParam("date", "YYYY-MM-DD, or 'latest' (default)", required: false),
                ActionParam("tag", "For add_tag / remove_tag", required: false),
                ActionParam("note", "For set_note, or a workout feeling's note", required: false),
                ActionParam("feeling", "For set_feeling: 1 (awful) to 5 (great)", required: false),
                ActionParam("feeling_tags", "For a night's feeling of 1 or 2: comma-separated reasons", required: false)
            ]
        ) { args in MainActor.assumeIsolated { sessionEdit(args) } }
    }

    @MainActor
    private func sessionEdit(_ args: [String: String]) -> FactValue {
        let workout = args["which"]?.lowercased() == "workout"
        guard let session = sessionEditTarget(workout: workout, date: args["date"]) else {
            return .missing(reason: .notRecorded, detail: "no \(workout ? "workout" : "overnight reading") on \(args["date"] ?? "record")")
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
    /// or that day's latest workout.
    private func sessionEditTarget(workout: Bool, date: String?) -> HRVSession? {
        let archive = services.sessionArchive
        let day = date.flatMap { $0.lowercased() == "latest" ? nil : $0 }
        guard workout else { return day.map { OvernightArchive.anyByDate($0, archive: archive) } ?? OvernightArchive.latest(archive) }
        let formatter = FactLocalDay.formatter()
        let entries = archive.store.entries.filter { $0.sessionType == .workout }.sorted { $0.date > $1.date }
        let entry = day.map { iso in entries.first { formatter.string(from: $0.date) == iso } } ?? entries.first
        return entry.flatMap { archive.retrieveLightweightOrLog($0.sessionId) }
    }

    // MARK: - Tags

    @MainActor
    private func sessionEditRetag(_ session: HRVSession, adding: Bool, name raw: String?) -> FactValue {
        guard let name = raw?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
            return .missing(reason: .invalidParameter, detail: "`tag` is required")
        }
        let known = services.settingsManager.settings.allTags.first { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }
        guard adding || session.tags.contains(where: { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }) else {
            return .missing(reason: .notRecorded, detail: "that session has no '\(name)' tag")
        }
        let tag = known ?? sessionEditNewTag(name)
        let tags = adding
            ? (session.tags.contains { $0.id == tag.id } ? session.tags : session.tags + [tag])
            : session.tags.filter { $0.displayName.caseInsensitiveCompare(name) != .orderedSame }
        return sessionEditWrite(session, "tags \(adding ? "added" : "removed"): \(tag.displayName)") { $0.tags = tags }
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
        let note = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let existing = session.notes, !existing.isEmpty, existing != note,
           let ask = AssistantMemoryNamespace.DestructiveActionContext.live(services).gate(
               action: "session.edit.set_note", target: "\(session.id.uuidString) \(note)",
               question: String(localized: "Replace this note: “\(existing)”?", bundle: LanguageManager.appBundle)
           ) {
            return ask
        }
        return sessionEditWrite(session, note.isEmpty ? "note cleared" : "note saved") { $0.notes = note.isEmpty ? nil : note }
    }

    @MainActor
    private func sessionEditMorningFeeling(_ session: HRVSession, _ args: [String: String]) -> FactValue {
        guard let value = args["feeling"].flatMap(Int.init), (1 ... 5).contains(value) else {
            return .missing(reason: .invalidParameter, detail: "`feeling` must be 1 to 5")
        }
        let tags = value <= 2 ? (args["feeling_tags"] ?? "").split(separator: ",").compactMap { MorningFeelingTag(rawValue: $0.trimmingCharacters(in: .whitespaces).lowercased()) } : []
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
        let note = args["note"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return sessionEditWrite(session, "workout feeling set to \(value)") { stored in
            stored.workoutMetadata?.workoutFeeling = value
            stored.workoutMetadata?.workoutFeelingNote = note?.isEmpty == false ? note : nil
        }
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
