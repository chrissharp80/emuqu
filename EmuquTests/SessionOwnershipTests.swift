@testable import Emuqu
import XCTest

/// Which record a night, a segment or a strap recording belongs to is decided
/// by identity, span and state, never by a score.
@MainActor
final class SessionOwnershipTests: XCTestCase {
    private let night = Date(timeIntervalSince1970: 1_790_000_000)

    private func entry(start: TimeInterval, end: TimeInterval, score: Double? = 7, links: [UUID]? = nil) -> SessionArchiveEntry {
        SessionArchiveEntry(
            sessionId: UUID(), date: night.addingTimeInterval(start), endDate: night.addingTimeInterval(end),
            fileHash: "h", filePath: "f", recoveryScore: score, meanRMSSD: score == nil ? nil : 50,
            sessionType: .overnight, linkedSessionIds: links
        )
    }

    // MARK: - History's row for a linked night

    /// A paused night keeps the partial score it got at the pause; the
    /// resumed session spans the whole night and stands for it.
    func testTheSessionSpanningTheNightStandsForItNotTheHigherScore() {
        let paused = entry(start: 0, end: 4 * 3600, score: 7.8)
        let resumed = entry(start: 0, end: 8 * 3600, score: 6.2, links: [paused.sessionId])
        XCTAssertEqual(HistoryViewModel.chainWinner([paused, resumed])?.sessionId, resumed.sessionId)
        XCTAssertEqual(HistoryViewModel.chainWinner([resumed, paused])?.sessionId, resumed.sessionId)
    }

    // MARK: - History's row for a night recorded twice

    /// Two scored recordings of one night with the same segment count: the
    /// longer one stands for it, as on the Dashboard, not the higher score.
    func testADuplicateNightFoldsIntoTheLongerRecordingNotTheHigherScore() {
        let longer = entry(start: 0, end: 7 * 3600, score: 6.0)
        let shorter = entry(start: 3600, end: 4 * 3600, score: 8.5)
        let byId = [longer.sessionId: longer, shorter.sessionId: shorter]
        XCTAssertEqual(HistoryViewModel.overnightWinner([shorter, longer], entryById: byId)?.sessionId, longer.sessionId)
        XCTAssertEqual(
            HistoryViewModel.overnightWinner([shorter, longer], entryById: byId)?.sessionId,
            DashboardSessionPolicy.nightRepresentative(of: [shorter, longer])?.sessionId
        )
    }

    /// A longer scored recording stands for the night over a shorter one
    /// with more linked segments, as on the Dashboard, which counts no
    /// segments.
    func testADuplicateNightFoldsByTheDashboardsRuleWhateverTheSegments() {
        let earlierSegment = entry(start: 0, end: 3600, score: 5.0)
        let segmented = entry(start: 2 * 3600, end: 6 * 3600, score: 7.0, links: [earlierSegment.sessionId])
        let longer = entry(start: 0, end: 7 * 3600, score: 6.0)
        let byId = Dictionary(uniqueKeysWithValues: [earlierSegment, segmented, longer].map { ($0.sessionId, $0) })
        XCTAssertEqual(HistoryViewModel.overnightWinner([segmented, longer], entryById: byId)?.sessionId, longer.sessionId)
    }

    /// A scoreless placeholder is the only kind folded away, so a longer
    /// placeholder never takes the row from the scored recording.
    func testAScorelessPlaceholderNeverStandsForAScoredNight() {
        let scored = entry(start: 3600, end: 6 * 3600, score: 6.0)
        let placeholder = entry(start: 0, end: 8 * 3600, score: nil)
        let byId = [scored.sessionId: scored, placeholder.sessionId: placeholder]
        XCTAssertEqual(HistoryViewModel.overnightWinner([placeholder, scored], entryById: byId)?.sessionId, scored.sessionId)
    }

    // MARK: - The night the morning sleep refresh heals

    /// A night paused after ten minutes and resumed archives the paused
    /// segment and the final session under the same start. The sleep refresh
    /// takes the final session, which spans the night; the paused segment's
    /// ten minutes could never take the night's sleep.
    func testTheSleepRefreshTakesTheResumedNightNotItsPausedSegment() {
        let paused = entry(start: 0, end: 600, score: 7.8)
        let resumed = entry(start: 0, end: 8 * 3600, score: 6.2, links: [paused.sessionId])
        let morning = night.addingTimeInterval(9 * 3600)
        XCTAssertEqual(SessionReanalysisCoordinator.todaysOvernightEntry(in: [paused, resumed], now: morning)?.sessionId, resumed.sessionId)
        XCTAssertEqual(SessionReanalysisCoordinator.todaysOvernightEntry(in: [resumed, paused], now: morning)?.sessionId, resumed.sessionId)
    }

    /// The newest night still wins over a longer, older one in the window.
    func testTheSleepRefreshTakesTheNewestNight() {
        let earlier = entry(start: -3 * 3600, end: 5 * 3600)
        let later = entry(start: 0, end: 4 * 3600)
        let morning = night.addingTimeInterval(9 * 3600)
        XCTAssertEqual(SessionReanalysisCoordinator.todaysOvernightEntry(in: [earlier, later], now: morning)?.sessionId, later.sessionId)
        XCTAssertNil(SessionReanalysisCoordinator.todaysOvernightEntry(in: [later], now: night.addingTimeInterval(23 * 3600)))
    }

    // MARK: - The night a recovered recording joins

    /// Recovery merges only into an overnight of the same night of the sleep
    /// schedule, as the archive's own merge does: a recording that starts the
    /// next evening is the next night, however close the spans.
    func testRecoveryJoinsOnlyAnOvernightOfTheSameNight() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SessionOwnershipTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) } // swallow-ok: temporary test folder
        let store = SessionArchive(directory: directory).store
        let evening = try XCTUnwrap(Calendar.current.date(bySettingHour: 23, minute: 0, second: 0, of: night))
        let archived = SessionArchiveEntry(
            sessionId: UUID(), date: evening, endDate: evening.addingTimeInterval(7 * 3600),
            fileHash: "h", filePath: "f", sessionType: .overnight
        )
        XCTAssertTrue(store.sharesNightAnchor(archived, start: evening.addingTimeInterval(5 * 3600)))
        XCTAssertFalse(store.sharesNightAnchor(archived, start: evening.addingTimeInterval(24 * 3600)))
    }

    // MARK: - Absorbing a night's segment

    /// A recovered fragment from early in the night holds none of a later,
    /// scored segment's beats, so it does not absorb it.
    func testAFragmentDoesNotClaimANightItDoesNotSpan() {
        let later = entry(start: 1.75 * 3600, end: 8 * 3600)
        let fragment = DateInterval(start: night, end: night.addingTimeInterval(1.5 * 3600))
        XCTAssertFalse(MorningProcessingService.newSessionMayClaimNight(over: later, newBeatCount: 6_000, newSpan: fragment))
    }

    /// A resumed night re-anchored to its first segment's start spans it.
    func testASessionSpanningTheSegmentClaimsIt() {
        let first = entry(start: 0, end: 4 * 3600)
        let whole = DateInterval(start: night, end: night.addingTimeInterval(8 * 3600))
        XCTAssertTrue(MorningProcessingService.newSessionMayClaimNight(over: first, newBeatCount: 25_000, newSpan: whole))
        XCTAssertFalse(MorningProcessingService.newSessionMayClaimNight(over: first, newBeatCount: 500, newSpan: whole), "under the beat floor")
    }

    /// An entry with no score is not a real overnight; anything may claim it.
    func testAnUnscoredEntryMayBeClaimed() {
        let unscored = entry(start: 5 * 3600, end: 6 * 3600, score: nil)
        let fragment = DateInterval(start: night, end: night.addingTimeInterval(3600))
        XCTAssertTrue(MorningProcessingService.newSessionMayClaimNight(over: unscored, newBeatCount: 0, newSpan: fragment))
    }

    // MARK: - A crashed workout's strap recording

    /// The strap's recording of an evening's overnight is not the afternoon
    /// run's, even though it began within a day of it.
    func testALaterNightsRecordingIsNotTheWorkouts() {
        let lastHeard = night.addingTimeInterval(40 * 60)
        XCTAssertFalse(SessionRecoveryCoordinator.recording(startedAt: night.addingTimeInterval(4.5 * 3600), belongsToWorkoutLastHeardAt: lastHeard))
        XCTAssertTrue(SessionRecoveryCoordinator.recording(startedAt: night.addingTimeInterval(30), belongsToWorkoutLastHeardAt: lastHeard))
        XCTAssertFalse(SessionRecoveryCoordinator.recording(startedAt: nil, belongsToWorkoutLastHeardAt: lastHeard), "no start cannot be placed")
    }

    /// A workout that died before its first sample still takes the strap
    /// recording armed as it started.
    func testAWorkoutThatDiedAtOnceTakesTheRecordingArmedWithIt() {
        XCTAssertTrue(SessionRecoveryCoordinator.recording(startedAt: night.addingTimeInterval(90), belongsToWorkoutLastHeardAt: night))
    }
}

/// The baseline follows the archive whichever path changed it.
@MainActor
final class BaselineArchiveSyncTests: XCTestCase {
    private lazy var directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("BaselineArchiveSyncTests-\(UUID().uuidString)", isDirectory: true)
    private lazy var archive = SessionArchive(directory: directory)
    private lazy var tracker = BaselineTracker(baselineFile: directory.appendingPathComponent("HRVBaseline.json"))

    override func tearDown() async throws {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            // swallow-ok: a test that wrote nothing leaves no directory to remove.
        }
        try await super.tearDown()
    }

    /// A change the baseline already agrees with rebuilds nothing; one it
    /// does not (a night it never took in, here an id the archive does not
    /// hold and the baseline does not either) is in step too.
    func testAnIdNeitherSideHoldsIsInStep() {
        var rebuilds = 0
        let sync = BaselineArchiveSync(archive: archive, baseline: tracker) { rebuilds += 1 }
        XCTAssertFalse(sync.isOutOfStep(UUID()))
        sync.note(UUID())
        sync.settle()
        XCTAssertEqual(rebuilds, 0)
    }

    /// A scored overnight the archive holds and the baseline lacks (a Trash
    /// restore, a recovered night, an iCloud import) is out of step, and the
    /// burst it arrives in rebuilds the baseline once.
    func testAScoredNightTheBaselineLacksRebuildsOnce() throws {
        var night = HRVSession(
            id: UUID(), startDate: Date().addingTimeInterval(-9 * 3600), endDate: Date().addingTimeInterval(-2 * 3600),
            state: .complete, sessionType: .overnight, rrSeries: nil,
            analysisResult: SnapshotFixtures.analysisResult(), artifactFlags: nil
        )
        night.recoveryScore = 7
        _ = try archive.archive(night, skipSameNightMerge: true)
        XCTAssertNotNil(archive.store.entries.first { $0.sessionId == night.id }?.meanRMSSD, "the fixture should be a scored night")
        var rebuilds = 0
        let sync = BaselineArchiveSync(archive: archive, baseline: tracker) { rebuilds += 1 }

        XCTAssertTrue(sync.isOutOfStep(night.id))
        sync.note(night.id)
        sync.note(night.id)
        sync.settle()
        XCTAssertEqual(rebuilds, 1)
    }

    /// A night both sides hold, unchanged, is in step: an ordinary save does
    /// not rebuild the baseline.
    func testAHeldNightTheArchiveStillReadsTheSameIsInStep() throws {
        let night = scoredNight(rmssd: 40)
        _ = try archive.archive(night, skipSameNightMerge: true)
        tracker.rebuildFromSessions([night], sleepSchedule: schedule)
        XCTAssertTrue(tracker.holdsReading(of: night.id), "the fixture should be admitted")

        XCTAssertFalse(BaselineArchiveSync(archive: archive, baseline: tracker) {}.isOutOfStep(night.id))
    }

    /// A reanalysis synced from another device replaces the night under the
    /// same id. The baseline still holds the old reading, so it is out of step
    /// and the burst rebuilds it, rather than scoring on against 40 ms while
    /// History shows 80.
    func testANightReanalysedElsewhereToADifferentRMSSDRebuilds() throws {
        let night = scoredNight(rmssd: 40)
        _ = try archive.archive(night, skipSameNightMerge: true)
        tracker.rebuildFromSessions([night], sleepSchedule: schedule)
        _ = try archive.archive(scoredNight(rmssd: 80, id: night.id, start: night.startDate), skipSameNightMerge: true)
        var rebuilds = 0
        let sync = BaselineArchiveSync(archive: archive, baseline: tracker) { rebuilds += 1 }

        XCTAssertTrue(sync.isOutOfStep(night.id))
        sync.note(night.id)
        sync.settle()
        XCTAssertEqual(rebuilds, 1)
    }

    /// A night reclassified elsewhere as unreliable leaves the baseline: the
    /// held reading is out of step even though its RMSSD did not change.
    func testANightReclassifiedAsUnreliableElsewhereIsOutOfStep() throws {
        let night = scoredNight(rmssd: 40)
        _ = try archive.archive(night, skipSameNightMerge: true)
        tracker.rebuildFromSessions([night], sleepSchedule: schedule)
        var reclassified = night
        reclassified.hrvDataQuality = .insufficient
        _ = try archive.archive(reclassified, skipSameNightMerge: true)

        XCTAssertTrue(BaselineArchiveSync(archive: archive, baseline: tracker) {}.isOutOfStep(night.id))
    }

    private let schedule = SleepSchedule(bedtimeHour: 22, bedtimeMinute: 0, sleepHours: 8.0)

    private func scoredNight(rmssd: Double, id: UUID = UUID(), start: Date? = nil) -> HRVSession {
        let startDate = start ?? Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        let result = HRVAnalysisResult(
            windowStart: 0, windowEnd: 500,
            timeDomain: TimeDomainMetrics(
                meanRR: 60_000.0 / 58, sdnn: 55, rmssd: rmssd, pnn50: 20,
                sdsd: rmssd * 0.9, meanHR: 58, sdHR: 5, triangularIndex: nil
            ),
            frequencyDomain: nil,
            nonlinear: NonlinearMetrics(
                sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5,
                approxEntropy: 1.3, dfaAlpha1: 0.9, dfaAlpha2: nil, dfaAlpha1R2: 0.95
            ),
            ansMetrics: nil, artifactPercentage: 2, cleanBeatCount: 500, analysisDate: startDate
        )
        return HRVSession(
            id: id, startDate: startDate, endDate: startDate.addingTimeInterval(28_800), state: .complete,
            sessionType: .overnight, rrSeries: nil, analysisResult: result,
            artifactFlags: nil, recoveryScore: 7, tags: [], notes: nil,
            importedMetrics: nil, deviceProvenance: nil, sleepStartMs: nil, sleepEndMs: nil
        )
    }
}
