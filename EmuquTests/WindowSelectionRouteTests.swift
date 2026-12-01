@testable import Emuqu
import XCTest

/// A night gets the same recovery window whichever route analyses it: the
/// download from the strap (`DeviceRecordingSession.selectWindow`) and the
/// morning pass over the phone's copy (`MorningProcessingService.selectWindow`)
/// both rank the night's windows against the baseline its score is computed
/// against, the nights before it.
@MainActor
final class WindowSelectionRouteTests: XCTestCase {
    private lazy var directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("WindowSelectionRouteTests-\(UUID().uuidString)", isDirectory: true)

    override func setUp() async throws {
        try await super.setUp()
        isolateFromHostRecordingState()
    }

    override func tearDown() async throws {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            // swallow-ok: a test that archived nothing leaves no directory to remove.
        }
        try await super.tearDown()
    }

    /// The night holds two organized stretches: a first hour at 75 bpm with
    /// wide beat-to-beat swings, then an hour at about 54.5 bpm with narrower
    /// ones. Ranked by RMSSD alone the first wins; ranked against a baseline
    /// of 15 ms at 55 bpm both sit on the score's plateau above baseline and
    /// the second wins on resting heart rate. So the night tells apart a route
    /// that ranks against the baseline from one that does not.
    func testTheStrapDownloadAndTheMorningPassPickTheSameWindow() async throws {
        let collector = RRCollector.withoutCloudAcceptance(polarManager: PolarManager(), archive: SessionArchive(directory: directory))
        let schedule = collector.settingsManager.settings.sleepSchedule
        collector.baselineTracker.rebuildFromSessions(priorNights(), sleepSchedule: schedule)
        let night = twoStretchNight()
        let series = try XCTUnwrap(night.rrSeries)
        let flags = [ArtifactFlags](repeating: .clean, count: series.points.count)

        let strap = try XCTUnwrap(collector.deviceRecording.selectWindow(
            for: night, in: series, flags: flags, sleepStartMs: nil, wakeTimeMs: nil
        )?.recoveryWindow)
        let baseline = try XCTUnwrap(collector.baselineTracker.recoveryBaselineStats(excludingNightOf: night, sleepSchedule: schedule))
        let morningSelection = await MorningProcessingService.selectWindow(
            in: series, flags: flags, sleepResult: noHealthSleep,
            ranking: WindowSelector.Tier1Ranking(baselineStats: baseline, night: night)
        )
        let morning = try XCTUnwrap(morningSelection.result?.recoveryWindow)
        let unranked = try XCTUnwrap(WindowSelector().findBestWindowWithCapacity(in: series, flags: flags)?.recoveryWindow)

        XCTAssertGreaterThan(unranked.meanHR, 70, "without a baseline the wide-swing stretch should win, or this night cannot tell the routes apart")
        XCTAssertLessThan(morning.meanHR, 60, "the morning pass did not rank the windows against the baseline")
        XCTAssertEqual(strap.startMs, morning.startMs, "the strap download picked a different window from the morning pass")
        XCTAssertEqual(strap.endMs, morning.endMs, "the strap download picked a different window from the morning pass")
    }

    /// A night a hundred days old, ranked against a baseline last fed the day
    /// before it. Window A has the higher RMSSD but an elevated heart rate and
    /// scores 15 against that baseline; window B scores about 17. Measured to
    /// the night's own date the baseline is fresh and B wins, as the night's
    /// score is computed; measured to today the baseline is 100 days stale,
    /// the 20-point penalty takes both below zero, both clamp to 0, and the
    /// tie goes to A's higher RMSSD.
    func testAnOldNightRanksItsWindowsAgainstItsOwnDate() throws {
        let nightEnd = Calendar.current.date(byAdding: .day, value: -100, to: Date()) ?? Date()
        let night = HRVSession(
            id: UUID(), startDate: nightEnd.addingTimeInterval(-8 * 3600), endDate: nightEnd, state: .complete,
            sessionType: .overnight, rrSeries: nil, analysisResult: nil, artifactFlags: nil, recoveryScore: nil,
            tags: [], notes: nil, importedMetrics: nil, deviceProvenance: nil, sleepStartMs: nil, sleepEndMs: nil
        )
        let stats = BaselineTracker.RecoveryBaselineStats(
            lnRmssdMean: log(50), lnRmssdSD: 0.2, lnRmssdCV7Day: nil, meanHRBaseline: 55, meanHRSD: 5,
            daysInWindow: 30, lastDataPointDate: nightEnd.addingTimeInterval(-86400)
        )
        let higherRMSSD = rankedBlock(startMs: 0, rmssd: 37.04, meanHR: 70)
        let higherScore = rankedBlock(startMs: 600_000, rmssd: 33, meanHR: 55)
        let ranking = try XCTUnwrap(WindowSelector.Tier1Ranking(baselineStats: stats, night: night))

        let picked = try XCTUnwrap(WindowSelector().buildRecoveryWindow(from: [higherRMSSD, higherScore], ranking: ranking))
        XCTAssertEqual(picked.startMs, higherScore.startMs, "the windows were ranked with a staleness measured to today, not to the night")

        let today = HRVSession(
            id: UUID(), startDate: Date().addingTimeInterval(-8 * 3600), endDate: Date(), state: .complete,
            sessionType: .overnight, rrSeries: nil, analysisResult: nil, artifactFlags: nil, recoveryScore: nil,
            tags: [], notes: nil, importedMetrics: nil, deviceProvenance: nil, sleepStartMs: nil, sleepEndMs: nil
        )
        let measuredToToday = try XCTUnwrap(WindowSelector().buildRecoveryWindow(
            from: [higherRMSSD, higherScore], ranking: WindowSelector.Tier1Ranking(baselineStats: stats, night: today)
        ))
        XCTAssertEqual(measuredToToday.startMs, higherRMSSD.startMs, "a stale baseline should tie the windows at 0, or this night cannot tell the dates apart")
    }

    private func rankedBlock(startMs: Int64, rmssd: Double, meanHR: Double) -> ScoredRecoveryBlock {
        ScoredRecoveryBlock(
            startIndex: Int(startMs / 1000), endIndex: Int(startMs / 1000) + 399, startMs: startMs, endMs: startMs + 300_000,
            artifactRate: 0.01, ectopicRate: 0, meanHR: meanHR, hrCV: 0.03, rmssd: rmssd, sdnn: 50,
            cleanBeatCount: 400, relativePosition: 0.5, cleanRRs: Array(repeating: 60_000 / meanHR, count: 400),
            dfaAlpha1: nil, lfHfRatio: nil
        )
    }

    private var noHealthSleep: MorningProcessingService.SleepPollResult {
        MorningProcessingService.SleepPollResult(
            sleepStartMs: nil, wakeTimeMs: nil, sleepBoundarySource: .recordingBounds, sleepSegments: nil, fetchedSleepData: nil
        )
    }

    /// An hour of 800 ms beats swinging three times the jitter, then an hour
    /// of 1100 ms beats swinging twice it, every beat clean.
    private func twoStretchNight() -> HRVSession {
        var points: [RRPoint] = []
        var elapsed: Int64 = 0
        for (baseRR, scale, count) in [(800, 3, 4500), (1100, 2, 3273)] {
            for index in 0 ..< count {
                let rr = baseRR + scale * jitter(index)
                points.append(RRPoint(t_ms: elapsed, rr_ms: rr))
                elapsed += Int64(rr)
            }
        }
        let series = RRSeries(points: points, sessionId: UUID(), startDate: Date())
        return HRVSession(
            id: series.sessionId, startDate: series.startDate,
            endDate: series.startDate.addingTimeInterval(Double(elapsed) / 1000), state: .complete,
            sessionType: .overnight, rrSeries: series, analysisResult: nil,
            artifactFlags: [ArtifactFlags](repeating: .clean, count: points.count), recoveryScore: nil,
            tags: [], notes: nil, importedMetrics: nil, deviceProvenance: nil, sleepStartMs: nil, sleepEndMs: nil
        )
    }

    /// The sawtooth `WindowSelectionTests` uses: ±20 ms, DFA α1 about 0.93.
    private func jitter(_ index: Int) -> Int {
        ((index * 37 + 17) % 41) - 20
    }

    /// Eight earlier nights around 15 ms RMSSD at 55 bpm.
    private func priorNights() -> [HRVSession] {
        let readings: [(rmssd: Double, meanHR: Double)] = [(14, 54), (15, 55), (16, 56), (15, 55), (14, 54), (16, 56), (15, 55), (15, 55)]
        return readings.enumerated().map { offset, reading in
            priorNight(daysAgo: offset + 2, rmssd: reading.rmssd, meanHR: reading.meanHR)
        }
    }

    private func priorNight(daysAgo: Int, rmssd: Double, meanHR: Double) -> HRVSession {
        let date = Calendar.current.date(byAdding: .day, value: -daysAgo, to: Date()) ?? Date()
        let timeDomain = TimeDomainMetrics(
            meanRR: 60000.0 / meanHR, sdnn: 55.0, rmssd: rmssd, pnn50: 20.0,
            sdsd: rmssd * 0.9, meanHR: meanHR, sdHR: 5.0, triangularIndex: nil
        )
        let nonlinear = NonlinearMetrics(
            sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5,
            approxEntropy: 1.3, dfaAlpha1: 0.9, dfaAlpha2: nil, dfaAlpha1R2: 0.95
        )
        let result = HRVAnalysisResult(
            windowStart: 0, windowEnd: 500, timeDomain: timeDomain,
            frequencyDomain: nil, nonlinear: nonlinear, ansMetrics: nil,
            artifactPercentage: 2.0, cleanBeatCount: 500, analysisDate: date
        )
        return HRVSession(
            id: UUID(), startDate: date, endDate: date.addingTimeInterval(28800), state: .complete,
            sessionType: .overnight, rrSeries: nil, analysisResult: result, artifactFlags: nil,
            recoveryScore: 7.0, tags: [], notes: nil, importedMetrics: nil, deviceProvenance: nil,
            sleepStartMs: nil, sleepEndMs: nil
        )
    }
}
