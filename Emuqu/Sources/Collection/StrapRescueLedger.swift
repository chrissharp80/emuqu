import Foundation

/// The backups that hold a strap recording set aside under an id of its own
/// (`RRCollector.backUpRescuedRecording`): one the strap's start sequence
/// downloaded before clearing the strap, or a download that was not the
/// session's. No night is filed under that id, so the scan that brings a
/// backup's beats into its night by id (`strandedFullerBackupIds`) never sees
/// it. Only a recording whose start the strap gave is listed: the start is
/// what places it in a night (`SessionRecoveryService.rescuedRecordingPlacements`).
///
/// A backup leaves the list once its beats are in a night, and when it is no
/// longer an unarchived backup (`prune`). One that belongs to no night stays
/// in Lost Sessions, as every rescue backup does.
enum StrapRescueLedger {
    static let key = "strapRescueBackupIds"
    /// At most this many rescues are kept, the newest: each strap start
    /// rescues at most what the strap holds, so the list stays short, and a
    /// strap that keeps being rescued cannot grow it.
    static let limit = 60

    static func ids(in defaults: UserDefaults = .standard) -> [UUID] {
        (defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:))
    }

    static func note(_ id: UUID, in defaults: UserDefaults = .standard) {
        let kept = ids(in: defaults).filter { $0 != id } + [id]
        defaults.set(kept.suffix(limit).map(\.uuidString), forKey: key)
    }

    static func clear(_ id: UUID, in defaults: UserDefaults = .standard) {
        let kept = ids(in: defaults)
        guard kept.contains(id) else { return }
        defaults.set(kept.filter { $0 != id }.map(\.uuidString), forKey: key)
    }

    /// Keeps only the ids that are still unarchived backups.
    static func prune(keeping unarchived: Set<UUID>, in defaults: UserDefaults = .standard) {
        let kept = ids(in: defaults)
        let pruned = kept.filter(unarchived.contains)
        guard pruned.count != kept.count else { return }
        defaults.set(pruned.map(\.uuidString), forKey: key)
    }
}
