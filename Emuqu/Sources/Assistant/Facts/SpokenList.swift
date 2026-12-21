import Foundation

/// One of the user's lists: an open note in `AssistantArtifactStore` with a
/// name and lines. The models save lists there too, written their own way
/// (bullets, numbers, "Groceries: milk, eggs"), so each of those reads as the
/// same list; a change saves it as a name and bullets. A note that says more
/// than that (ticked boxes, headings) is left to the models.
struct SpokenList {
    let id: UUID
    let listTitle: String
    let listedLines: [String]

    init?(_ note: AssistantArtifactStore.Artifact) {
        let lines = note.body.replacingOccurrences(of: "**", with: "").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard note.kind == .note, let first = lines.first, Self.withoutListBullet(first) == first else { return nil }
        let parts = first.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let name = (parts.first ?? "").replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression)
        let inline = parts.count > 1 ? parts[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } : []
        let rest = lines.dropFirst()
        guard !rest.contains(where: { $0.hasSuffix(":") || $0.range(of: #"\[[ xX]?\]"#, options: .regularExpression) != nil }) else { return nil }
        let bulleted = !rest.isEmpty && rest.allSatisfy { Self.withoutListBullet($0) != $0 }
        guard !name.isEmpty, Self.isNamedAsList(name) || (bulleted && inline.isEmpty) else { return nil }
        (id, listTitle, listedLines) = (note.id, name, inline + rest.map(Self.withoutListBullet))
    }

    private static func withoutListBullet(_ line: String) -> String {
        line.replacingOccurrences(of: #"^(?:[-•*]\s*|\d+[.)]\s+)"#, with: "", options: .regularExpression)
    }

    /// A list with nothing on it has only its name to go by.
    private static func isNamedAsList(_ name: String) -> Bool {
        isEverydayName(name) || (listNameKey(name) != name.lowercased() && name.split(separator: " ").count <= 4)
    }

    static func listNoteText(title: String, entries: [String]) -> String {
        ([title] + entries.map { "- " + $0 }).joined(separator: "\n")
    }

    // MARK: Names

    /// `name` as lists are matched by: "grocery", "groceries" and "shopping"
    /// are one list, and "list" is not part of a name.
    static func listNameKey(_ name: String) -> String {
        let plain = name.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: #"\s*\(.*\)$|\s*\blist(?:\s*\(.*\))?$"#, with: "", options: .regularExpression)
        switch plain {
        case "grocery", "groceries", "shopping", "food", "food shopping", "grocery shopping": return "grocery"
        case "todo", "to do", "to dos": return "to do"
        default: return plain
        }
    }

    /// Lists anyone may have, so adding to one starts it. "" is plain "my list".
    static func isEverydayName(_ name: String) -> Bool { ["", "grocery", "to do", "packing"].contains(listNameKey(name)) }

    /// Names that mean something in the app, not a list of the user's.
    static func isAppWord(_ name: String) -> Bool {
        let words = Set(name.lowercased().split(separator: " ").map(String.init))
        return !words.isDisjoint(with: [
            "workout", "workouts", "route", "routes", "run", "runs", "contact", "contacts", "email", "mailing", "session", "sessions", "training", "tag", "tags",
            "alert", "alerts", "exercise", "play", "music", "song", "device", "devices", "detailed", "short", "quick", "long"
        ])
    }

    /// The name a new list gets.
    static func newListTitle(_ name: String?) -> String {
        switch listNameKey(name ?? "") {
        case "": return String(localized: "My list", bundle: LanguageManager.appBundle)
        case "grocery": return String(localized: "Groceries", bundle: LanguageManager.appBundle)
        default: return (name ?? "").prefix(1).uppercased() + (name ?? "").dropFirst()
        }
    }

    func isListNamed(_ name: String) -> Bool { Self.listNameKey(listTitle) == Self.listNameKey(name) || listTitle == Self.newListTitle(name) }

    private static func andParts(_ line: String) -> [String] {
        line.replacingOccurrences(of: #"(?i)\s+and\s+"#, with: "\n", options: .regularExpression).components(separatedBy: "\n")
    }

    private static func isSame(_ one: String, _ other: String) -> Bool { one.caseInsensitiveCompare(other) == .orderedSame }

    /// The lines left without `item`, and what went: the line it names, its
    /// half of "milk and eggs", or the one line that holds its words. Nil when
    /// nothing, or more than one line, fits.
    static func taking(_ item: String, off lines: [String]) -> (left: [String], gone: String)? {
        if let line = lines.firstIndex(where: { isSame($0, item) }) { return (lines.enumerated().filter { $0.offset != line }.map(\.element), lines[line]) }
        guard andParts(item).count == 1 else { return takingEach(of: andParts(item), off: lines) }
        return takingOne(item, off: lines)
    }

    /// Every line that goes is named, so the app's question is the whole change.
    private static func takingEach(of items: [String], off lines: [String]) -> (left: [String], gone: String)? {
        var (left, gone) = (lines, [String]())
        for item in items {
            guard let taken = taking(item, off: left) else { return nil }
            left = taken.left
            gone.append(taken.gone)
        }
        return (left, gone.joined(separator: " and "))
    }

    private static func takingOne(_ item: String, off lines: [String]) -> (left: [String], gone: String)? {
        let halves = lines.indices.filter { line in andParts(lines[line]).contains { isSame($0, item) } }
        let holding = lines.indices.filter { lines[$0].range(of: #"\b"# + NSRegularExpression.escapedPattern(for: item) + #"\b"#, options: [.regularExpression, .caseInsensitive]) != nil }
        guard holding.count == 1, let line = holding.first else { return nil }
        var left = lines
        if halves != holding { return andParts(lines[line]).count == 1 ? (lines.filter { $0 != lines[line] }, lines[line]) : nil }
        left[line] = andParts(lines[line]).filter { !isSame($0, item) }.joined(separator: " and ")
        return (left, item)
    }

    /// Whether any line holds the words of `item`, singular or plural.
    func mentions(_ item: String) -> Bool {
        let stem = item.replacingOccurrences(of: #"(?i)(?:ies|es|s|y)$"#, with: "", options: .regularExpression)
        return listedLines.contains { $0.localizedCaseInsensitiveContains(stem) }
    }
}

/// Carries out a list request, each change only after the user's yes.
@MainActor
struct SpokenListEditor {
    let store: AssistantArtifactStore
    let context: AssistantMemoryNamespace.DestructiveActionContext

    private var spokenLists: [SpokenList] { store.list(kind: .note).compactMap(SpokenList.init) }

    private enum SpokenListChoice { case onlyList(SpokenList), noSuchList, severalLists }

    /// "The list" with no name may be one just written in the chat, which
    /// only the model can see.
    private func chooseSpokenList(_ name: String?) -> SpokenListChoice {
        guard name != nil || !hasListInChat else { return .noSuchList }
        let candidates = name.map { name in spokenLists.filter { $0.isListNamed(name) } } ?? spokenLists
        guard let first = candidates.first else { return .noSuchList }
        return candidates.count == 1 || name != nil ? .onlyList(first) : .severalLists
    }

    /// Nothing the user has said or saved can be that list: no note names it,
    /// and Flo has not written one out in this chat. Otherwise the model,
    /// which can see both, answers.
    private func hasNoTrace(of name: String?) -> Bool {
        let word = name.map { SpokenList.listNameKey($0) == "grocery" ? "grocer" : SpokenList.listNameKey($0) } ?? "list"
        return !store.list().contains { $0.body.localizedCaseInsensitiveContains(word) } && !hasListInChat
    }

    /// Whether a model has written a list out in this chat.
    private var hasListInChat: Bool {
        let writtenOut = #"(?i)\n\s*(?:[-•*]|\d+[.)])\s|\blist\b[^.\n]*:"#
        return context.turns.contains { $0.providerID != nil && $0.role == .assistant && $0.text.range(of: writtenOut, options: .regularExpression) != nil }
    }

    private func noSuchList(_ name: String?) -> SpokenRequestOutcome? {
        hasNoTrace(of: name) ? .spokenAnswer(String(localized: "You don't have that list yet.", bundle: LanguageManager.appBundle)) : nil
    }

    private var askWhichList: SpokenRequestOutcome {
        let names = Self.spokenJoined(spokenLists.map(\.listTitle))
        return .spokenAnswer(String(localized: "You have more than one list: \(names). Say which one.", bundle: LanguageManager.appBundle))
    }

    private static func spokenJoined(_ items: [String]) -> String { items.formatted(.list(type: .and).locale(LanguageManager.appLocale)) }

    func spokenRead(_ name: String?) -> SpokenRequestOutcome? {
        switch chooseSpokenList(name) {
        case .severalLists: return askWhichList
        case .noSuchList: return noSuchList(name)
        case let .onlyList(list):
            guard !list.listedLines.isEmpty else { return .spokenAnswer(String(localized: "Your list “\(list.listTitle)” is empty.", bundle: LanguageManager.appBundle)) }
            return .spokenAnswer("\(list.listTitle): \(Self.spokenJoined(list.listedLines)).")
        }
    }

    func spokenAdd(_ items: [String], to name: String?, mayStart: Bool) -> SpokenRequestOutcome? {
        switch chooseSpokenList(name) {
        case .severalLists: return askWhichList
        case .noSuchList: return mayStart && hasNoTrace(of: name) ? spokenStart(SpokenList.newListTitle(name), with: items) : nil
        case let .onlyList(list):
            guard !items.isEmpty else { return spokenRead(name) }
            let question = String(localized: "Add “\(Self.spokenJoined(items))” to your list “\(list.listTitle)”?", bundle: LanguageManager.appBundle)
            return spokenReplace(list, with: list.listedLines + items, question: question)
        }
    }

    private func spokenStart(_ title: String, with items: [String]) -> SpokenRequestOutcome? {
        let question = items.isEmpty
            ? String(localized: "Start a new list, “\(title)”?", bundle: LanguageManager.appBundle)
            : String(localized: "Start a new list, “\(title)”, with “\(Self.spokenJoined(items))”?", bundle: LanguageManager.appBundle)
        let body = SpokenList.listNoteText(title: title, entries: items)
        guard context.gate(action: "assistant.lists.start", target: body, question: question) == nil else { return .awaitingSpokenYes }
        store.add(kind: .note, body: body, sensitivity: nil)
        return listSaveOutcome
    }

    func spokenRemove(_ items: [String], from name: String?) -> SpokenRequestOutcome? {
        switch chooseSpokenList(name) {
        case .severalLists: return askWhichList
        case .noSuchList: return noSuchList(name)
        case let .onlyList(list):
            if let absent = items.first(where: { !list.mentions($0) && SpokenList.taking($0, off: list.listedLines) == nil }) {
                return .spokenAnswer(String(localized: "“\(absent)” isn't on your list “\(list.listTitle)”.", bundle: LanguageManager.appBundle))
            }
            return spokenTake(items, off: list)
        }
    }

    private func spokenTake(_ items: [String], off list: SpokenList) -> SpokenRequestOutcome? {
        var (left, gone) = (list.listedLines, [String]())
        for item in items {
            guard let taken = SpokenList.taking(item, off: left) else { return nil }
            left = taken.left
            gone.append(taken.gone)
        }
        let question = String(localized: "Take “\(Self.spokenJoined(gone))” off your list “\(list.listTitle)”?", bundle: LanguageManager.appBundle)
        return spokenReplace(list, with: left, question: question)
    }

    /// The yes is bound to the list and everything it would then hold.
    private func spokenReplace(_ list: SpokenList, with entries: [String], question: String) -> SpokenRequestOutcome? {
        let body = SpokenList.listNoteText(title: list.listTitle, entries: entries)
        guard AssistantMemoryNamespace.artifactBodyProblem(body) == nil else { return nil }
        guard context.gate(action: "assistant.lists.change", target: list.id.uuidString + "\n" + body, question: question) == nil else { return .awaitingSpokenYes }
        guard store.updateBody(id: list.id, body: body, sensitivity: nil) != nil else { return nil }
        return listSaveOutcome
    }

    private var listSaveOutcome: SpokenRequestOutcome {
        guard store.lastSave != .saved else { return .spokenChangeMade }
        return .spokenAnswer(String(localized: "That isn't saved yet. Unlock your phone and keep Emuqu open.", bundle: LanguageManager.appBundle))
    }
}

/// What came of a `SpokenRequest`.
enum SpokenRequestOutcome: Equatable {
    /// The app's question is waiting for the user's yes.
    case awaitingSpokenYes
    /// The user said yes and the change is made.
    case spokenChangeMade
    /// Nothing to ask; this is the answer.
    case spokenAnswer(String)
}
