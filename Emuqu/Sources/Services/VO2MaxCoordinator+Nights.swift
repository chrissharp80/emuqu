import Foundation

extension VO2MaxCoordinator {
    /// Each overnight recording's low (section 4.5: the overnight low, plus
    /// 5 bpm when Apple Health has no resting heart rate): the lowest 30 s
    /// rolling mean over the whole recording. A night is decrypted once and
    /// read again only when it changes.
    nonisolated static func nightLows(archive: SessionArchive, previous: [String: VO2NightLow]) async -> [String: VO2NightLow] {
        await Task.detached(priority: .utility) { readNights(archive: archive, previous: previous) }.value
    }

    nonisolated static func readNights(archive: SessionArchive, previous: [String: VO2NightLow]) -> [String: VO2NightLow] {
        var result: [String: VO2NightLow] = [:]
        for entry in archive.store.entries where entry.sessionType == .overnight {
            let key = entry.sessionId.uuidString
            result[key] = previous[key].flatMap { $0.fingerprint == entry.fileHash ? $0 : nil } ?? readNight(entry, archive: archive)
        }
        return result
    }

    nonisolated static func readNight(_ entry: SessionArchiveEntry, archive: SessionArchive) -> VO2NightLow {
        let session = archive.retrieveLightweightOrLog(entry.sessionId, caller: "VO2MaxCoordinator")
        let lowest = session?.analysisResult.map(\.recordingMinHR).flatMap { $0 > 0 ? $0 : nil }
        return VO2NightLow(date: entry.date, fingerprint: session == nil ? "" : entry.fileHash, lowest: lowest)
    }
}
