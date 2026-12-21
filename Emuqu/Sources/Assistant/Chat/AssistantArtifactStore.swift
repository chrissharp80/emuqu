import Foundation
import UIKit

/// Two-tier memory, long-term layer.
/// Holds **persistent conversational artifacts** that
/// must outlive the chat session and survive context-window pruning:
///
///   • Bug list — open + resolved
///   • Feature requests — open + planned + shipped
///   • Decisions — "we decided X because Y on date Z"
///   • Notes — anything else worth keeping (preferences, philosophy
///     conversations, methodology choices)
///
/// **Why:** the chat transcript gets pruned when the
/// conversation grows past the model's token budget. The auto-summary
/// (`AssistantViewModel.priorSummaries`) preserves the *gist* of dropped
/// turns, but specific structured items — bug list bullets, decision
/// records, feature backlogs — get blurred to one-line "we discussed
/// some bugs" summaries by the LLM. This store sidesteps that by
/// holding artifacts as discrete, addressable items.
///
/// **Two-tier mental model.** Short-term = `AssistantViewModel.turns`
/// (current session only). Long-term = `UserFactsStore` (user-asserted
/// facts about themselves, e.g. "prepping for marathon") + this store
/// (running record of what we've actually been working on together).
/// The AI accesses both via fact tools (`assistant.memory.*` for facts,
/// `assistant.artifacts.*` for this).
///
/// **Storage:** sealed JSON file in the App Group container (Documents when
/// the group is unavailable), written through `AssistantStoreFile`. Like all
/// app data it is removed when the app is deleted. A file that cannot be read
/// (the phone has not been unlocked yet) holds saves and is read again before
/// the next change and on unlock; one that does not open or decode is set
/// aside (`AssistantStoreFile.setAside`) before the next save; a failed write
/// is retried on unlock.
@Observable
@MainActor
final class AssistantArtifactStore {
    static let shared = AssistantArtifactStore()

    enum Kind: String, Codable, CaseIterable, Identifiable {
        case bug
        case feature
        case decision
        case note

        var id: String { rawValue }
    }

    enum Status: String, Codable, CaseIterable {
        case open
        case resolved
        case shipped     // for features
        case archived    // user dismissed without resolving
    }

    struct Artifact: Codable, Identifiable, Equatable {
        let id: UUID
        let kind: Kind
        var status: Status
        var body: String
        let createdAt: Date
        var updatedAt: Date
        /// The strictest mark of the turns the model wrote the body on
        /// (`ChatTurn.sensitivity`): a body written with Apple Health data in
        /// front of the model is read back only to a provider allowed that
        /// data (`AssistantMemoryNamespace`). Nil for what the user said or
        /// typed. `.appleHealth` for an artifact saved before artifacts were
        /// marked (`init(from:)`).
        var sensitivity: TurnSensitivity?

        init(
            id: UUID = UUID(),
            kind: Kind,
            status: Status = .open,
            body: String,
            createdAt: Date = Date(),
            updatedAt: Date? = nil,
            sensitivity: TurnSensitivity? = nil
        ) {
            self.id = id
            self.kind = kind
            self.status = status
            self.body = body
            self.createdAt = createdAt
            self.updatedAt = updatedAt ?? createdAt
            self.sensitivity = sensitivity
        }

        /// Decoded by hand so an artifact saved before artifacts were marked
        /// (no `sensitivityRecorded` key) reads as `.appleHealth`: its body
        /// may be text the model wrote with Apple Health data in front of
        /// it, and the user confirming the wording does not make it the
        /// user's own data.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            kind = try container.decode(Kind.self, forKey: .kind)
            status = try container.decode(Status.self, forKey: .status)
            body = try container.decode(String.self, forKey: .body)
            createdAt = try container.decode(Date.self, forKey: .createdAt)
            updatedAt = try container.decode(Date.self, forKey: .updatedAt)
            let recorded = try container.decodeIfPresent(Bool.self, forKey: .sensitivityRecorded) == true
            sensitivity = recorded
                ? try container.decodeIfPresent(TurnSensitivity.self, forKey: .sensitivity)
                : Self.unrecordedMark
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(kind, forKey: .kind)
            try container.encode(status, forKey: .status)
            try container.encode(body, forKey: .body)
            try container.encode(createdAt, forKey: .createdAt)
            try container.encode(updatedAt, forKey: .updatedAt)
            try container.encodeIfPresent(sensitivity, forKey: .sensitivity)
            try container.encode(true, forKey: .sensitivityRecorded)
        }

        /// The mark of an artifact saved before artifacts were marked (`init(from:)`).
        static let unrecordedMark: TurnSensitivity = .appleHealth

        private enum CodingKeys: String, CodingKey {
            case id, kind, status, body, createdAt, updatedAt, sensitivity
            /// Written on every artifact this build saves, so one without it
            /// is known to predate the mark.
            case sensitivityRecorded
        }
    }

    private(set) var artifacts: [Artifact] = []

    /// Delete All My Data swept the file; this waits for any write already
    /// queued, erases the file and its set-aside copies again in case that
    /// write landed after the sweep, and drops the in-memory copy so nothing
    /// reads it afterwards and the next save cannot write it back. The read
    /// and write flags reset too: there is no file left to protect or retry,
    /// and a stale flag would hold every later save. True when nothing is
    /// left on disk.
    @discardableResult
    func forgetAfterPurge() -> Bool {
        let url = fileURL
        let erased = queue.sync { AssistantStoreFile.erase(url, caller: "AssistantArtifactStore") }
        artifacts = []
        diskState = .readable
        writePending = false
        return erased
    }

    private let fileURL: URL

    /// What the last read of the file found. Saves are held unless it is
    /// `.readable`, so the user's artifacts on disk are never replaced by the
    /// partial in-memory list.
    private enum DiskState { case readable, unreadable, undecodable }
    private var diskState = DiskState.readable
    /// A save was held or failed and has not been written yet.
    private var writePending = false

    /// What the latest change's save did. `.saved` only once the file is
    /// written: a held save (`.heldUntilUnlock`, the file is still sealed
    /// by the lock screen) is in memory only until the phone is unlocked, and
    /// a failed one until the next change or unlock retries it, so neither
    /// may be reported to the user as saved.
    enum SaveOutcome: Equatable {
        case saved, heldUntilUnlock, failed
    }

    private(set) var lastSave = SaveOutcome.saved
    private let unlockObservers = NotificationTokens()
    private let queue = DispatchQueue(label: "com.chrissharp.flowrecovery.assistant.artifacts", qos: .userInitiated)

    private convenience init() {
        let fm = FileManager.default
        if let group = fm.containerURL(forSecurityApplicationGroupIdentifier: AppConfig.appGroupIdentifier) {
            self.init(directory: group.appendingPathComponent("Assistant", isDirectory: true))
        } else {
            self.init(directory: fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Assistant", isDirectory: true))
        }
    }

    /// A store kept in `directory`; the app's one is `shared`.
    init(directory: URL) {
        _ = attempt("AssistantArtifactStore.create") {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        fileURL = directory.appendingPathComponent("artifacts.json")
        apply(readDisk())
        wireRecoveryOnUnlock()
    }

    /// Runs `recoverAfterUnlock()` on the main actor once the artifacts may
    /// be readable.
    private func wireRecoveryOnUnlock() {
        unlockObservers.observeProtectedDataMayBeAvailable { [weak self] in self?.scheduleRecoveryAfterUnlock() }
    }

    nonisolated private func scheduleRecoveryAfterUnlock() {
        Task { @MainActor [weak self] in
            self?.recoverAfterUnlock()
        }
    }

    /// Reads a file that could not be read before, then writes a held or
    /// failed save.
    func recoverAfterUnlock() {
        if diskState == .unreadable { apply(readDisk()) }
        if writePending { persist() }
    }

    // MARK: - CRUD

    /// Saves a new artifact. `sensitivity` is the mark of the turn the model
    /// wrote `body` on, nil for the user's own words; there is no default, so
    /// no caller can send a body written with Apple Health data to every
    /// provider by leaving it out.
    @discardableResult
    func add(kind: Kind, body: String, sensitivity: TurnSensitivity?) -> Artifact {
        reloadIfBlocked()
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let artifact = Artifact(kind: kind, body: trimmed, sensitivity: sensitivity)
        artifacts.append(artifact)
        persist()
        return artifact
    }

    @discardableResult
    func updateStatus(id: UUID, status: Status) -> Artifact? {
        reloadIfBlocked()
        guard let idx = artifacts.firstIndex(where: { $0.id == id }) else { return nil }
        artifacts[idx].status = status
        artifacts[idx].updatedAt = Date()
        persist()
        return artifacts[idx]
    }

    /// Replace an artifact's text, as when a saved list grows. The artifact
    /// keeps the stricter of its mark and `sensitivity`, the mark of the turn
    /// the new text was written on: the new body can still hold the old.
    @discardableResult
    func updateBody(id: UUID, body: String, sensitivity: TurnSensitivity?) -> Artifact? {
        reloadIfBlocked()
        guard let idx = artifacts.firstIndex(where: { $0.id == id }) else { return nil }
        artifacts[idx].body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        artifacts[idx].sensitivity = TurnSensitivity.strictest(artifacts[idx].sensitivity, sensitivity)
        artifacts[idx].updatedAt = Date()
        persist()
        return artifacts[idx]
    }

    // MARK: - Queries

    func list(kind: Kind? = nil, includeResolved: Bool = false) -> [Artifact] {
        var out = artifacts
        if let kind { out = out.filter { $0.kind == kind } }
        if !includeResolved {
            out = out.filter { $0.status == .open }
        }
        return out.sorted { $0.createdAt > $1.createdAt }
    }

    // MARK: - Persistence

    /// Must not catch EVERY error as "First run — file doesn't exist yet",
    /// `DecodingError` included. Doing so means a
    /// corrupt write, a truncated file, or a future schema change to `Artifact`
    /// leaves `artifacts` empty, and the next `add` / `updateStatus` calls
    /// `persist()`, which atomically overwrites the file with the empty
    /// snapshot. The user's artifact history is gone, silently, with nothing
    /// logged. A missing file is the only first run; a file that cannot be
    /// read and one that does not decode are told apart.
    private enum DiskRead {
        case missing, unreadable, undecodable
        case artifacts([Artifact])
    }

    private func readDisk() -> DiskRead {
        switch AssistantStoreFile.read(fileURL, caller: "AssistantArtifactStore") {
        case .missing: return .missing
        case .unreadable: return .unreadable
        case .undecodable: return .undecodable
        case let .json(data): return Self.decoded(data)
        }
    }

    private static func decoded(_ data: Data) -> DiskRead {
        do {
            return .artifacts(try JSONDecoder().decode([Artifact].self, from: data))
        } catch {
            debugLog("[AssistantArtifactStore] artifacts.json does not decode — it is set aside before the next save: \(error)", level: .error)
            return .undecodable
        }
    }

    /// Folds a read into memory. Artifacts on disk that the list lacks are
    /// added, so a change made while the file could not be read is kept
    /// alongside everything saved before it.
    private func apply(_ read: DiskRead) {
        switch read {
        case .missing: diskState = .readable
        case .unreadable: diskState = .unreadable
        case .undecodable: diskState = .undecodable
        case let .artifacts(onDisk):
            let known = Set(artifacts.map(\.id))
            artifacts = onDisk.filter { !known.contains($0.id) } + artifacts
            diskState = .readable
        }
    }

    /// Before any change: read again a file that could not be read, and set
    /// aside one that does not decode (kept, not deleted) so saving resumes.
    private func reloadIfBlocked() {
        if diskState == .unreadable { apply(readDisk()) }
        if diskState == .undecodable, AssistantStoreFile.setAside(fileURL, caller: "AssistantArtifactStore") {
            diskState = .readable
        }
    }

    /// Writes the artifacts now, after any write already queued, so the
    /// outcome (`lastSave`) is known when the change returns. The file is a
    /// few kilobytes of text.
    @discardableResult
    private func persist() -> SaveOutcome {
        reloadIfBlocked()
        guard diskState == .readable else {
            writePending = true
            debugLog("[AssistantArtifactStore] save held — artifacts.json not readable yet; retried on unlock", level: .warning)
            lastSave = .heldUntilUnlock
            return lastSave
        }
        let (snapshot, url) = (artifacts, fileURL)
        let written = queue.sync { Self.write(snapshot, to: url) }
        writePending = !written
        lastSave = written ? .saved : .failed
        return lastSave
    }

    /// Encodes the artifacts and writes them sealed (`AssistantStoreFile.write`,
    /// which creates the directory Delete All My Data can remove under a
    /// running store). False when either step failed, leaving the previous
    /// file in place.
    nonisolated private static func write(_ snapshot: [Artifact], to url: URL) -> Bool {
        guard let data = attempt("assistantArtifactStore.encode", { try JSONEncoder().encode(snapshot) }) else { return false }
        return AssistantStoreFile.write(data, to: url, caller: "AssistantArtifactStore")
    }
}
