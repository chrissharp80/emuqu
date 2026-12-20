@testable import Emuqu
import PolarBleSdk
import XCTest

/// A strap recording rescued under an id of its own joins the finished night
/// it began during, and nothing else does.
///
/// The night these follow: the app is killed mid-night while the H10 keeps
/// recording; the relaunch resumes the night from the phone's backup; arming
/// the strap for the resumed part downloads the recording it ran through the
/// crash to a rescue backup first; Done saves the night without the stretch
/// between the crash and the resume. That stretch is in the rescue, and it
/// reaches the night once the night's review ends, each beat once, with the
/// rescue then kept under the night.
///
/// Everything runs over a temporary archive, raw-backup folder and sync
/// manager and a scripted strap; the host's recording marker, paused night,
/// rescue list and sync bookkeeping are set aside and put back.
@MainActor
final class StrapRescueMergeTests: XCTestCase {
    private let deviceId = "H10-RESCUE"
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("StrapRescueMergeTests-\(UUID().uuidString)", isDirectory: true)
    private lazy var archive = SessionArchive(directory: directory.appendingPathComponent("Archive", isDirectory: true))
    private lazy var radio = FakeStrapRadio()
    private let ownedCollector = TestOwned<RRCollector>()
    private var collector: RRCollector {
        ownedCollector {
            makeCollector()
        }
    }
    private var hostDefaults: HostDefaults?

    private static let pausedKeys = [UserDefaultsKeys.pausedSessionId, "pausedSessionUsesDeviceBackup"]

    /// Four hours into a night of the archive's sleep schedule two days ago,
    /// on a whole second (the strap's id holds whole seconds), so a recording
    /// begun minutes earlier still falls in the same night.
    private lazy var nightStart: Date = {
        let anchor = archive.state.mergeSettings.sleepSchedule().overnightWindowStart(relativeTo: Date().addingTimeInterval(-2 * 86400))
        return Date(timeIntervalSince1970: anchor.addingTimeInterval(4 * 3600).timeIntervalSince1970.rounded(.down))
    }()

    /// One heart, beat by beat, as the strap records it: 5,400 beats whose
    /// intervals vary as a resting heart's do, timed from the night's start.
    private lazy var heart = StrapExerciseDecoder.rrPoints(fromIntervalsMs: (0 ..< 5400).map { 940 + ($0 * 37) % 120 })
    /// The beat the app was killed before, and the one the resume starts at.
    private let crash = 1800
    private let resume = 3600

    override func setUp() async throws {
        try await super.setUp()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        isolateFromHostRecordingState()
        hostDefaults = HostDefaults.setAside([IdLedger.strapRescues.key] + Self.pausedKeys + HostDefaults.cloudSyncBookkeeping)
    }

    override func tearDown() async throws {
        defer { ownedCollector.release() }
        await collector.recovery.strandedMerge?.value
        hostDefaults?.restore()
        try FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    // MARK: - Crash, resume, Done

    func testACrashInterruptedNightGetsTheStrapsCopyOfTheCrashToResumeStretch() async throws {
        let (parentId, nightId) = (UUID(), UUID())
        var parent = night(parentId, points: Array(heart[..<crash]), state: .paused)
        parent.linkedSessionIds = [nightId]
        _ = try archive.archive(parent, skipSameNightMerge: true)

        // Resume arms the strap: the recording it kept through the crash is
        // downloaded to a rescue backup before the strap is cleared.
        let strapId = StrapExerciseDecoder.exerciseId(at: nightStart)
        radio.setRecording(ongoing: true, entryId: strapId)
        radio.addExercise(entryId: strapId, date: nightStart, rrMs: heart[..<resume].map { UInt32($0.rr_ms) })
        try await collector.polarManager.recording.startFreshRecording()
        let rescueId = try XCTUnwrap(IdLedger.strapRescues.ids().first, "the strap's recording was not set aside as a rescue")

        // While the night goes on, its paused half is not filled.
        await collector.recovery.mergeStrandedFullerBackups()
        XCTAssertEqual(try archive.retrieve(parentId)?.rrSeries?.points.count, crash, "the rescue was merged into the paused night")
        XCTAssertTrue(collector.rawBackup.unarchivedSessionIds.contains(rescueId))

        // Done saves the night without the crash-to-resume stretch, and its review ends.
        var finished = night(nightId, points: Array(heart[..<crash]) + Array(heart[resume...]), state: .complete)
        finished.linkedSessionIds = [parentId]
        _ = try archive.archive(finished, skipSameNightMerge: true)
        collector.morning.clearAcceptanceState(of: nil)
        let merge = try XCTUnwrap(collector.recovery.strandedMerge, "the end of the review did not start the merge")
        await merge.value

        let merged = try XCTUnwrap(archive.retrieve(nightId))
        XCTAssertEqual(merged.rrSeries?.points.map(\.t_ms), heart.map(\.t_ms), "the night does not hold each beat of the night once, in its place")
        XCTAssertFalse(collector.rawBackup.unarchivedSessionIds.contains(rescueId), "the merged rescue's backup was not marked archived")
        XCTAssertEqual(archive.archivedId(of: rescueId), nightId, "the rescue is not kept under its night")
        XCTAssertTrue(IdLedger.strapRescues.ids().isEmpty)
        let lost = await collector.recovery.checkForLostSessions()
        XCTAssertFalse(lost.contains { $0.id == rescueId }, "Lost Sessions still offers the merged rescue")
    }

    // MARK: - The rest of the night

    /// The app is killed at the crash and the night saved there from the
    /// phone's backup (Save as Complete on the interrupted-session alert)
    /// while the strap goes on recording to the end of the night. The next
    /// arming rescues that recording, and the night gets every beat of it
    /// after the crash before the rescue leaves Lost Sessions.
    func testANightSavedAtTheCrashGetsTheStrapsRecordingOfTheRestOfTheNight() async throws {
        let nightId = UUID()
        _ = try archive.archive(night(nightId, points: Array(heart[..<crash]), state: .complete), skipSameNightMerge: true)
        XCTAssertTrue(rescue(heart, startedAt: nightStart))
        let rescueId = try XCTUnwrap(IdLedger.strapRescues.ids().first)

        await collector.recovery.mergeStrandedFullerBackups()

        let merged = try XCTUnwrap(archive.retrieve(nightId))
        XCTAssertEqual(merged.rrSeries?.points.map(\.t_ms), heart.map(\.t_ms), "the night does not hold the strap's beats after the crash")
        // The archive stores dates to the whole second.
        let lastBeatEnd = try XCTUnwrap(heart.lastBeatEnd(after: nightStart)).timeIntervalSince1970.rounded(.down)
        XCTAssertGreaterThanOrEqual(merged.endDate?.timeIntervalSince1970 ?? 0, lastBeatEnd, "the night still ends at the crash")
        XCTAssertFalse(collector.rawBackup.unarchivedSessionIds.contains(rescueId))
        XCTAssertEqual(archive.archivedId(of: rescueId), nightId)
    }

    /// A rescue holding beats the night would not take (before its first
    /// beat) is not merged at all: the night keeps its beats, and the rescue
    /// stays listed in Lost Sessions with its backup unarchived.
    func testARescueTheNightCannotWhollyHoldStaysLost() async throws {
        let nightId = UUID()
        _ = try archive.archive(night(nightId, points: Array(heart[crash ..< resume]), state: .complete), skipSameNightMerge: true)
        XCTAssertTrue(rescue(heart, startedAt: nightStart))
        let rescueId = try XCTUnwrap(IdLedger.strapRescues.ids().first)

        await collector.recovery.mergeStrandedFullerBackups()

        XCTAssertEqual(try archive.retrieve(nightId)?.rrSeries?.points.count, resume - crash, "the night took part of a rescue it cannot wholly hold")
        XCTAssertTrue(collector.rawBackup.unarchivedSessionIds.contains(rescueId), "the rescue's backup was marked archived")
        XCTAssertNotEqual(archive.archivedId(of: rescueId), nightId, "the rescue was kept under the night")
        XCTAssertEqual(IdLedger.strapRescues.ids(), [rescueId])
        let lost = await collector.recovery.checkForLostSessions()
        XCTAssertTrue(lost.contains { $0.id == rescueId }, "Lost Sessions no longer offers the rescue")
    }

    /// A rescue with beats 30 s before the night's first beat, well past
    /// the strap id's whole-second tolerance, is one the night cannot wholly
    /// hold: it is not merged, and stays listed in Lost Sessions.
    func testARescueWithBeatsBeforeTheNightsFirstBeatStaysLost() async throws {
        let nightId = UUID()
        let held = night(nightId, points: Array(heart[30 ..< crash]) + Array(heart[resume...]), state: .complete)
        _ = try archive.archive(held, skipSameNightMerge: true)
        XCTAssertGreaterThan(heart[30].t_ms, 28000, "the fixture expects the night's first beat about 30 s in")
        XCTAssertTrue(rescue(Array(heart[..<resume]), startedAt: nightStart))
        let rescueId = try XCTUnwrap(IdLedger.strapRescues.ids().first)
        XCTAssertTrue(collector.recovery.recoveryService.rescuedRecordingPlacements(excludingNights: []).isEmpty, "a rescue with beats before the night was placed")

        await collector.recovery.mergeStrandedFullerBackups()

        XCTAssertEqual(try archive.retrieve(nightId)?.rrSeries?.points.count, held.rrSeries?.points.count, "the night took part of a rescue it cannot wholly hold")
        XCTAssertTrue(collector.rawBackup.unarchivedSessionIds.contains(rescueId), "the rescue's backup was marked archived")
        XCTAssertNotEqual(archive.archivedId(of: rescueId), nightId, "the rescue was kept under the night")
        let lost = await collector.recovery.checkForLostSessions()
        XCTAssertTrue(lost.contains { $0.id == rescueId }, "Lost Sessions no longer offers the rescue")
    }

    /// A strap left recording past the night's overnight window holds
    /// daytime beats no night takes: the rescue is not merged, and stays
    /// listed in Lost Sessions with its backup unarchived.
    func testARescueRunningPastTheOvernightWindowStaysLost() async throws {
        let nightId = UUID()
        let held = night(nightId, points: Array(heart[..<crash]), state: .complete)
        _ = try archive.archive(held, skipSameNightMerge: true)
        XCTAssertTrue(rescue(heart + beats(600, from: msFromNightStart(to: bound(of: held)) + 60000), startedAt: nightStart))
        let rescueId = try XCTUnwrap(IdLedger.strapRescues.ids().first)
        XCTAssertTrue(collector.recovery.recoveryService.rescuedRecordingPlacements(excludingNights: []).isEmpty, "a rescue running past the night was placed")

        await collector.recovery.mergeStrandedFullerBackups()

        XCTAssertEqual(try archive.retrieve(nightId)?.rrSeries?.points.count, crash, "the night took beats from past its overnight window")
        XCTAssertTrue(collector.rawBackup.unarchivedSessionIds.contains(rescueId), "the rescue's backup was marked archived")
        XCTAssertEqual(IdLedger.strapRescues.ids(), [rescueId])
        let lost = await collector.recovery.checkForLostSessions()
        XCTAssertTrue(lost.contains { $0.id == rescueId }, "Lost Sessions no longer offers the rescue")
    }

    // MARK: - What the merge writes

    /// The sleep and vitals a refresh writes while the filled night is
    /// analysed stay, over those the merge read before it; and the night is
    /// analysed again with the score it held before the merge, which the
    /// merge replaced, so the score change is counted from it.
    func testTheMergeKeepsSnapshotsWrittenDuringItAndCarriesTheScoreBeforeIt() async throws {
        let nightId = UUID()
        var gapped = night(nightId, points: Array(heart[..<crash]) + Array(heart[resume...]), state: .complete)
        gapped.recoveryScore = 5
        gapped.sleepSnapshot = .inBed(200)
        gapped.vitalsSnapshot = .breathing(14)
        _ = try archive.archive(gapped, skipSameNightMerge: true)
        XCTAssertTrue(rescue(Array(heart[..<resume]), startedAt: nightStart))
        let recovery = collector.recovery.recoveryService
        let placement = try XCTUnwrap(recovery.rescuedRecordingPlacements(excludingNights: []).first)
        let asked = expectation(forNotification: .flowRecoveryRescoreNeeded, object: nil) { notification in
            notification.object as? UUID == nightId
                && (notification.userInfo?[NightBeatsEdit.scoreBeforeEditKey] as? NightBeatsEdit.ScoreBeforeEdit)?.score == 5
        }

        let wrote = await recovery.mergeRescuedRecording(
            placement,
            analyze: { [collector] session, window, flags, capacity in await collector.morning.analyze(session, window: window, flags: flags, peakCapacity: capacity) },
            analyzeWithCapacity: { [collector] session, capacity in await collector.morning.analyze(session, peakCapacity: capacity) },
            computeRecoveryScore: { [archive] _, _ in
                try? archive.update(nightId) { stored in
                    stored.sleepSnapshot = .inBed(420)
                    stored.vitalsSnapshot = .breathing(16)
                }
                return .scored(8, sleep: .inBed(200), vitals: .breathing(14))
            },
            nightStillFree: { true }
        )

        XCTAssertTrue(wrote, "the fixture expects the rescue merged")
        let stored = try XCTUnwrap(archive.retrieve(nightId))
        XCTAssertEqual(stored.recoveryScore, 8, "the fixture expects the merge to take the filled night's score")
        XCTAssertEqual(stored.sleepSnapshot?.inBedMinutes, 420, "the merge put back the sleep read before the refresh")
        XCTAssertEqual(stored.vitalsSnapshot?.respiratoryRate, 16, "the merge put back the vitals read before the backfill")
        await fulfillment(of: [asked], timeout: TestTiming.s(2))
    }

    // MARK: - What stays lost

    /// A recording that began before the night, or on another night, is not
    /// the night's; nor is a backup that is not a strap rescue.
    func testOnlyARescueThatBeganDuringTheNightIsMerged() async throws {
        let nightId = try archiveNightWithAGap()
        let early = beats(resume + 600)
        XCTAssertTrue(rescue(early, startedAt: nightStart.addingTimeInterval(-600)))
        XCTAssertTrue(rescue(Array(heart[..<resume]), startedAt: nightStart.addingTimeInterval(-30 * 3600)))
        _ = try collector.rawBackup.backup(points: Array(heart[..<resume]), sessionId: UUID(), captureDate: nightStart)

        await collector.recovery.mergeStrandedFullerBackups()

        XCTAssertEqual(try archive.retrieve(nightId)?.rrSeries?.points.count, heart.count - (resume - crash), "the night took beats that are not its strap's")
        XCTAssertEqual(IdLedger.strapRescues.ids().count, 2)
        XCTAssertEqual(collector.rawBackup.unarchivedSessionIds.count, 3, "a backup no night took was marked archived")
    }

    func testADeletedNightIsNotFilled() async throws {
        let nightId = try archiveNightWithAGap()
        XCTAssertTrue(rescue(Array(heart[..<resume]), startedAt: nightStart))
        XCTAssertTrue(try archive.delete(nightId))

        await collector.recovery.mergeStrandedFullerBackups()

        XCTAssertEqual(archive.store.trashedSession(nightId)?.rrSeries?.points.count, heart.count - (resume - crash))
        XCTAssertFalse(archive.store.exists(nightId), "the deleted night came back")
        XCTAssertEqual(collector.rawBackup.unarchivedSessionIds.count, 1, "the rescue left Lost Sessions with its night deleted")
    }

    /// Deleting a lost session is the user's word on it.
    func testARescueDeletedFromLostSessionsIsNotMerged() async throws {
        let nightId = try archiveNightWithAGap()
        XCTAssertTrue(rescue(Array(heart[..<resume]), startedAt: nightStart))
        let rescueId = try XCTUnwrap(IdLedger.strapRescues.ids().first)
        XCTAssertEqual(collector.recovery.recoveryService.deleteLostSessions([rescueId]), [rescueId])

        await collector.recovery.mergeStrandedFullerBackups()

        XCTAssertEqual(try archive.retrieve(nightId)?.rrSeries?.points.count, heart.count - (resume - crash), "a rescue the user deleted was merged")
        XCTAssertNotEqual(archive.archivedId(of: rescueId), nightId)
    }

    /// A paused night is still the Record tab's: Resume and Done write it.
    func testAPausedNightIsNotFilled() async throws {
        let id = UUID()
        _ = try archive.archive(night(id, points: Array(heart[..<crash]) + Array(heart[resume...]), state: .paused), skipSameNightMerge: true)
        XCTAssertTrue(rescue(Array(heart[..<resume]), startedAt: nightStart))

        await collector.recovery.mergeStrandedFullerBackups()

        XCTAssertEqual(try archive.retrieve(id)?.rrSeries?.points.count, heart.count - (resume - crash))
        XCTAssertEqual(IdLedger.strapRescues.ids().count, 1)
    }

    /// Accept writes the review card's copy whole when the archived beats
    /// differ from it, so the night under review is left to the review.
    func testTheNightUnderReviewIsLeftToTheReview() async throws {
        let nightId = try archiveNightWithAGap()
        XCTAssertTrue(rescue(Array(heart[..<resume]), startedAt: nightStart))
        collector.sessionState.currentSession = try archive.retrieve(nightId)
        collector.sessionState.needsAcceptance = true

        await collector.recovery.mergeStrandedFullerBackups()

        XCTAssertEqual(try archive.retrieve(nightId)?.rrSeries?.points.count, heart.count - (resume - crash))
        XCTAssertEqual(IdLedger.strapRescues.ids().count, 1)
    }

    func testOnlyARecordingTheStrapDatedIsListedAsARescue() {
        XCTAssertTrue(rescue(Array(heart[..<resume]), startedAt: nil))
        XCTAssertTrue(IdLedger.strapRescues.ids().isEmpty)
        XCTAssertEqual(collector.rawBackup.unarchivedSessionIds.count, 1, "the undated recording was not kept for Lost Sessions")
    }

    // MARK: - The fill

    /// The night is the base: its beats stay, the strap's fill its gap, and
    /// the strap's beats after its last beat extend it.
    func testTheFillAddsTheNightsGapAndTheBeatsAfterItsEnd() throws {
        let tail = 4500
        let held = night(UUID(), points: Array(heart[..<crash]) + Array(heart[resume ..< tail]), state: .complete)

        let fill = try XCTUnwrap(SessionRecoveryService.rescueFill(heart, startedAt: nightStart, into: held, until: bound(of: held)))

        XCTAssertEqual(fill.points.map(\.t_ms), heart.map(\.t_ms))
        XCTAssertEqual(fill.added, (resume - crash) + (heart.count - tail))
    }

    /// No beat goes before the night's first, and a recording holding such
    /// beats fills nothing: the night could not hold all of it.
    func testARecordingWithBeatsBeforeTheNightFillsNothing() {
        let held = night(UUID(), points: Array(heart[crash ..< resume]), state: .complete)
        XCTAssertNil(SessionRecoveryService.rescueFill(heart, startedAt: nightStart, into: held, until: bound(of: held)))
    }

    /// The strap's beats after the night's last beat that end inside the
    /// night's overnight window fill its tail; one beat ending past the
    /// window's end and the recording fills nothing.
    func testTheFillTakesTheTailUpToTheOvernightWindowEnd() throws {
        let held = night(UUID(), points: Array(heart[..<crash]), state: .complete)
        let endMs = msFromNightStart(to: bound(of: held))
        let inside = beats(600, from: endMs - 900_000)
        let past = beats(600, from: endMs - 300_000)

        let fill = try XCTUnwrap(SessionRecoveryService.rescueFill(heart + inside, startedAt: nightStart, into: held, until: bound(of: held)))

        XCTAssertEqual(fill.points.map(\.t_ms), (heart + inside).map(\.t_ms), "the tail inside the overnight window was not added")
        XCTAssertNil(SessionRecoveryService.rescueFill(heart + past, startedAt: nightStart, into: held, until: bound(of: held)), "beats past the overnight window were added")
    }

    func testAStrapCopyOfANightWithNoGapAddsNothing() {
        let held = night(UUID(), points: heart, state: .complete)
        XCTAssertNil(SessionRecoveryService.rescueFill(heart, startedAt: nightStart, into: held, until: bound(of: held)))
    }

    // MARK: - Helpers

    /// The latest a rescued beat may end to fill `held`: its overnight
    /// window's end, as the recovery service reads it.
    private func bound(of held: HRVSession) -> Date {
        collector.recovery.recoveryService.rescueBound(of: held)
    }

    /// Milliseconds from the night's start to `date`.
    private func msFromNightStart(to date: Date) -> Int64 {
        Int64((date.timeIntervalSince(nightStart) * 1000).rounded(.down))
    }

    private func makeCollector() -> RRCollector {
        let manager = PolarManager()
        manager.radio.radioForTesting = radio
        manager.setConnectedDeviceForTesting(id: deviceId, type: .h10)
        manager.linkState.readiness.linkEstablished()
        manager.linkState.readiness.settleWithoutSummary()
        manager.deviceRecording.downloadLedger = StrapDownloadLedger(
            defaults: UserDefaults(suiteName: "StrapRescueMergeTests-\(UUID().uuidString)") ?? .standard
        )
        manager.deviceRecording.verityLedger = VerityRecordingLedger(
            defaults: UserDefaults(suiteName: "StrapRescueMergeTests-verity-\(UUID().uuidString)") ?? .standard
        )
        let rawBackup = RawRRBackup(directory: directory.appendingPathComponent(AppConfig.backupDirectoryName, isDirectory: true))
        let tracker = BaselineTracker(baselineFile: directory.appendingPathComponent("HRVBaseline.json"))
        let sync = CloudKitSyncManager.isolated(archive: archive, directory: directory.appendingPathComponent("CollectorSync", isDirectory: true))
        let acceptance = SessionAcceptanceService(
            archive: archive, healthKit: MockHealthKitService(), baselineTracker: tracker, rawBackup: rawBackup,
            onCloudSync: { _ in }, onCloudDelete: { _ in }
        )
        let collector = RRCollector(
            polarManager: manager, healthKit: HealthKitManager.forTests(), archive: archive, rawBackup: rawBackup,
            baselineTracker: tracker,
            settingsManager: AppDependencies.current.app.settingsManager, cloudSyncManager: sync, acceptanceService: acceptance,
            services: CollectorServices(.current)
        )
        // Scans read only the local backups: no scan here reaches iCloud.
        collector.recovery.recoveryService.fetchCloudBackups = { nil }
        return collector
    }

    /// A finished night holding the heart's beats up to the crash and from
    /// the resume, archived; its id.
    private func archiveNightWithAGap() throws -> UUID {
        let id = UUID()
        _ = try archive.archive(night(id, points: Array(heart[..<crash]) + Array(heart[resume...]), state: .complete), skipSameNightMerge: true)
        return id
    }

    /// A strap recording set aside through the collector's rescue backup.
    private func rescue(_ points: [RRPoint], startedAt start: Date?) -> Bool {
        collector.polarManager.deviceRecording.rescueToBackup(StrapRecording(points: points, startedAt: start))
    }

    /// `count` beats of the heart's rhythm, from `offset`.
    private func beats(_ count: Int, from offset: Int64 = 0) -> [RRPoint] {
        StrapExerciseDecoder.rrPoints(fromIntervalsMs: (0 ..< count).map { 940 + ($0 * 37) % 120 }).map { $0.shifted(by: offset) }
    }

    private func night(_ id: UUID, points: [RRPoint], state: HRVSession.SessionState) -> HRVSession {
        HRVSession(
            id: id, startDate: nightStart, endDate: points.lastBeatEnd(after: nightStart) ?? nightStart, state: state,
            sessionType: .overnight, rrSeries: RRSeries(points: points, sessionId: id, startDate: nightStart),
            analysisResult: nil, artifactFlags: nil
        )
    }
}

// MARK: - A declined strap download

/// Recover from strap on a night already scored backs the strap's beats up
/// before the review. Discard keeps the night as it was through the end of
/// the review and the next launch's merge, and the beats stay recoverable by
/// hand from Lost Sessions.
extension StrapRescueMergeTests {
    /// The night's own backup takes the download.
    func testADiscardedRecoverLeavesTheNightAsItWasAndTheBeatsInLostSessions() async throws {
        let nightId = UUID()
        _ = try archive.archive(night(nightId, points: Array(heart[..<crash]), state: .complete), skipSameNightMerge: true)
        let before = try XCTUnwrap(archive.retrieve(nightId))

        await recover(heart, into: before)
        XCTAssertEqual(collector.sessionState.reviewDownload?.backupId, nightId, "the night's own backup did not take the download")
        try await discardThenEndTheReviewAndRelaunch()

        XCTAssertEqual(try archive.retrieve(nightId)?.rrSeries?.points.map(\.t_ms), before.rrSeries?.points.map(\.t_ms), "the declined beats were merged into the night")
        let lost = await collector.recovery.checkForLostSessions()
        XCTAssertTrue(lost.contains { $0.beatCount == heart.count }, "the declined beats are not offered in Lost Sessions")
    }

    /// The night's backup holds more beats than the download, which goes to
    /// a rescue backup that would fill the night's gap.
    func testADiscardedRecoverOnARescueBackupIsNotMergedAndStaysLost() async throws {
        let nightId = try archiveNightWithAGap()
        _ = try collector.rawBackup.backup(points: heart, sessionId: nightId, captureDate: nightStart)
        collector.rawBackup.markAsArchived(nightId)
        let before = try XCTUnwrap(archive.retrieve(nightId))

        await recover(Array(heart[..<resume]), into: before)
        let rescueId = try XCTUnwrap(collector.sessionState.reviewDownload?.backupId)
        XCTAssertNotEqual(rescueId, nightId)
        XCTAssertEqual(IdLedger.strapRescues.ids(), [rescueId], "the download was not set aside as a rescue")
        try await discardThenEndTheReviewAndRelaunch()

        XCTAssertEqual(try archive.retrieve(nightId)?.rrSeries?.points.count, heart.count - (resume - crash), "the declined rescue filled the night")
        XCTAssertTrue(IdLedger.strapRescues.ids().isEmpty, "the declined rescue is still listed for the rescue merge")
        let lost = await collector.recovery.checkForLostSessions()
        XCTAssertTrue(lost.contains { $0.id == rescueId }, "the declined rescue is not offered in Lost Sessions")
    }

    /// "Pull from strap & re-merge" takes only the strap's beats that end by
    /// the night's bound: a strap left recording through the morning holds
    /// the day after the night, which is left out of it, and the download is
    /// marked as cut, so the whole recording is kept aside rather than saved
    /// with the night. A recording that ends by the bound is taken whole.
    func testPullFromStrapLeavesOutTheBeatsAfterTheNight() {
        let points = (0 ..< 600).map { RRPoint(t_ms: Int64($0) * 1000, rr_ms: 1000) }
        let pulled = SessionRecoveryCoordinator.PulledStrapRecording(
            recording: StrapRecording(points: points, startedAt: nightStart), points: points
        )

        let cut = SessionRecoveryCoordinator.withinNight(pulled, clock: nightStart, endingBy: nightStart.addingTimeInterval(300))
        let whole = SessionRecoveryCoordinator.withinNight(pulled, clock: nightStart, endingBy: nightStart.addingTimeInterval(600))

        XCTAssertEqual(cut.points.count, 300, "beats after the night were merged into it")
        XCTAssertTrue(cut.leftBeatsOut, "a cut download would be saved with the night as if it held it all")
        XCTAssertEqual(cut.recording, pulled.recording)
        XCTAssertEqual(whole.points.count, 600)
        XCTAssertFalse(whole.leftBeatsOut)
    }

    /// Pull from strap & re-merge keeps at most one copy of the download
    /// aside, whichever of its write and analysis succeed: one when either
    /// fails, one when a download with beats left out is merged, none when a
    /// whole download is merged, which is marked saved with the night.
    func testAReMergeKeepsAtMostOneCopyOfTheDownloadAside() {
        let paths: [[SessionRecoveryCoordinator.AugmentStep]] = [[.failed], [.written, .failed], [.written, .analysed]]
        for leftBeatsOut in [true, false] {
            for path in paths {
                let kept = path.map { SessionRecoveryCoordinator.downloadKeeping(after: $0, leftBeatsOut: leftBeatsOut) }
                let merged = path.last == .analysed
                let name = "\(path), beats left out: \(leftBeatsOut)"
                XCTAssertEqual(kept.filter { $0 == .rescue }.count, merged && !leftBeatsOut ? 0 : 1, name)
                XCTAssertEqual(kept.contains(.markSaved), !leftBeatsOut && path.first == .written, name)
            }
        }
    }

    /// The strap's recording assembled into the archived night, as Recover
    /// does, leaving it on the review card.
    private func recover(_ points: [RRPoint], into existing: HRVSession) async {
        let placement = DeviceRecordingSession.DownloadPlacement(
            sessionId: existing.id, sessionType: existing.sessionType, startDate: nightStart,
            deviceProvenance: existing.deviceProvenance, existing: existing
        )
        _ = await collector.deviceRecording.assembleDownloadedSession(StrapRecording(points: points, startedAt: nightStart), placement: placement)
        XCTAssertEqual(collector.sessionState.currentSession?.id, existing.id)
    }

    /// Discard, the merge the review's end starts, and the merge a launch
    /// runs once the archive has booted (`mergeStrandedFullerBackupsOnLaunch`).
    private func discardThenEndTheReviewAndRelaunch() async throws {
        let discarded = await collector.rejectSession()
        XCTAssertTrue(discarded)
        let reviewEnd = try XCTUnwrap(collector.recovery.strandedMerge, "the end of the review did not start the merge")
        await reviewEnd.value
        await collector.recovery.scheduleStrandedMerge().value
    }
}
