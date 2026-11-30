@testable import Emuqu
import XCTest

/// A night's identity across a time-zone change. `SleepSchedule.nightKey`
/// reads the phone's current zone, so nights recorded in Tokyo and rebuilt
/// with the phone on London time can share a key; the baseline must still
/// hold them as two nights, and a history recorded and rebuilt in one zone
/// must group exactly as `nightKey` groups it.
final class NightIdentityTimeZoneTests: XCTestCase {
    private let schedule = SleepSchedule(bedtimeHour: 22, bedtimeMinute: 0, sleepHours: 8.0)
    private var trackerFiles: [URL] = []
    private var savedTimeZone: TimeZone?

    override func setUp() {
        super.setUp()
        savedTimeZone = NSTimeZone.default
    }

    override func tearDownWithError() throws {
        if let savedTimeZone { NSTimeZone.default = savedTimeZone }
        for url in trackerFiles where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        trackerFiles = []
        try super.tearDownWithError()
    }

    private func zone(_ identifier: String) throws -> TimeZone {
        try XCTUnwrap(TimeZone(identifier: identifier), "\(identifier) is missing from the tz database")
    }

    /// The instant of a wall-clock time in `zone`.
    private func date(_ zone: TimeZone, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let components = DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)
        return try XCTUnwrap(calendar.date(from: components))
    }

    private func makeTracker() -> BaselineTracker {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("HRVBaseline-\(UUID().uuidString).json")
        trackerFiles.append(file)
        return BaselineTracker(baselineFile: file, onBaselineUpdated: nil)
    }

    /// An eight-hour overnight the baseline admits.
    private func night(startingAt start: Date, rmssd: Double = 50) -> HRVSession {
        let timeDomain = TimeDomainMetrics(
            meanRR: 60000.0 / 58.0, sdnn: 55.0, rmssd: rmssd, pnn50: 20.0,
            sdsd: rmssd * 0.9, meanHR: 58.0, sdHR: 5.0, triangularIndex: nil
        )
        let nonlinear = NonlinearMetrics(
            sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5,
            approxEntropy: 1.3, dfaAlpha1: 0.9, dfaAlpha2: nil, dfaAlpha1R2: 0.95
        )
        let result = HRVAnalysisResult(
            windowStart: 0, windowEnd: 500, timeDomain: timeDomain,
            frequencyDomain: nil, nonlinear: nonlinear, ansMetrics: nil,
            artifactPercentage: 2.0, cleanBeatCount: 500, analysisDate: start
        )
        return HRVSession(
            id: UUID(), startDate: start,
            endDate: start.addingTimeInterval(28800), state: .complete,
            sessionType: .overnight, rrSeries: nil, analysisResult: result,
            artifactFlags: nil, recoveryScore: 7.0, tags: [], notes: nil,
            importedMetrics: nil, deviceProvenance: nil, sleepStartMs: nil, sleepEndMs: nil
        )
    }

    /// Two Tokyo nights, 23:20 on March 3 and 22:40 on March 4, share one
    /// key once the phone is on London time (14:20 and 13:40 GMT both fall
    /// in the night that opens at 20:00 GMT on March 3). A rebuild keeps
    /// both, in the stored baseline and in the archive-rebuilt nights, and
    /// the first is a night before the second.
    func testTwoTokyoNightsStayTwoNightsAfterARebuildOnLondonTime() throws {
        let tokyo = try zone("Asia/Tokyo")
        let earlier = try [(2, 28), (3, 1), (3, 2)].map { night(startingAt: try date(tokyo, $0.0, $0.1, 22, 30)) }
        let first = night(startingAt: try date(tokyo, 3, 3, 23, 20), rmssd: 40)
        let second = night(startingAt: try date(tokyo, 3, 4, 22, 40), rmssd: 60)
        let reported = night(startingAt: try date(tokyo, 3, 6, 22, 30))

        NSTimeZone.default = tokyo
        XCTAssertNotEqual(schedule.nightKey(for: first.startDate), schedule.nightKey(for: second.startDate))

        NSTimeZone.default = try zone("Europe/London")
        XCTAssertEqual(
            schedule.nightKey(for: first.startDate), schedule.nightKey(for: second.startDate),
            "the two nights must share a key on London time for this test to cover the collision"
        )
        XCTAssertFalse(schedule.isSameNight(first.startDate, second.startDate))

        let sessions = earlier + [first, second, reported]
        let tracker = makeTracker()
        tracker.rebuildFromSessions(sessions, sleepSchedule: schedule)
        XCTAssertEqual(tracker.daysCollected, 6)
        XCTAssertTrue(tracker.holdsReading(of: first.id))
        XCTAssertTrue(tracker.holdsReading(of: second.id))

        let rebuilt = BaselineTracker.nights(rebuiltFrom: sessions, beforeNightOf: reported, sleepSchedule: schedule)
        XCTAssertEqual(rebuilt.map(\.sessionId), (earlier + [first, second]).map { $0.id as UUID? })
        let stats = try XCTUnwrap(tracker.recoveryBaselineStats(excludingNightOf: second, sleepSchedule: schedule))
        XCTAssertEqual(stats.daysInWindow, 4, "the Tokyo night before the second is a night before it")
    }

    /// A history recorded and rebuilt in one zone groups exactly as
    /// `nightKey` groups it: every pair of starts is one night exactly when
    /// the keys match, a 23:30 start and its 00:30 continuation hold one
    /// slot, and the baseline holds one night per key.
    func testASameZoneHistoryGroupsAsTheNightKeyDoes() throws {
        let tokyo = try zone("Asia/Tokyo")
        NSTimeZone.default = tokyo
        let offsets = [-90, 0, 45, 150, 240, -30, 90, 300, 10, 200]
        var starts: [Date] = []
        for (index, offset) in offsets.enumerated() {
            let bedtime = try date(tokyo, 3, 1 + index, 22, 0)
            starts.append(bedtime.addingTimeInterval(TimeInterval(offset * 60)))
        }
        let split = try date(tokyo, 3, 6, 23, 30)
        let continuation = try date(tokyo, 3, 7, 0, 30)
        starts += [split, continuation]

        for lhs in starts {
            for rhs in starts {
                XCTAssertEqual(
                    schedule.isSameNight(lhs, rhs), schedule.nightKey(for: lhs) == schedule.nightKey(for: rhs),
                    "\(lhs) and \(rhs)"
                )
            }
        }
        XCTAssertTrue(schedule.isSameNight(split, continuation))

        let sessions = starts.map { night(startingAt: $0) }
        let tracker = makeTracker()
        tracker.rebuildFromSessions(sessions, sleepSchedule: schedule)
        XCTAssertEqual(tracker.daysCollected, Set(starts.map { schedule.nightKey(for: $0) }).count)
        XCTAssertEqual(schedule.groupedByNight(starts) { $0 }.count, tracker.daysCollected)
    }

    /// The archive folds a new overnight into an archived one only when both
    /// are one night: two starts under one anchor but 23 h 20 min apart, as
    /// the two Tokyo nights are on London time, are two nights.
    @MainActor
    func testTheArchiveDoesNotFoldANightIntoTheNightBeforeItUnderOneAnchor() throws {
        let london = try zone("Europe/London")
        NSTimeZone.default = london
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NightIdentityTimeZoneTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) } // swallow-ok: temporary test folder
        let store = SessionArchive(directory: directory).store
        let storeSchedule = store.state.mergeSettings.sleepSchedule()
        let anchor = storeSchedule.overnightWindowStart(relativeTo: try date(london, 3, 3, 12, 0))
        let firstStart = anchor.addingTimeInterval(-(5 * 3600 + 40 * 60))
        let secondStart = firstStart.addingTimeInterval(23 * 3600 + 20 * 60)
        XCTAssertEqual(storeSchedule.overnightWindowStart(relativeTo: firstStart), anchor)
        XCTAssertEqual(storeSchedule.overnightWindowStart(relativeTo: secondStart), anchor)
        let archived = SessionArchiveEntry(
            sessionId: UUID(), date: firstStart, endDate: firstStart.addingTimeInterval(8 * 3600),
            fileHash: "h", filePath: "f", sessionType: .overnight
        )
        XCTAssertFalse(store.sharesNightAnchor(archived, start: secondStart))
        XCTAssertTrue(store.sharesNightAnchor(archived, start: firstStart.addingTimeInterval(5 * 3600)))
    }

    /// An AM bedtime: a 23:00 reading before the window opens at 00:00 and a
    /// 03:00 reading are one night, as `overnightWindowStart` holds them.
    func testAPreBedtimeReadingStaysInItsNight() throws {
        let tokyo = try zone("Asia/Tokyo")
        NSTimeZone.default = tokyo
        let owl = SleepSchedule(bedtimeHour: 2, bedtimeMinute: 0, sleepHours: 8.0)
        let beforeWindow = try date(tokyo, 3, 3, 23, 0)
        let afterMidnight = try date(tokyo, 3, 4, 3, 0)
        XCTAssertTrue(owl.isSameNight(beforeWindow, afterMidnight))
        XCTAssertFalse(owl.isNight(of: beforeWindow, beforeNightOf: afterMidnight))
        let nextNight = try date(tokyo, 3, 4, 23, 30)
        XCTAssertTrue(owl.isNight(of: beforeWindow, beforeNightOf: nextNight))
    }
}
