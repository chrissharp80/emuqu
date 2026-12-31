import Foundation

/// The deleted sessions and when each was deleted, as `deletions.json`
/// holds them: the tombstone and its time in one file and one write, so a
/// tombstone is never on disk without its time. A deletion recorded without
/// a time (by a build that did not keep one) has `deletedAt` nil and loses
/// to any restore (`TrashRestoreCoordinator.restoreIsNewer`).
struct DeletionRecords: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let fileName = "deletions.json"

    struct Record: Codable, Equatable, Sendable {
        let id: UUID
        /// Seconds since 1970; nil for a deletion recorded without a time.
        let deletedAt: TimeInterval?
    }

    var schemaVersion: Int
    var deletions: [Record]

    init(ids: Set<UUID>, times: [UUID: Date]) {
        schemaVersion = Self.currentSchemaVersion
        deletions = ids.sorted { $0.uuidString < $1.uuidString }
            .map { Record(id: $0, deletedAt: times[$0]?.timeIntervalSince1970) }
    }

    var ids: Set<UUID> { Set(deletions.map(\.id)) }

    var times: [UUID: Date] {
        let pairs = deletions.compactMap { record in record.deletedAt.map { (record.id, Date(timeIntervalSince1970: $0)) } }
        return Dictionary(pairs) { first, _ in first }
    }

    /// The list read from `deleted.json` with the times a build without this
    /// file kept in `UserDefaults` (`legacyTimes`, id string → seconds). A
    /// time for an id the list does not hold is dropped: its tombstone was
    /// removed or never saved, and keeping it would bring a restored session
    /// back as deleted when the list is next rebuilt.
    static func migrated(ids: Set<UUID>, legacyTimes: [String: Any]) -> DeletionRecords {
        let times = legacyTimes.reduce(into: [UUID: Date]()) { result, pair in
            guard let id = UUID(uuidString: pair.key), ids.contains(id), let seconds = pair.value as? Double else { return }
            result[id] = Date(timeIntervalSince1970: seconds)
        }
        return DeletionRecords(ids: ids, times: times)
    }

    /// `deleted.json` as an older build left it (`ids`): each id with the
    /// time `recorded` holds for it, else the time that build kept in
    /// `UserDefaults` (`legacyTimes`).
    static func olderBuildList(_ ids: Set<UUID>, recorded: DeletionRecords, legacyTimes: [String: Any]) -> DeletionRecords {
        let legacy = migrated(ids: ids, legacyTimes: legacyTimes).times
        return DeletionRecords(ids: ids, times: legacy.merging(recorded.times) { _, recordedTime in recordedTime })
    }
}
