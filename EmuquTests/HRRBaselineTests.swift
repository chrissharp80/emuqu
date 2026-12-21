@testable import Emuqu
import XCTest

/// Heart-rate recovery kept from both references, the heart rate at Stop and
/// the workout's peak, and shown from the one Settings asks for
/// (`UserSettings.hrrFromPeak`). A workout stored before the peak was kept
/// shows its drops from Stop whatever Settings says. Only readings shown from
/// Stop are graded against the conventional bands.
@MainActor
final class HRRBaselineTests: XCTestCase {
    /// Readings as the capture returns them, measured from a rate at Stop of 150.
    private let captured = [
        HRRSample(offsetSec: 60, hr: 128, drop: 22, peakHR: 150, provenance: .strap),
        HRRSample(offsetSec: 120, hr: 112, drop: 38, peakHR: 150, provenance: .strap)
    ]

    /// The captured readings as a workout stores them: both references kept.
    private var stored: [HRRSample] {
        captured.measured(from: HRRReference(stopHR: 150, peakHR: 172, fromWatch: false))
    }

    private func rows(_ heartRates: [Int?]) -> [WorkoutSample] {
        heartRates.enumerated().map { WorkoutSample(offsetSec: $0.offset, heartRate: $0.element) }
    }

    private func workout(hrr: [HRRSample], startedDaysAgo daysAgo: Double = 0) -> HRVSession {
        var session = HRVSession(startDate: Date().addingTimeInterval(-daysAgo * 86_400), sessionType: .workout)
        var metadata = WorkoutMetadata(sport: .run)
        metadata.samples = rows([120, 172, 150])
        metadata.hrrSamples = hrr
        session.workoutMetadata = metadata
        session.endDate = session.startDate.addingTimeInterval(1_800)
        session.state = .complete
        return session
    }

    // MARK: - Stored readings

    /// Every reading keeps its drop from Stop and the workout's peak.
    func testAWorkoutKeepsBothReferences() {
        XCTAssertEqual(stored.map(\.drop), [22, 38], "the stored drop is what every build reads: from Stop")
        XCTAssertEqual(stored.map(\.peakHR), [150, 150])
        XCTAssertEqual(stored.map(\.sessionPeakHR), [172, 172])
        XCTAssertEqual(stored.map { $0.drop(from: .peak) }, [44, 60])
    }

    /// Which reference is shown is not stored: the encoded reading holds
    /// both numbers and no choice.
    func testTheShownReferenceIsNotStored() throws {
        let fromPeak = stored.shown(from: .peak)[0]
        let decoded = try JSONDecoder().decode(HRRSample.self, from: JSONEncoder().encode(fromPeak))
        XCTAssertEqual(decoded.sessionPeakHR, 172)
        XCTAssertEqual(decoded.measuredFrom, .stop)
        XCTAssertEqual([decoded].shown(from: .peak).first?.shownDrop, 44)
    }

    /// The toggle switches what a workout that kept its peak shows, both ways.
    func testTheToggleSwitchesTheShownDrop() {
        let fromStop = stored.shown(from: .stop)
        XCTAssertEqual(fromStop.map(\.shownDrop), [22, 38])
        XCTAssertEqual(fromStop.measuredFrom, .stop)
        let fromPeak = stored.shown(from: .peak)
        XCTAssertEqual(fromPeak.map(\.shownDrop), [44, 60])
        XCTAssertEqual(fromPeak.map(\.referenceHR), [172, 172])
        XCTAssertEqual(fromPeak.measuredFrom, .peak)
    }

    /// A reading stored before the peak was kept stays on Stop with the peak
    /// asked for: its drop is not worked out again from other data.
    func testAReadingStoredBeforeThePeakWasKeptStaysOnStop() throws {
        let json = #"{"offsetSec":60,"hr":128,"drop":22,"peakHR":150,"provenance":"strap"}"#
        let old = try JSONDecoder().decode(HRRSample.self, from: Data(json.utf8))
        let shown = [old].shown(from: .peak)

        XCTAssertEqual(shown.measuredFrom, .stop)
        XCTAssertEqual(shown.first?.shownDrop, 22)
        XCTAssertNil(old.drop(from: .peak))
        let session = workout(hrr: [old])
        XCTAssertEqual(session.workoutMetadata?.hrrReadings(shownFrom: .peak)?.first?.shownDrop, 22, "the per-second peak is not used")
    }

    // MARK: - The reference at Stop

    /// The peak is the summary's "Peak HR": the highest per-second heart rate.
    func testThePeakIsTheHighestPerSecondHeartRate() {
        let reference = WorkoutRecorder.hrrReference(
            stopHR: 150, stopFromWatch: false, samples: rows([120, nil, 172, 165, 150]), wristOffsets: []
        )
        XCTAssertEqual(reference, HRRReference(stopHR: 150, peakHR: 172, fromWatch: false))
    }

    /// A rate at Stop above every row is the peak.
    func testARateAtStopAboveEveryRowIsThePeak() {
        let reference = WorkoutRecorder.hrrReference(
            stopHR: 181, stopFromWatch: true, samples: rows([120, 172]), wristOffsets: []
        )
        XCTAssertEqual(reference, HRRReference(stopHR: 181, peakHR: 181, fromWatch: true))
    }

    /// A peak only the Watch's wrist HR read is Apple Watch heart rate, which
    /// the iCloud copy leaves out; one the strap also read is the strap's.
    func testAPeakOnlyTheWristReadIsWatchHeartRate() {
        let wristOnly = WorkoutRecorder.hrrReference(
            stopHR: 150, stopFromWatch: false, samples: rows([120, 172, 160]), wristOffsets: [1]
        )
        XCTAssertTrue(wristOnly.fromWatch)
        XCTAssertEqual(
            captured.measured(from: wristOnly).map(\.provenance), [.watchSamples, .watchSamples],
            "a strap reading kept with a wrist peak is not strap-only"
        )
        let strapToo = WorkoutRecorder.hrrReference(
            stopHR: 150, stopFromWatch: false, samples: rows([120, 172, 172]), wristOffsets: [1]
        )
        XCTAssertFalse(strapToo.fromWatch)
    }

    // MARK: - Grading

    /// Only a one-minute reading shown from Stop is read against the bands.
    func testOnlyAReadingShownFromStopIsGraded() {
        XCTAssertEqual(stored.shown(from: .stop).gradedAtOneMinute?.drop, 22)
        XCTAssertNil(stored.shown(from: .peak).gradedAtOneMinute, "no band was set on a drop from the peak")
    }

    /// The summary card shows what Settings asks for: from the peak, named and
    /// ungraded; from Stop, graded as before.
    func testTheCardFollowsTheSetting() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HRRBaselineTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let settings = SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json"))
        addTeardownBlock { @MainActor in _ = settings.flushPendingWritesSynchronously() }
        let card = WorkoutStatsCards(session: workout(hrr: stored), settingsManager: settings, track: [])

        settings.settings.hrrFromPeak = true
        XCTAssertTrue(card.hrrMeasuredFromPeak)
        XCTAssertEqual(card.hrrReadingChip(card.hrrReadings ?? [])?.text, String(localized: "from peak", bundle: LanguageManager.appBundle))
        XCTAssertEqual(card.hrrReadings?.first.map(card.stopReferencedDrop), 44)

        settings.settings.hrrFromPeak = false
        XCTAssertFalse(card.hrrMeasuredFromPeak)
        XCTAssertEqual(card.hrrReadingChip(card.hrrReadings ?? [])?.text, WorkoutStatsCards.hrrLabel(drop: 22))
    }

    // MARK: - Across workouts

    /// The week's mean compares like with like: every workout holds a drop
    /// from Stop, only those that kept their peak hold one from it.
    func testTheWeekMeanComparesLikeWithLike() throws {
        let old = try JSONDecoder().decode(HRRSample.self, from: Data(#"{"offsetSec":60,"hr":128,"drop":22,"peakHR":150,"provenance":"strap"}"#.utf8))
        let means = HRRWeekMeans(oneMinuteReadings: [old, stored[0]])

        XCTAssertEqual(means.mean(from: .stop), 22, "both workouts hold a 22 bpm drop from Stop")
        XCTAssertEqual(means.mean(from: .peak), 44, "only the workout that kept its peak holds a drop from it")
        XCTAssertNil(HRRWeekMeans(oneMinuteReadings: [old]).mean(from: .peak))
    }

    /// Flo's average follows the setting and compares like with like, and its
    /// per-workout drop names the peak when shown from it.
    func testFloFollowsTheSetting() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("HRRBaselineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let archive = SessionArchive(directory: directory)
        let old = try JSONDecoder().decode(HRRSample.self, from: Data(#"{"offsetSec":60,"hr":128,"drop":22,"peakHR":150,"provenance":"strap"}"#.utf8))
        _ = try archive.archive(workout(hrr: [old], startedDaysAgo: 3), skipSameNightMerge: true)
        _ = try archive.archive(workout(hrr: stored, startedDaysAgo: 2), skipSameNightMerge: true)
        let settingsManager = SettingsManager(settingsURL: directory.appendingPathComponent("user_settings.json"))
        addTeardownBlock { @MainActor in _ = settingsManager.flushPendingWritesSynchronously() }
        let dependencies = AppDependencies()
        dependencies.overrides.settingsManager = settingsManager
        let services = FactServices(dependencies)

        for (fromPeak, expected) in [(false, 22.0), (true, 44.0)] {
            var settings = UserSettings()
            settings.hrrFromPeak = fromPeak
            let frozen = settings
            settingsManager.settings.hrrFromPeak = fromPeak
            let registry = AppFactResolverFactory.build(archive: archive, settings: { frozen }, services: services)
            guard case let .double(mean) = await registry.resolveAsync("hrr.recent_avg_1min(last_30d)") else {
                return XCTFail("the 1-minute average answers with peak \(fromPeak ? "on" : "off")")
            }
            XCTAssertEqual(mean, expected, accuracy: 0.01, fromPeak ? "only the workout that kept its peak" : "both workouts, from Stop")
            let peakDay = FactLocalDay.formatter().string(from: Date().addingTimeInterval(-2 * 86_400))
            let drop = await registry.resolveAsync("workout.hrr_1min_drop.by_date(\(peakDay))")
            if fromPeak {
                guard case let .record(record) = drop, case .integer(44)? = record["drop_bpm"], case .string("peak")? = record["measured_from"] else {
                    return XCTFail("a drop shown from the peak says so")
                }
            } else {
                guard case .integer(22) = drop else { return XCTFail("a drop shown from Stop is the number") }
            }
        }
    }

    // MARK: - What Flo is asked to say

    /// The spoken line never grades a drop from the peak, and never quotes a
    /// heart rate behind Apple's own value.
    func testTheSpokenLineFollowsTheReference() {
        let fromPeak = stored.shown(from: .peak)
        let peakPrompt = WorkoutRecorder.hrrInterjectionPrompt(samples: fromPeak, one: fromPeak[0])
        XCTAssertTrue(peakPrompt.contains("dropped 44 bpm"))
        XCTAssertTrue(peakPrompt.contains("Don't call it strong"))
        XCTAssertFalse(peakPrompt.contains("bigger drop means better"))

        let fromStop = stored.shown(from: .stop)
        XCTAssertTrue(WorkoutRecorder.hrrInterjectionPrompt(samples: fromStop, one: fromStop[0]).contains("bigger drop means better"))

        let apple = [HRRSample(offsetSec: 60, hr: 130, drop: 20, peakHR: 150, provenance: .healthKitComputed)]
            .measured(from: HRRReference(stopHR: 150, peakHR: 172, fromWatch: false)).shown(from: .peak)
        XCTAssertFalse(WorkoutRecorder.hrrInterjectionPrompt(samples: apple, one: apple[0]).contains("down to"), "130 bpm was never measured")
    }

    /// A heart rate above the rate at Stop one minute on is said as a rise,
    /// never as a negative drop.
    func testTheSpokenLineSaysARiseAsARise() {
        let rose = [HRRSample(offsetSec: 60, hr: 154, drop: -4, peakHR: 150, provenance: .strap)].shown(from: .stop)
        let prompt = WorkoutRecorder.hrrInterjectionPrompt(samples: rose, one: rose[0])
        XCTAssertTrue(prompt.contains("rose 4 bpm"))
        XCTAssertFalse(prompt.contains("-4"))
    }

    /// A provider that may train on what it receives hears only the strap's
    /// recovery: an Apple Watch or Apple Health reading is not quoted to it,
    /// and with no strap reading there is no prompt (the fallback is said).
    func testTheSpokenLineQuotesOnlyTheStrapToATrainingProvider() throws {
        let watch = HRRSample(offsetSec: 60, hr: 120, drop: 31, peakHR: 151, provenance: .watchSamples)
        let strap = HRRSample(offsetSec: 61, hr: 128, drop: 23, peakHR: 151, provenance: .strap)
        XCTAssertNil(WorkoutRecorder.hrrInterjectionPrompt(shown: [watch], sharing: .withoutAppleHealth))
        XCTAssertTrue(try XCTUnwrap(WorkoutRecorder.hrrInterjectionPrompt(shown: [watch], sharing: .allData)).contains("dropped 31 bpm"))
        let mixed = try XCTUnwrap(WorkoutRecorder.hrrInterjectionPrompt(shown: [watch, strap], sharing: .withoutAppleHealth))
        XCTAssertTrue(mixed.contains("dropped 23 bpm"))
        XCTAssertFalse(mixed.contains("31"))
    }

    // MARK: - The setting

    /// Off by default, and the reference follows it.
    func testTheSettingIsOffByDefault() {
        var settings = UserSettings()
        XCTAssertEqual(settings.hrrBaseline, .stop)
        settings.hrrFromPeak = true
        XCTAssertEqual(settings.hrrBaseline, .peak)
    }
}
