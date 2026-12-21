@testable import Emuqu
import XCTest

/// A saved night's vitals snapshot is completed from Apple Health without any
/// screen open (`VitalsBackfillCoordinator`), and Flo's latest-vitals reader
/// completes a partial snapshot by the same rule
/// (`VitalsNamespace.completedVitalsRecord`). Stored values are kept, missing
/// fields are filled, and the frozen score is never touched.
@MainActor
final class VitalsBackfillTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("VitalsBackfillTests-\(UUID().uuidString)", isDirectory: true)

    override func tearDown() {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            // swallow-ok: a test that archived nothing leaves no directory to remove.
        }
        super.tearDown()
    }

    // MARK: - Fixtures

    /// Every field present, each different from the stored values below.
    private let health = RecoveryVitals(
        respiratoryRate: 18, respiratoryRateBaseline: 15, oxygenSaturation: 96, oxygenSaturationMin: 92,
        wristTemperature: 0.3, wristTemperatureBaseline: 0.1, restingHeartRate: 65
    )

    /// Respiratory rate and sleep HR saved at acceptance, nothing else.
    private let partial = RecoveryVitals(
        respiratoryRate: 14, respiratoryRateBaseline: nil, oxygenSaturation: nil, oxygenSaturationMin: nil,
        wristTemperature: nil, wristTemperatureBaseline: nil, restingHeartRate: 52
    )

    private func result(meanHR: Double) -> HRVAnalysisResult {
        HRVAnalysisResult(
            windowStart: 0, windowEnd: 400,
            timeDomain: TimeDomainMetrics(
                meanRR: 60000 / meanHR, sdnn: 50, rmssd: 45, pnn50: 20, sdsd: 40, meanHR: meanHR, sdHR: 3, triangularIndex: nil
            ),
            frequencyDomain: nil,
            nonlinear: NonlinearMetrics(
                sd1: 30, sd2: 60, sd1Sd2Ratio: 0.5, sampleEntropy: 1.5, approxEntropy: 1.3,
                dfaAlpha1: 0.85, dfaAlpha2: nil, dfaAlpha1R2: 0.95
            ),
            ansMetrics: nil, artifactPercentage: 1, cleanBeatCount: 400, analysisDate: Date()
        )
    }

    private func breakdown() -> RecoveryScoreCalculator.ScoreBreakdown {
        RecoveryScoreCalculator.calculateWithBreakdown(
            RecoveryScoreCalculator.ScoreInputs(
                hrvReadiness: nil, rmssd: 45, meanHR: 52, dfaAlpha1: 0.85, baselineStats: nil,
                sleepData: nil, vitals: partial, typicalSleepHours: 7.5
            ),
            trainingContext: nil,
            config: RecoveryScoreCalculator.ScoringConfiguration(
                enableTrainingLoadIntegration: false, isOnTrainingBreak: false,
                enableSleepIntegration: false, penalizeMissingSleep: false, userAge: 40
            ),
            referenceDate: Date()
        ).scoredForTest
    }

    /// An accepted overnight session that ended `daysAgo` days ago, scored,
    /// with `vitals` as its stored snapshot.
    private func night(
        endedDaysAgo daysAgo: Double, vitals: RecoveryVitals?, withBreakdown: Bool = true,
        type: SessionType = .overnight
    ) -> HRVSession {
        let end = Date().addingTimeInterval(-daysAgo * 86400)
        var session = HRVSession(
            id: UUID(), startDate: end.addingTimeInterval(-8 * 3600), endDate: end, state: .complete,
            sessionType: type, rrSeries: nil, analysisResult: result(meanHR: 52), artifactFlags: nil
        )
        session.hrvDataQuality = .good
        session.vitalsSnapshot = vitals
        session.recoveryScore = 7.4
        session.frozenReadiness = 61
        if withBreakdown { session.scoreBreakdown = breakdown() }
        return session
    }

    private func archived(_ sessions: HRVSession..., in archive: SessionArchive) throws {
        for session in sessions { _ = try archive.archive(session, skipSameNightMerge: true) }
    }

    private func coordinator(
        _ archive: SessionArchive, healthKit: MockHealthKitService, awaitingReview: Set<UUID> = []
    ) -> VitalsBackfillCoordinator {
        VitalsBackfillCoordinator(
            archive: archive, healthKit: healthKit, healthObservation: HealthObservation(),
            isAwaitingReview: { awaitingReview.contains($0) }
        )
    }

    private func encoded(_ breakdown: RecoveryScoreCalculator.ScoreBreakdown?) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(breakdown)
    }

    // MARK: - The coordinator

    /// A partial snapshot keeps every stored value, takes the fields it
    /// lacked, and the score, breakdown (with its scoring version) and frozen
    /// readiness stay as stored.
    func testAPartialSnapshotKeepsStoredValuesAndFillsTheRest() async throws {
        let archive = SessionArchive(directory: directory)
        let saved = night(endedDaysAgo: 1, vitals: partial)
        try archived(saved, in: archive)
        let healthKit = MockHealthKitService()
        healthKit.recoveryVitals = health

        let written = await coordinator(archive, healthKit: healthKit).fill(saved.id)

        XCTAssertTrue(written)
        let stored = try XCTUnwrap(archive.retrieve(saved.id))
        let vitals = try XCTUnwrap(stored.vitalsSnapshot)
        XCTAssertEqual(vitals.respiratoryRate, 14, "a stored value was replaced")
        XCTAssertEqual(vitals.restingHeartRate, 52, "the stored sleep HR was replaced")
        XCTAssertEqual(vitals.respiratoryRateBaseline, 15)
        XCTAssertEqual(vitals.oxygenSaturation, 96)
        XCTAssertEqual(vitals.oxygenSaturationMin, 92)
        XCTAssertEqual(vitals.wristTemperature, 0.3)
        XCTAssertEqual(vitals.wristTemperatureBaseline, 0.1)
        XCTAssertEqual(stored.recoveryScore, saved.recoveryScore)
        XCTAssertEqual(stored.frozenReadiness, saved.frozenReadiness)
        XCTAssertEqual(try encoded(stored.scoreBreakdown), try encoded(saved.scoreBreakdown), "the frozen breakdown changed")
        XCTAssertEqual(stored.scoreBreakdown?.scoringVersion, saved.scoreBreakdown?.scoringVersion)
    }

    /// A missing sleep HR is filled with the strap's analysis-window mean HR,
    /// not Apple Health's daytime resting HR.
    func testAMissingSleepHeartRateIsFilledWithTheStrapsNotHealths() async throws {
        let archive = SessionArchive(directory: directory)
        let saved = night(endedDaysAgo: 1, vitals: nil)
        try archived(saved, in: archive)
        let healthKit = MockHealthKitService()
        healthKit.recoveryVitals = health

        await coordinator(archive, healthKit: healthKit).fill(saved.id)

        XCTAssertEqual(try archive.retrieve(saved.id)?.vitalsSnapshot?.restingHeartRate, 52)
    }

    /// Under a frozen score with no stored breakdown the snapshot is the only
    /// record of whether the SpO₂ penalty applied, so SpO₂ is not filled.
    func testSpO2IsNotFilledUnderAScoreWithNoBreakdown() async throws {
        let archive = SessionArchive(directory: directory)
        let saved = night(endedDaysAgo: 1, vitals: partial, withBreakdown: false)
        try archived(saved, in: archive)
        let healthKit = MockHealthKitService()
        healthKit.recoveryVitals = health

        await coordinator(archive, healthKit: healthKit).fill(saved.id)

        let vitals = try XCTUnwrap(archive.retrieve(saved.id)?.vitalsSnapshot)
        XCTAssertNil(vitals.oxygenSaturation)
        XCTAssertNil(vitals.oxygenSaturationMin)
        XCTAssertEqual(vitals.wristTemperature, 0.3)
    }

    /// A snapshot with nothing left to fill reads nothing from Health and is
    /// not written.
    func testACompleteSnapshotReadsNoHealthAndIsNotWritten() async throws {
        let archive = SessionArchive(directory: directory)
        let saved = night(endedDaysAgo: 1, vitals: health)
        try archived(saved, in: archive)
        let healthKit = MockHealthKitService()
        healthKit.recoveryVitals = partial

        let written = await coordinator(archive, healthKit: healthKit).fill(saved.id)

        XCTAssertFalse(written)
        XCTAssertEqual(healthKit.recoveryVitalsFetchCount, 0)
        XCTAssertEqual(try archive.retrieve(saved.id)?.vitalsSnapshot, health)
    }

    /// A Health read that adds nothing the snapshot lacks writes nothing.
    func testAReadThatAddsNothingWritesNothing() async throws {
        let archive = SessionArchive(directory: directory)
        let saved = night(endedDaysAgo: 1, vitals: partial)
        try archived(saved, in: archive)
        let healthKit = MockHealthKitService()
        healthKit.recoveryVitals = RecoveryVitals(
            respiratoryRate: 19, respiratoryRateBaseline: nil, oxygenSaturation: nil, oxygenSaturationMin: nil,
            wristTemperature: nil, wristTemperatureBaseline: nil, restingHeartRate: 70
        )

        let written = await coordinator(archive, healthKit: healthKit).fill(saved.id)

        XCTAssertFalse(written)
        XCTAssertEqual(try archive.retrieve(saved.id)?.vitalsSnapshot, partial)
    }

    /// The pass that runs on Health's vitals deliveries and on foreground
    /// fills the recent overnight sessions only: not an older night, not a
    /// nap, not the night on the review card.
    func testTheRecentPassFillsRecentNightsOnly() async throws {
        let archive = SessionArchive(directory: directory)
        let recent = night(endedDaysAgo: 2, vitals: partial)
        let old = night(endedDaysAgo: 10, vitals: partial)
        let nap = night(endedDaysAgo: 1, vitals: partial, type: .nap)
        let reviewing = night(endedDaysAgo: 0.2, vitals: partial)
        try archived(recent, old, nap, reviewing, in: archive)
        let healthKit = MockHealthKitService()
        healthKit.recoveryVitals = health

        let written = await coordinator(archive, healthKit: healthKit, awaitingReview: [reviewing.id]).fillRecentNights()

        XCTAssertEqual(written, 1)
        XCTAssertEqual(try archive.retrieve(recent.id)?.vitalsSnapshot?.wristTemperature, 0.3)
        XCTAssertEqual(try archive.retrieve(old.id)?.vitalsSnapshot, partial)
        XCTAssertEqual(try archive.retrieve(nap.id)?.vitalsSnapshot, partial)
        XCTAssertEqual(try archive.retrieve(reviewing.id)?.vitalsSnapshot, partial)
    }

    /// The resting HR's source goes with the resting HR the merge keeps: the
    /// stored one's when the snapshot held one, the fresh one's when it
    /// filled the gap.
    func testTheMergeKeepsTheRestingHeartRatesSourceWithItsValue() {
        var fresh = health
        fresh.restingHeartRateSource = .appleResting
        var stored = partial
        stored.restingHeartRateSource = .strapSleep
        XCTAssertEqual(RecoveryVitalsBackfill.merge(fresh: fresh, into: night(endedDaysAgo: 1, vitals: stored)).restingHeartRateSource, .strapSleep)

        let noRestingHR = RecoveryVitals(
            respiratoryRate: 14, respiratoryRateBaseline: nil, oxygenSaturation: nil, oxygenSaturationMin: nil,
            wristTemperature: nil, wristTemperatureBaseline: nil, restingHeartRate: nil
        )
        let filled = RecoveryVitalsBackfill.merge(fresh: fresh, into: night(endedDaysAgo: 1, vitals: noRestingHR))
        XCTAssertEqual(filled.restingHeartRate, 65)
        XCTAssertEqual(filled.restingHeartRateSource, .appleResting, "the filled resting HR lost its source")
    }

    /// An accepted night is filled from what Health holds at acceptance,
    /// with no wait before the read.
    func testAnAcceptedNightIsFilledAtAcceptance() async throws {
        let archive = SessionArchive(directory: directory)
        let saved = night(endedDaysAgo: 0.1, vitals: partial)
        try archived(saved, in: archive)
        let healthKit = MockHealthKitService()
        healthKit.recoveryVitals = health

        await coordinator(archive, healthKit: healthKit).fillAcceptedNight(saved.id)

        XCTAssertEqual(try archive.retrieve(saved.id)?.vitalsSnapshot?.oxygenSaturation, 96)
    }

    // MARK: - Flo's latest-vitals reader

    private func double(_ value: FactValue, _ key: String) -> Double? {
        guard case .record(let fields) = value, case .double(let number)? = fields[key] else { return nil }
        return number
    }

    private func string(_ value: FactValue, _ key: String) -> String? {
        guard case .record(let fields) = value, case .string(let text)? = fields[key] else { return nil }
        return text
    }

    /// A partial snapshot is completed from Health, as an empty one is: the
    /// stored values stand, the missing ones are read live, and the record
    /// says some of it is live.
    func testFloCompletesAPartialSnapshotFromHealth() async {
        let session = night(endedDaysAgo: 1, vitals: partial)
        let fetches = FetchCount()
        let reading = health

        let record = await VitalsNamespace.completedVitalsRecord(for: session) { _ in
            await fetches.add()
            return reading
        }

        let count = await fetches.value
        XCTAssertEqual(count, 1)
        XCTAssertEqual(double(record, "respiratory_rate_bpm"), 14, "a stored value was replaced")
        XCTAssertEqual(double(record, "resting_heart_rate_bpm"), 52)
        XCTAssertEqual(double(record, "oxygen_saturation_percent"), 96, "a missing field was reported absent")
        XCTAssertEqual(double(record, "wrist_temperature_deviation_c") ?? 0, 0.2, accuracy: 1e-9)
        XCTAssertEqual(string(record, "data_source"), "live_healthkit_pending_acceptance")
    }

    /// A snapshot with nothing left to fill is read as stored, without Health.
    func testFloReadsACompleteSnapshotWithoutHealth() async {
        let session = night(endedDaysAgo: 1, vitals: health)
        let fetches = FetchCount()

        let record = await VitalsNamespace.completedVitalsRecord(for: session) { _ in
            await fetches.add()
            return RecoveryVitals(
                respiratoryRate: 1, respiratoryRateBaseline: 1, oxygenSaturation: 1, oxygenSaturationMin: 1,
                wristTemperature: 1, wristTemperatureBaseline: 1, restingHeartRate: 1
            )
        }

        let count = await fetches.value
        XCTAssertEqual(count, 0)
        XCTAssertEqual(double(record, "respiratory_rate_bpm"), 18)
        XCTAssertNil(string(record, "data_source"))
    }

    /// Health with nothing to add leaves a partial snapshot as stored, not
    /// marked live.
    func testFloKeepsAPartialSnapshotWhenHealthHasNothing() async {
        let session = night(endedDaysAgo: 1, vitals: partial)
        let empty = RecoveryVitals(
            respiratoryRate: nil, respiratoryRateBaseline: nil, oxygenSaturation: nil, oxygenSaturationMin: nil,
            wristTemperature: nil, wristTemperatureBaseline: nil, restingHeartRate: nil
        )

        let record = await VitalsNamespace.completedVitalsRecord(for: session) { _ in empty }

        XCTAssertEqual(double(record, "respiratory_rate_bpm"), 14)
        XCTAssertNil(double(record, "oxygen_saturation_percent"))
        XCTAssertNil(string(record, "data_source"))
    }

    /// With no stored snapshot, a live read that does not finish in time is
    /// unanswered, not "no vitals".
    func testFloSaysALiveVitalsReadThatTimedOutWasNotAnswered() async {
        let session = night(endedDaysAgo: 1, vitals: nil)
        let reading = health

        let record = await VitalsNamespace.completedVitalsRecord(for: session, timeout: AssistantTimeout(seconds: 0.05)) { _ in
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                // swallow-ok: the read only has to outlast the timeout.
            }
            return reading
        }

        guard case let .missing(reason, _) = record else { return XCTFail("expected missing, got \(record)") }
        XCTAssertEqual(reason, .notYetComputed)
    }
}

/// Counts the live reads a resolver makes from its `@Sendable` closure.
private actor FetchCount {
    private(set) var value = 0
    func add() { value += 1 }
}
