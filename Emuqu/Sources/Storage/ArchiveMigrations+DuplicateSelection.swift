// Which overnight entries are same-night duplicates and which entry keeps each
// night, decided on a snapshot of the index with no file access.

import Foundation

extension ArchiveMigrations {
    /// Ids participating in any link relationship among the given entries —
    /// both the linking session and every session it links to. Linked
    /// sessions are explicit split-sleep segments and must never be deduped.
    static func linkedSessionIdSet(in overnightEntries: [SessionArchiveEntry]) -> Set<UUID> {
        var linkedIds: Set<UUID> = []
        for entry in overnightEntries {
            guard let linked = entry.linkedSessionIds, !linked.isEmpty else { continue }
            linkedIds.insert(entry.sessionId)
            linkedIds.formUnion(linked)
        }
        return linkedIds
    }

    /// Pure dedupe policy: which overnight sessions should be quarantined
    /// as true same-night duplicates.
    ///
    /// Separate from `removeDuplicates()` so the
    /// keeper-ranking + containment selection is testable without disk,
    /// locks, or settings singletons. Decision rules:
    /// - `mergeMode == .off` → nothing (user opted out of same-night cleanup).
    /// - Linked sessions (either side of a link) are protected.
    /// - Nights with any entry younger than `Tuning.dedupeSafetyWindow`
    ///   (24 h) are skipped — CloudKit may still be reconciling.
    /// - Keeper ranking: has recoveryScore > has meanRMSSD > newest date >
    ///   lowest session id, so every device keeps the same copy.
    /// - A loser is quarantined only when its time range is ≥
    ///   `Tuning.duplicateContainmentRatio` (85%) contained in the
    ///   keeper's; disjoint same-night segments are split nights and are
    ///   left for `relinkSameNightSessions()`.
    /// - Entries without an `endDate` (keeper or loser) are skipped —
    ///   containment can't be proven, so nothing is retired on a guess.
    ///
    /// Pure modulo diagnostic logging: output depends only on the inputs.
    static func duplicatesToQuarantine(
        overnightEntries: [SessionArchiveEntry],
        linkedIds: Set<UUID>,
        schedule: SleepSchedule,
        now: Date,
        mergeMode: SessionMergeMode
    ) -> [UUID] {
        duplicateRetirements(
            overnightEntries: overnightEntries, linkedIds: linkedIds, schedule: schedule, now: now, mergeMode: mergeMode
        ).map(\.loser)
    }

    /// One duplicate to retire, and the entry kept in its place.
    struct DuplicateRetirement: Equatable {
        let loser: UUID
        let keeper: UUID
    }

    /// `duplicatesToQuarantine`'s decision, with the keeper of each retired id.
    static func duplicateRetirements(
        overnightEntries: [SessionArchiveEntry],
        linkedIds: Set<UUID>,
        schedule: SleepSchedule,
        now: Date,
        mergeMode: SessionMergeMode
    ) -> [DuplicateRetirement] {
        guard mergeMode != .off else { return [] }
        let grouped = Dictionary(grouping: overnightEntries) { entry -> Date in
            schedule.overnightWindowStart(relativeTo: entry.date)
        }
        var retirements: [DuplicateRetirement] = []
        for (_, dayEntries) in grouped where dayEntries.count > 1 {
            let unlinked = SessionArchiveEntry.oneEntryPerSession(dayEntries.filter { !linkedIds.contains($0.sessionId) })
            guard unlinked.count > 1 else { continue }
            if hasRecentEntry(unlinked, now: now) { continue }
            retirements += containedDuplicates(in: unlinked)
        }
        return retirements
    }

    /// Rank one night's candidates and return those whose time range is
    /// mostly inside the keeper's. A scored entry beats an unscored one, an
    /// entry with RMSSD beats one without, the later start breaks remaining
    /// ties, and the session id breaks a tie on the start. The ranking must
    /// not depend on the order the entries come in: each device holds its
    /// index in its own order, and two devices keeping different copies of
    /// one night tombstoned both, which deleted the night everywhere.
    private static func containedDuplicates(in unlinked: [SessionArchiveEntry]) -> [DuplicateRetirement] {
        let sorted = unlinked.sorted { a, b in
            let aHasScore = a.recoveryScore != nil
            let bHasScore = b.recoveryScore != nil
            if aHasScore != bHasScore { return aHasScore }
            let aHasRMSSD = a.meanRMSSD != nil
            let bHasRMSSD = b.meanRMSSD != nil
            if aHasRMSSD != bHasRMSSD { return aHasRMSSD }
            if a.date != b.date { return a.date > b.date }
            return a.sessionId.uuidString < b.sessionId.uuidString
        }
        guard let keeper = sorted.first, let keeperEnd = keeper.endDate else { return [] }
        return sorted.dropFirst().filter { isContained($0, inKeeper: keeper, keeperEnd: keeperEnd) }
            .map { DuplicateRetirement(loser: $0.sessionId, keeper: keeper.sessionId) }
    }

    /// Whether a losing entry's range is ≥85% covered by the keeper's. A
    /// zero-length entry counts as junk when it sits inside the keeper's
    /// range. Anything less overlapped is a genuine split-night segment and is
    /// left alone for the relink migration.
    private static func isContained(
        _ entry: SessionArchiveEntry, inKeeper keeper: SessionArchiveEntry, keeperEnd: Date
    ) -> Bool {
        guard let loserEnd = entry.endDate else { return false }
        let loserDuration = loserEnd.timeIntervalSince(entry.date)
        // Overlap of [entry.date, loserEnd] with [keeper.date, keeperEnd].
        let overlap = min(loserEnd, keeperEnd).timeIntervalSince(max(entry.date, keeper.date))
        let contained: Bool = if loserDuration > 0 {
            overlap / loserDuration >= SessionArchive.Tuning.duplicateContainmentRatio
        } else {
            entry.date >= keeper.date && entry.date <= keeperEnd
        }
        guard !contained else { return true }
        debugLog("[Archive] dedupe: \(entry.sessionId.uuidString.prefix(8)) overlaps keeper \(keeper.sessionId.uuidString.prefix(8)) by \(Int((max(0, overlap) / max(loserDuration, 1)) * 100))% — treating as split-night segment, leaving for relink")
        return false
    }

    static func hasRecentEntry(_ entries: [SessionArchiveEntry], now: Date) -> Bool {
        entries.contains { now.timeIntervalSince($0.date) < SessionArchive.Tuning.dedupeSafetyWindow }
    }
}
