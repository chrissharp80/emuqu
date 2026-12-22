@testable import Emuqu
import Foundation
import HealthKit
import XCTest

/// Flo's Apple Health facts keep a read that failed or timed out apart from
/// one that found nothing: unanswered is `.notYetComputed`, and the record
/// replies say Apple Health couldn't be read rather than "none".
@MainActor
final class HealthReadUnansweredFactTests: XCTestCase {
    /// Short enough that a test of a read that never finishes stays fast.
    private let shortTimeout = AssistantTimeout(seconds: 0.05)

    private func reason(_ value: FactValue) -> MissingReason? {
        if case let .missing(reason, _) = value { return reason }
        return nil
    }

    private func detail(_ value: FactValue) -> String? {
        if case let .missing(_, detail) = value { return detail }
        return nil
    }

    private func night() -> HRVSession {
        let end = Date().addingTimeInterval(-3_600)
        return HRVSession(
            id: UUID(), startDate: end.addingTimeInterval(-8 * 3_600), endDate: end, state: .complete,
            sessionType: .overnight, rrSeries: nil, analysisResult: nil, artifactFlags: nil
        )
    }

    /// A read that does not finish within any test's timeout.
    private static func hang<T>() async throws -> T {
        try await Task.sleep(for: .seconds(30))
        throw URLError(.timedOut)
    }

    // MARK: - H3: live sleep

    private func sleepValue(_ read: @escaping @Sendable () async throws -> SleepData) async -> FactValue {
        await SleepNamespace.sleepRecordFromRead(session: night(), userAge: 40, typicalSleepHours: 8, timeout: shortTimeout, read: read)
    }

    func testAFailedSleepReadIsUnansweredNotNoSleep() async {
        let value = await sleepValue { throw URLError(.notConnectedToInternet) }
        XCTAssertEqual(reason(value), .notYetComputed)
    }

    func testASleepReadHealthAnsweredWithNoneIsNotRecorded() async {
        let value = await sleepValue { throw HKError(.errorAuthorizationNotDetermined) }
        XCTAssertEqual(reason(value), .notRecorded)
    }

    func testASleepReadThatHangsIsUnanswered() async {
        let value = await sleepValue { try await Self.hang() }
        XCTAssertEqual(reason(value), .notYetComputed)
    }

    func testAnEmptyNightIsNotRecorded() async {
        let value = await sleepValue { SleepData.empty }
        XCTAssertEqual(reason(value), .notRecorded)
    }

    // MARK: - H4: heart rate now

    private func heartRateValue(_ read: @escaping @Sendable () async throws -> [HeartRateSample]) async -> FactValue {
        await VitalsNamespace.heartRateNowFromRead(now: Date(), timeout: shortTimeout, read: read)
    }

    func testAFailedHeartRateReadIsUnanswered() async {
        let failed = await heartRateValue { throw URLError(.notConnectedToInternet) }
        let hung = await heartRateValue { try await Self.hang() }
        XCTAssertEqual(reason(failed), .notYetComputed)
        XCTAssertEqual(reason(hung), .notYetComputed)
    }

    func testRefusedHeartRateAccessGivesDifferentAdviceFromNoSample() async {
        let refused = await heartRateValue { throw HKError(.errorAuthorizationDenied) }
        let empty = await heartRateValue { [] }
        XCTAssertEqual(reason(refused), .notRecorded)
        XCTAssertEqual(reason(empty), .notRecorded)
        XCTAssertTrue(detail(refused)?.contains("access is off") ?? false)
        XCTAssertTrue(detail(empty)?.contains("wear your Apple Watch") ?? false)
    }

    func testTheRecordReplyForAnUnansweredHeartRateSaysHealthCouldNotBeRead() async {
        let status = statusAnswering(["vitals.hr_now": HealthFactAnswer.unanswered])
        let reply = await status.answer(RecordQuestion(measure: .heartRateNow, work: .one), days: nil)
        XCTAssertEqual(reply, RecordAnswerer.healthUnanswered)
    }

    // MARK: - M10: profile

    private let birthday = Date(timeIntervalSince1970: 0)

    func testAnUnansweredWeightIsUnansweredWhileAgeStaysAnswered() {
        let profile = HealthBiometricProfile(bodyWeightKg: nil, biologicalSex: nil, dateOfBirth: birthday)
        let read = BiometricProfileRead(profile: profile, unanswered: [.weight])
        let weight = UserProfileNamespace.profileFieldValue(.weight, read: read, none: "none") { $0.bodyWeightKg.map(FactValue.double) }
        let birth = UserProfileNamespace.profileFieldValue(.dateOfBirth, read: read, none: "none") { $0.dateOfBirth.map { _ in FactValue.integer(56) } }
        let sex = UserProfileNamespace.profileFieldValue(.sex, read: read, none: "none") { _ in nil }
        XCTAssertEqual(reason(weight), .notYetComputed)
        XCTAssertNil(reason(birth))
        XCTAssertEqual(reason(sex), .notRecorded)
    }

    func testAProfileReadThatTimedOutIsUnanswered() {
        let value = UserProfileNamespace.profileFieldValue(.weight, read: nil, none: "none") { $0.bodyWeightKg.map(FactValue.double) }
        XCTAssertEqual(reason(value), .notYetComputed)
    }

    func testTheSettingsFillNamesTheFieldsHealthDidNotAnswer() {
        let partial = BiometricsSettingsPage.fillFeedback(filled: ["birthday (Jan 1, 1970)"], unanswered: [.weight])
        let whole = BiometricsSettingsPage.fillFeedback(filled: ["birthday (Jan 1, 1970)"], unanswered: [])
        XCTAssertTrue(partial.contains("weight"))
        XCTAssertTrue(partial.contains("birthday (Jan 1, 1970)"))
        XCTAssertFalse(whole.contains("weight"))
    }

    func testAnUnansweredAgeIsNotCalledAnEmptyProfile() async {
        let status = statusAnswering([
            "user.profile.age": HealthFactAnswer.unanswered,
            "user.profile.weight_kg": .missing(reason: .notRecorded, detail: "none"),
            "user.profile.max_hr_is_user_set": .boolean(false),
            "user.profile.lthr_is_user_set": .boolean(false)
        ])
        let reply = await status.answer(RecordQuestion(measure: .profile, work: .one), days: nil)
        XCTAssertEqual(reply, RecordAnswerer.healthUnanswered)
    }

    // MARK: - M11: activity

    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    func testAnAuthorizationOrNoDataErrorSumsToZeroAndAnyOtherIsUnanswered() {
        func sum(_ code: HKError.Code) -> Double? {
            VitalsHealthQueries.activitySum(nil, error: HKError(code), unit: .count(), typeName: "steps")
        }
        XCTAssertEqual(sum(.errorAuthorizationDenied), 0)
        XCTAssertEqual(sum(.errorNoData), 0)
        XCTAssertNil(sum(.errorDatabaseInaccessible))
    }

    func testAnUnansweredDayIsListedAsUnansweredNotZero() {
        let walked = HealthKitManager.DailyActivity(date: day, stepCount: 4_000, distanceMeters: 3_000, flightsClimbed: 2)
        let value = AppHealthKitNamespace.activityWeekValue([.answered(walked), .unanswered(day.addingTimeInterval(-86_400))])
        guard case let .list(items) = value else { return XCTFail("expected a list, got \(value)") }
        XCTAssertEqual(items.count, 2)
        guard case let .record(unread) = items[1] else { return XCTFail("expected a record") }
        guard case .boolean(true)? = unread["unanswered"] else { return XCTFail("the day is not marked unanswered") }
        XCTAssertNil(unread["step_count"])
    }

    func testEveryDayUnansweredOrATimeoutIsNotYetComputed() {
        XCTAssertEqual(reason(AppHealthKitNamespace.activityWeekValue([.unanswered(day)])), .notYetComputed)
        XCTAssertEqual(reason(AppHealthKitNamespace.activityWeekValue(nil)), .notYetComputed)
        XCTAssertEqual(reason(AppHealthKitNamespace.todayActivityValue(.unanswered(day))), .notYetComputed)
        XCTAssertEqual(reason(AppHealthKitNamespace.todayActivityValue(nil)), .notYetComputed)
    }

    func testTheStepsReplyForAnUnansweredWeekSaysHealthCouldNotBeRead() async {
        let status = statusAnswering(["app.healthkit.activity_week": HealthFactAnswer.unanswered])
        let reply = await status.answer(RecordQuestion(measure: .activity, work: .one), days: nil)
        XCTAssertEqual(reply, RecordAnswerer.healthUnanswered)
    }

    // MARK: - L11: feeling label

    func testAStoredFeelingOutsideOneToFiveHasNoLabel() {
        XCTAssertNil(MorningFeelingScale.label(for: 7))
        XCTAssertNil(MorningFeelingScale.label(for: 0))
        XCTAssertEqual(MorningFeelingScale.label(for: 4), "Good")
    }

    // MARK: - #19: a non-finite score is not told as 0

    func testANonFiniteScoreIsToldAsUnavailable() {
        XCTAssertEqual(AssistantContext.shownScoreText(.nan), "unavailable")
        XCTAssertEqual(AssistantContext.shownScoreText(7.24), "72/100")
        XCTAssertTrue(MetricsVerifier.recoveryScoreClaims(in: "Your recovery score is 0.", score10: .nan).isEmpty)
        var session = night()
        session.recoveryScore = .nan
        let score = RecoveryNamespace.scoreFields(session)["score"]
        XCTAssertEqual(score.flatMap(reason), .unreadable)
    }

    // MARK: - Fixtures

    /// The record answers over a registry holding only `values`.
    private func statusAnswering(_ values: [String: FactValue]) -> RecordStatus {
        let registry = FactResolverRegistry(now: { Date() })
        let byNamespace = Dictionary(grouping: values, by: { String($0.key.prefix { $0 != "." }) })
        for (namespace, pairs) in byNamespace {
            registry.register(FixedFactsNamespace(namespace: namespace, values: Dictionary(uniqueKeysWithValues: pairs.map { ($0.key, $0.value) })))
        }
        let records = RecordAnswerer(registry: registry, units: UnitDisplay.Units(length: .metric, temperature: .celsius), context: nil)
        return RecordStatus(records: records)
    }
}

/// A namespace whose keys each resolve to a fixed value.
private struct FixedFactsNamespace: FactNamespaceResolver {
    let namespace: String
    let values: [String: FactValue]

    var entries: [FactEntry] {
        values.map { key, value in
            FactEntry.fixed(key: key, description: "test", valueType: "Record") { value }
        }
    }
}
