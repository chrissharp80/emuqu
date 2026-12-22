@testable import Emuqu
import XCTest

/// Tests for the training-load precedence a historical workout is scored by.
///
/// `TrainingLoadPrecedence.stored` picks one number out of up to five, and that number
/// becomes the workout's contribution to CTL, ATL and TSB — so every
/// recommendation the app makes rests on the order below. The order is the
/// entire content of the function, and losing a tier is silent: treadmill
/// walks under-count until TSB sits at ~−2 instead of ~−13.
final class TrainingLoadPrecedenceTests: XCTestCase {
    /// The METs tier is supplied as a sample stream carrying a METs column —
    /// the same shape a real treadmill walk produces — with no stored
    /// `metLoad`, so it is worked out from the rows.
    private func metadata(
        powerTSS: Double? = nil,
        hrTSS: Double? = nil,
        mets: Double? = nil,
        luciaTRIMP: Double? = nil,
        extrapolatedTRIMP: Double? = nil
    ) -> WorkoutMetadata {
        var meta = WorkoutMetadata(sport: .run)
        meta.powerTSS = powerTSS
        meta.hrTSS = hrTSS
        meta.luciaTRIMP = luciaTRIMP
        meta.extrapolatedTRIMP = extrapolatedTRIMP
        if let mets {
            meta.samples = (0 ..< 60).map {
                WorkoutSample(offsetSec: $0 * 30, heartRate: nil, mets: mets)
            }
        }
        return meta
    }

    /// Guard for the fixture itself: the METs tier is only exercised if the
    /// sample stream actually produces a load. A silently-nil fixture would
    /// make every "METs wins" assertion below vacuous.
    func testTheMETsFixtureProducesALoad() throws {
        let load = try XCTUnwrap(metadata(mets: 6).computedMETLoad)
        XCTAssertGreaterThan(load, 0)
    }

    private func picked(_ meta: WorkoutMetadata) -> (value: Double, source: WorkoutMetadata.TrainingLoadSource)? {
        TrainingLoadPrecedence.stored(meta, ftp: .none)
    }

    // MARK: - The order

    /// Power is the best available signal and is HR-independent, so it wins
    /// over everything even when the others are present and larger.
    func testPowerWinsOverEveryOtherSource() throws {
        let result = try XCTUnwrap(picked(metadata(
            powerTSS: 50, hrTSS: 900, mets: 9,
            luciaTRIMP: 900, extrapolatedTRIMP: 900
        )))
        XCTAssertEqual(result.source, .power)
        XCTAssertEqual(result.value, 50)
    }

    func testHeartRateWinsWhenThereIsNoPower() throws {
        let result = try XCTUnwrap(picked(metadata(
            hrTSS: 60, mets: 9, luciaTRIMP: 900, extrapolatedTRIMP: 900
        )))
        XCTAssertEqual(result.source, .hr)
    }

    /// A treadmill walk has no power and often no stored hrTSS; without this
    /// tier it falls through to the HR-Banister fallback, which reads low for
    /// easy-HR walking, and the walk never reaches ATL.
    func testMETLoadWinsWhenThereIsNeitherPowerNorHeartRateTSS() throws {
        let result = try XCTUnwrap(picked(metadata(
            mets: 6, luciaTRIMP: 900, extrapolatedTRIMP: 900
        )))
        XCTAssertEqual(result.source, .mets)
    }

    /// The METs load stored with the rows is the one read, so a copy whose
    /// pedometer rows lost their METs (another device, a training provider)
    /// reads the same load as the device that recorded it.
    func testTheStoredMETLoadIsReadWhenTheRowsLostTheirMETs() throws {
        var meta = metadata(mets: 6)
        let recorded = try XCTUnwrap(meta.computedMETLoad)
        meta.storeMETLoad()
        XCTAssertEqual(meta.metLoad, recorded)
        meta.samples = meta.samples?.map { $0.withoutDistanceAndPace() }
        XCTAssertNil(meta.computedMETLoad, "the premise: the rows no longer give the load")
        XCTAssertEqual(try XCTUnwrap(picked(meta)).value, recorded)
        XCTAssertEqual(try XCTUnwrap(picked(meta)).source, .mets)
    }

    /// A copy holds the readings when no row may be the pedometer's or a row
    /// that may be still carries them; one pulled without them does not.
    func testACopyWithoutThePedometerRowsReadingsIsNotFilled() {
        var meta = metadata(mets: 6)
        meta.pedometerOffsets = []
        XCTAssertTrue(meta.holdsMETLoadReadings)
        meta.pedometerOffsets = [0, 30]
        XCTAssertTrue(meta.holdsMETLoadReadings)
        meta.samples = meta.samples?.map { $0.withoutDistanceAndPace() }
        XCTAssertFalse(meta.holdsMETLoadReadings)
    }

    /// The one-shot fill stores the load the rows give on a saved workout
    /// that has none, and leaves a copy without the pedometer rows' readings
    /// and one already filled alone.
    @MainActor
    func testTheBackfillStoresTheRowsLoadOnceOnACopyThatHoldsThem() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("METLoadBackfill-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = SessionArchive(directory: directory)
        func saved(_ meta: WorkoutMetadata) throws -> UUID {
            var session = HRVSession(startDate: Date(timeIntervalSince1970: 1_790_000_000), sessionType: .workout)
            session.endDate = session.startDate.addingTimeInterval(1_800)
            session.workoutMetadata = meta
            _ = try archive.archive(session)
            return session.id
        }
        var held = metadata(mets: 6)
        held.pedometerOffsets = []
        var pulled = metadata(mets: 6)
        pulled.pedometerOffsets = [0]
        pulled.samples = pulled.samples?.map { $0.withoutDistanceAndPace() }
        let (heldId, pulledId) = (try saved(held), try saved(pulled))

        XCTAssertEqual(WorkoutMETLoadBackfill.fill(heldId, in: archive), .filled)
        XCTAssertEqual(archive.retrieveOrLog(heldId)?.workoutMetadata?.metLoad, held.computedMETLoad)
        XCTAssertEqual(WorkoutMETLoadBackfill.fill(heldId, in: archive), .unchanged, "filled once")
        XCTAssertEqual(WorkoutMETLoadBackfill.fill(pulledId, in: archive), .unchanged)
        XCTAssertNil(archive.retrieveOrLog(pulledId)?.workoutMetadata?.metLoad)
    }

    func testBanisterWinsOverRouteHistory() throws {
        let result = try XCTUnwrap(picked(metadata(luciaTRIMP: 30, extrapolatedTRIMP: 900)))
        XCTAssertEqual(result.source, .banister)
    }

    /// Route history is the last resort: it is an estimate from prior runs of
    /// the same route, used when the strap dropped entirely.
    func testRouteHistoryIsTheLastResort() throws {
        let result = try XCTUnwrap(picked(metadata(extrapolatedTRIMP: 25)))
        XCTAssertEqual(result.source, .routeHistory)
        XCTAssertEqual(result.value, 25)
    }

    /// Stated as one property rather than five pairs, so the order cannot be
    /// permuted without a failure naming the pair that moved.
    func testTheFullOrderHoldsForEveryPair() throws {
        let tiers: [(WorkoutMetadata.TrainingLoadSource, (Double) -> WorkoutMetadata)] = [
            (.power, { self.metadata(powerTSS: $0) }),
            (.hr, { self.metadata(hrTSS: $0) }),
            (.mets, { _ in self.metadata(mets: 6) }),
            (.banister, { self.metadata(luciaTRIMP: $0) }),
            (.routeHistory, { self.metadata(extrapolatedTRIMP: $0) })
        ]
        for (betterIndex, better) in tiers.enumerated() {
            for worse in tiers[(betterIndex + 1)...] {
                var meta = better.1(10)
                let worseMeta = worse.1(900)
                meta.powerTSS = meta.powerTSS ?? worseMeta.powerTSS
                meta.hrTSS = meta.hrTSS ?? worseMeta.hrTSS
                meta.samples = meta.samples ?? worseMeta.samples
                meta.luciaTRIMP = meta.luciaTRIMP ?? worseMeta.luciaTRIMP
                meta.extrapolatedTRIMP = meta.extrapolatedTRIMP ?? worseMeta.extrapolatedTRIMP
                let result = try XCTUnwrap(picked(meta))
                XCTAssertEqual(
                    result.source, better.0,
                    "\(better.0.rawValue) must outrank \(worse.0.rawValue)"
                )
            }
        }
    }

    // MARK: - A strap dropout on a known route

    private func dropout(luciaTRIMP: Double, hrTSS: Double?, confidence: Double) -> WorkoutMetadata {
        var meta = metadata(hrTSS: hrTSS, luciaTRIMP: luciaTRIMP, extrapolatedTRIMP: 80)
        meta.extrapolationConfidence = confidence
        return meta
    }

    /// The case the route estimate was built for: recorded TRIMP 2, estimate
    /// 80 from prior runs. CTL/ATL used the 2 because every HR-derived tier
    /// outranked the estimate.
    func testARouteEstimateReplacesAStrapDropoutsHeartRateLoad() throws {
        let result = try XCTUnwrap(picked(dropout(luciaTRIMP: 2, hrTSS: 3, confidence: 0.7)))
        XCTAssertEqual(result.source, .routeHistory)
        XCTAssertEqual(result.value, 80)
    }

    /// An easy day on a familiar route is not a dropout: a recorded load at
    /// over half the estimate keeps its own value.
    func testAnEasyDayKeepsItsRecordedLoad() throws {
        let result = try XCTUnwrap(picked(dropout(luciaTRIMP: 50, hrTSS: 45, confidence: 0.7)))
        XCTAssertEqual(result.source, .hr)
    }

    /// With no prior run of the route the estimate is today's own ratio
    /// scaled up — no evidence of a dropout, so it never replaces HR.
    func testAnEstimateWithoutPriorRunsNeverReplacesHeartRate() throws {
        let result = try XCTUnwrap(picked(dropout(luciaTRIMP: 2, hrTSS: 3, confidence: 0.4)))
        XCTAssertEqual(result.source, .hr)
    }

    func testPowerStillOutranksARouteEstimate() throws {
        var meta = dropout(luciaTRIMP: 2, hrTSS: 3, confidence: 0.7)
        meta.powerTSS = 70
        XCTAssertEqual(try XCTUnwrap(picked(meta)).source, .power)
    }

    // MARK: - Power TSS over moving time

    /// A 60-minute ride with a 30-minute café stop at IF 0.8 was stored as
    /// 96 TSS (90 wall-clock minutes); TSS counts the 60 moving minutes: 64.
    func testPowerTSSCountsMovingTimeNotPausedTime() throws {
        var meta = metadata(powerTSS: 96)
        meta.intensityFactor = 0.8
        meta.samples = (0 ... 3_600).map { WorkoutSample(offsetSec: $0, powerWatts: 200) }
        let result = try XCTUnwrap(picked(meta))
        XCTAssertEqual(result.source, .power)
        XCTAssertEqual(result.value, 64, accuracy: 1e-9)
    }

    /// Without the per-second samples there is no moving time to re-derive
    /// from, so the stored figure stands.
    func testStoredPowerTSSStandsWithoutSamples() throws {
        var meta = metadata(powerTSS: 96)
        meta.intensityFactor = 0.8
        XCTAssertEqual(try XCTUnwrap(picked(meta)).value, 96)
    }

    // MARK: - What does not count as a load

    /// Zero is not a load, it is an absent one. Treating it as present would
    /// stop a real lower-tier value being used and credit the workout nothing.
    func testAZeroValueFallsThroughToTheNextTier() throws {
        let result = try XCTUnwrap(picked(metadata(powerTSS: 0, hrTSS: 70)))
        XCTAssertEqual(result.source, .hr)
    }

    /// Same for a negative, which can only be corrupt data.
    func testANegativeValueFallsThroughToTheNextTier() throws {
        let result = try XCTUnwrap(picked(metadata(powerTSS: -5, hrTSS: 70)))
        XCTAssertEqual(result.source, .hr)
    }

    /// A workout with nothing to go on contributes no load, rather than a
    /// fabricated zero that would look like a real easy session.
    func testAWorkoutWithNoLoadAtAllYieldsNothing() {
        XCTAssertNil(picked(metadata()))
        XCTAssertNil(picked(metadata(powerTSS: 0, hrTSS: 0, luciaTRIMP: 0, extrapolatedTRIMP: 0)))
    }

    // MARK: - Power TSS derived from today's FTP

    /// A run stored with NP but no power TSS: it finalized before any FTP was
    /// known. 60 moving minutes at NP 230 against a 250 W FTP.
    private func npOnlyRun() -> WorkoutMetadata {
        var meta = metadata(hrTSS: 55)
        meta.normalizedPowerWatts = 230
        meta.samples = (0 ... 3_600).map { WorkoutSample(offsetSec: $0, powerWatts: 230) }
        return meta
    }

    /// The workout's own row showed 84.6 power TSS once an FTP existed, while
    /// ATL/CTL kept scoring it by heart rate (55). Both now read the power TSS.
    func testReadTimePowerTSSReachesTheLoadOnceAnFTPExists() throws {
        let result = try XCTUnwrap(TrainingLoadPrecedence.stored(npOnlyRun(), ftp: .init(running: 250, cycling: nil)))
        XCTAssertEqual(result.source, .power)
        XCTAssertEqual(result.value, (230.0 / 250.0) * (230.0 / 250.0) * 100, accuracy: 1e-6)
    }

    func testWithoutAnFTPTheHeartRateLoadStands() throws {
        XCTAssertEqual(try XCTUnwrap(picked(npOnlyRun())).source, .hr)
    }

    /// A cycling FTP says nothing about running power.
    func testReadTimePowerTSSUsesTheSportsOwnFTP() throws {
        let result = try XCTUnwrap(TrainingLoadPrecedence.stored(npOnlyRun(), ftp: .init(running: nil, cycling: 250)))
        XCTAssertEqual(result.source, .hr)
    }

    /// The finalize-time figure carries the FTP of that day and wins.
    func testStoredPowerTSSWinsOverTheReadTimeFigure() throws {
        var meta = npOnlyRun()
        meta.powerTSS = 70
        let result = try XCTUnwrap(TrainingLoadPrecedence.stored(meta, ftp: .init(running: 250, cycling: nil)))
        XCTAssertEqual(result.value, 70)
    }

    /// A workout whose file cannot be read still counts toward the load,
    /// from its index entry's span and mean heart rate, instead of dropping
    /// out of the load frozen into the night's score.
    func testAnUnreadableWorkoutIsCountedFromItsIndexEntry() throws {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let entry = SessionArchiveEntry(
            sessionId: UUID(), date: start, endDate: start.addingTimeInterval(45 * 60),
            fileHash: "", filePath: "", meanHR: 142, sessionType: .workout
        )
        let summary = try XCTUnwrap(HealthKitManager.WorkoutSummary.summaryFromIndex(entry))
        XCTAssertEqual(summary.durationMinutes, 45, accuracy: 0.01)
        XCTAssertEqual(summary.averageHR, 142)
    }

    /// Without a span or heart rate there is nothing to count from.
    func testAnIndexEntryWithoutHeartRateIsNotGuessedAt() {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let entry = SessionArchiveEntry(
            sessionId: UUID(), date: start, endDate: start.addingTimeInterval(45 * 60),
            fileHash: "", filePath: "", sessionType: .workout
        )
        XCTAssertNil(HealthKitManager.WorkoutSummary.summaryFromIndex(entry))
    }

    /// Apple Health's copy of a workout wins over the rough estimate the app
    /// counts from an unreadable file's index entry; with no Health copy the
    /// estimate stays.
    func testAHealthCopyWinsOverAnIndexEstimate() throws {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let entry = SessionArchiveEntry(
            sessionId: UUID(), date: start, endDate: start.addingTimeInterval(45 * 60),
            fileHash: "", filePath: "", meanHR: 142, sessionType: .workout
        )
        let estimate = try XCTUnwrap(HealthKitManager.WorkoutSummary.summaryFromIndex(entry))
        let health = HealthKitManager.WorkoutSummary(
            date: start, type: .running, durationMinutes: 45, caloriesBurned: 500, averageHR: 150, maxHR: 171
        )

        let merged = TrainingHealthQueries.mergeArchiveAuthoritative(archive: [estimate], healthKit: [health])
        XCTAssertEqual(merged.map(\.averageHR), [150])

        let alone = TrainingHealthQueries.mergeArchiveAuthoritative(archive: [estimate], healthKit: [])
        XCTAssertEqual(alone.map(\.averageHR), [142])
    }

    /// A short walk Apple detected inside a long run is not Health's copy of
    /// the run, so the run's estimate stays and the walk is not added.
    func testAWalkInsideARunDoesNotReplaceTheRunsEstimate() throws {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let entry = SessionArchiveEntry(
            sessionId: UUID(), date: start, endDate: start.addingTimeInterval(60 * 60),
            fileHash: "", filePath: "", meanHR: 148, sessionType: .workout
        )
        let estimate = try XCTUnwrap(HealthKitManager.WorkoutSummary.summaryFromIndex(entry))
        let walk = HealthKitManager.WorkoutSummary(
            date: start.addingTimeInterval(20 * 60), type: .walking, durationMinutes: 10,
            caloriesBurned: 40, averageHR: 110, maxHR: 120
        )

        let merged = TrainingHealthQueries.mergeArchiveAuthoritative(archive: [estimate], healthKit: [walk])
        XCTAssertEqual(merged.map(\.averageHR), [148])
    }

    /// A strap recording started part-way through a longer Apple Watch run
    /// covers only part of it, so the whole run counts, not the part.
    func testAStrapRecordingInsideALongerHealthRunCountsTheWholeRun() {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let strap = HealthKitManager.WorkoutSummary(
            date: start.addingTimeInterval(40 * 60), type: .running, durationMinutes: 20,
            caloriesBurned: 200, averageHR: 160, maxHR: 175
        )
        let watchRun = HealthKitManager.WorkoutSummary(
            date: start, type: .running, durationMinutes: 60, caloriesBurned: 600, averageHR: 150, maxHR: 176
        )

        let merged = TrainingHealthQueries.mergeArchiveAuthoritative(archive: [strap], healthKit: [watchRun])
        XCTAssertEqual(merged.map(\.durationMinutes), [60])

        let sameRun = HealthKitManager.WorkoutSummary(
            date: start.addingTimeInterval(38 * 60), type: .running, durationMinutes: 23,
            caloriesBurned: 210, averageHR: 155, maxHR: 174
        )
        let kept = TrainingHealthQueries.mergeArchiveAuthoritative(archive: [strap], healthKit: [sameRun])
        XCTAssertEqual(kept.map(\.averageHR), [160], "Health's copy of the strap's own session never replaces it")
    }

    /// The load and heat queries read only other sources' workouts: Emuqu's
    /// own export is a copy of an archive session, kept in Health after the
    /// session is trashed or trimmed, and the archive is authoritative for it.
    func testTheLoadReadsOnlyOtherSourcesWorkouts() throws {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let predicate = TrainingHealthQueries.otherSourcesWorkoutPredicate(from: start, to: start.addingTimeInterval(86_400))
        let compound = try XCTUnwrap(predicate as? NSCompoundPredicate)
        XCTAssertEqual(compound.compoundPredicateType, .and)
        let parts = try XCTUnwrap(compound.subpredicates as? [NSPredicate])
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual((parts.last as? NSCompoundPredicate)?.compoundPredicateType, .not, "Emuqu's own workouts are not excluded")
    }
}
