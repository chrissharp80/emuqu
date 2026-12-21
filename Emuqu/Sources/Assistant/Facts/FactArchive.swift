import Foundation
import os

/// The session archive as the fact layer reads it for one provider
/// (`HealthDataSharing`).
///
/// Every namespace holds this instead of the `SessionArchive`, so no read can
/// skip the shaping. Under `.withoutAppleHealth` the entries leave out Breathe
/// readings and the sessions Apple Health supplied whole, and keep no sleep
/// figure Apple Health supplied; every session read comes back without its
/// Apple Health and motion readings, and with its zone times, max heart rate
/// and active energy worked out from the settings without what Apple Health
/// filled (`HealthDataShaping.session`). Under
/// `.allData` both are the archive's own.
///
/// The shaping is in this value, not in task-local state, so a resolver that
/// hops to `Task.detached` reads through the same rule.
///
/// A shaped copy is never written back: it would erase the Apple Health
/// snapshots the archive keeps for this device. A write goes through
/// `updateStoredSession(_:_:)`, whose change is applied to the stored session.
struct FactArchive: Sendable {
    let sharing: HealthDataSharing
    private let archive: SessionArchive
    /// Which sessions Apple Health supplied whole, for entries indexed before
    /// that was stamped on them (`SessionArchiveEntry.healthKitSourced`): the
    /// archive's one ledger, shared by every reader of it, so each unstamped
    /// workout is read once however many contexts, checks and registries are
    /// built.
    private let sources: HealthKitSourceLedger
    /// The user's settings as stored, read at each session read: under
    /// `.withoutAppleHealth` a workout's zone times, max heart rate and
    /// active energy are worked out again from them without what Apple
    /// Health filled (`HealthDataShaping.withProfileFigures`). Without them
    /// those figures are left out.
    private let settings: (@Sendable () -> UserSettings)?

    init(_ archive: SessionArchive, sharing: HealthDataSharing, settings: (@Sendable () -> UserSettings)? = nil) {
        self.archive = archive
        self.sharing = sharing
        self.settings = settings
        sources = archive.healthKitSources
    }

    /// The index entries this provider may see. Under `.withoutAppleHealth`
    /// the ledger is first kept in step with the archive: it forgets the
    /// sessions no longer unstamped in it.
    var entries: [SessionArchiveEntry] {
        let all = archive.store.entries
        guard sharing.withholdsAppleHealth else { return all }
        sources.forgetAll(except: Set(all.filter(Self.needsSourceRead).map(\.sessionId)))
        return all.filter { !isSuppliedByAppleHealth($0) }.map { $0.withoutAppleHealthReadings() }
    }

    /// Whether only reading the session tells if Apple Health supplied it:
    /// a workout indexed before that was stamped.
    private static func needsSourceRead(_ entry: SessionArchiveEntry) -> Bool {
        entry.sessionType == .workout && entry.healthKitSourced == nil
    }

    /// The session without its RR series, as this provider may see it, or
    /// nil when it cannot be read or is not shared.
    func retrieveLightweightOrLog(_ id: UUID, caller: String = #function) -> HRVSession? {
        archive.retrieveLightweightOrLog(id, caller: caller).flatMap(shaped)
    }

    /// The whole session, as this provider may see it, or nil when it cannot
    /// be read or is not shared.
    func retrieveOrLog(_ id: UUID, caller: String = #function) -> HRVSession? {
        archive.retrieveOrLog(id, caller: caller).flatMap(shaped)
    }

    /// The user's age on the night of `session`, as its text is written for
    /// this provider (`HealthDataSharing.nightSettings`); nil without a
    /// session or a birthday it may see.
    func ageOnNight(of session: HRVSession?, settings: UserSettings) -> Int? {
        session.flatMap { sharing.nightSettings(of: $0, settings: settings).userAge }
    }

    /// Applies `change` to the stored session (the archive reads it whole
    /// from disk), saves it, posts the change and requests its iCloud upload.
    func updateStoredSession(_ sessionID: UUID, _ change: (inout HRVSession) -> Void) throws {
        try archive.update(archive.archivedId(of: sessionID), change)
    }

    /// The archive itself for the Apple Health workout import, which compares
    /// Apple Health's workouts with the saved ones and saves the one picked;
    /// nil under `.withoutAppleHealth`, where nothing reads Apple Health.
    var appleHealthImportArchive: SessionArchive? {
        sharing.withholdsAppleHealth ? nil : archive
    }

    /// The archive itself for the beat-consistency priors
    /// (`BeatConsistencyPriorsCache`), which read only the strap's beat
    /// stream of earlier overnights, Emuqu's own measurement, and keep only
    /// features computed from it.
    var beatStreamArchive: SessionArchive {
        archive
    }

    private func shaped(_ session: HRVSession) -> HRVSession? {
        HealthDataShaping.session(session, sharing: sharing, settings: sharing.withholdsAppleHealth ? settings?() : nil)
    }

    /// Whether Apple Health supplied the whole session behind `entry`: a
    /// Breathe reading, or one the entry or its session says was imported or
    /// rebuilt from Apple Health. Apple Health supplies whole sessions only
    /// as workouts (`ImportedWorkoutBuilder`) and Breathe readings, so only
    /// an unstamped workout is read, once. One that cannot be read now is
    /// treated as supplied by Apple Health.
    private func isSuppliedByAppleHealth(_ entry: SessionArchiveEntry) -> Bool {
        if entry.sessionType == .breathe { return true }
        if let stamped = entry.healthKitSourced { return stamped }
        guard Self.needsSourceRead(entry) else { return false }
        return sources.isSuppliedByAppleHealth(entry.sessionId) {
            archive.retrieveLightweightOrLog(entry.sessionId, caller: "FactArchive.isSuppliedByAppleHealth")
                .map(CloudSessionPayload.isHealthKitSourced)
        }
    }
}

/// What reading a session said about where it came from, one per
/// `SessionArchive` (`SessionArchive.healthKitSources`) for the life of the
/// archive, so each unstamped workout is read once for every `FactArchive`
/// over it. Where a session came from never changes; a session re-saved is
/// stamped as it is indexed, and one no longer in the archive is forgotten
/// (`forgetAll(except:)`). A session that could not be read is not kept: the
/// next read tries again.
final class HealthKitSourceLedger: Sendable {
    private let known = OSAllocatedUnfairLock<[UUID: Bool]>(initialState: [:])

    /// The kept answer for `id`, else `read()`'s, kept when it has one; true
    /// when it has none.
    func isSuppliedByAppleHealth(_ id: UUID, read: () -> Bool?) -> Bool {
        if let kept = known.withLock({ $0[id] }) { return kept }
        guard let answer = read() else { return true }
        known.withLock { $0[id] = answer }
        return answer
    }

    /// Forgets every kept answer whose session is not in `ids`, the sessions
    /// that still need one.
    func forgetAll(except ids: Set<UUID>) {
        known.withLock { kept in
            guard kept.keys.contains(where: { !ids.contains($0) }) else { return }
            kept = kept.filter { ids.contains($0.key) }
        }
    }
}
