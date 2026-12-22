@testable import Emuqu
import XCTest

/// A claim about a stored value is held to the rounding it is written to,
/// since the model and the check read the same number; a number the user
/// stated is theirs and is never overwritten.
@MainActor
final class ClaimRoundingTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        MetricsVerifier.clearCorrections()
    }

    override func tearDown() async throws {
        MetricsVerifier.clearCorrections()
        try await super.tearDown()
    }

    // MARK: Stored values at the claim's rounding

    func testTrainingLoadIsHeldToTheClaimsRounding() {
        let claims = { (text: String) in MetricsVerifier.trainingLoadClaims(in: text, tsb: -17.2, atl: 40.4, ctl: 42.6, acwr: 0.95) }
        XCTAssertTrue(claims("TSB is -17.").isEmpty, "-17 is -17.2 to the unit")
        XCTAssertTrue(claims("TSB is -17.2.").isEmpty)
        XCTAssertEqual(claims("TSB is -15.5.").map(\.metric), ["TSB"], "1.7 off is a different TSB, whatever the screen rounds")
        XCTAssertEqual(claims("CTL 41.").map(\.metric), ["CTL"])
        XCTAssertTrue(claims("CTL 43.").isEmpty)
    }

    func testTheNightsRMSSDIsHeldToTheClaimsRounding() {
        XCTAssertTrue(MetricsVerifier.rmssdClaims(in: "Last night: RMSSD 48 ms.", rmssd: 47.6).isEmpty)
        XCTAssertEqual(MetricsVerifier.rmssdClaims(in: "Last night: RMSSD 45 ms.", rmssd: 47.6).first?.actual, "48 ms")
    }

    func testTheScoreIsTheOneOnScreen() {
        XCTAssertEqual(MetricsVerifier.recoveryScoreClaims(in: "Your recovery score is 72.", score10: 7.4).first?.actual, "74")
        XCTAssertTrue(MetricsVerifier.recoveryScoreClaims(in: "Your recovery score is 74.", score10: 7.4).isEmpty)
        XCTAssertTrue(MetricsVerifier.recoveryScoreClaims(in: "Your recovery score is 7.4 out of 10.", score10: 7.4).isEmpty)
    }

    func testSleepIsHeldToTheClaimsRounding() {
        XCTAssertTrue(MetricsVerifier.sleepDiscrepancies(in: "Last night you slept 6 hours and 55 minutes.", nightMinutes: 415, efficiency: nil).isEmpty)
        let offByFour = MetricsVerifier.sleepDiscrepancies(in: "Last night you slept 6 hours and 51 minutes.", nightMinutes: 415, efficiency: nil)
        XCTAssertEqual(offByFour.first?.actual, "6 hours and 55 minutes")
        XCTAssertEqual(MetricsVerifier.sleepDiscrepancies(in: "Your sleep efficiency was 92%.", nightMinutes: 415, efficiency: 93.2).first?.actual, "93%")
        XCTAssertTrue(MetricsVerifier.sleepDiscrepancies(in: "Your sleep efficiency was about 90%.", nightMinutes: 415, efficiency: 93.2).isEmpty)
    }

    // MARK: The user's own values

    private func live(heartRate: Int) -> AssistantContext.LiveWorkoutSnapshot {
        AssistantContext.LiveWorkoutSnapshot(
            sport: "Run", snapshotAt: Date(), sessionStartAt: Date().addingTimeInterval(-840), elapsedSeconds: 840, heartRate: heartRate, peakHR: heartRate, userMaxHR: 188,
            beatCount: 2_200, distanceMeters: 2_500, stepCount: 2_350, cadenceStepsPerMin: 168, elevationGainMeters: 18,
            alpha1: nil, alpha1Band: "Unknown", alpha1Status: "warmup", alpha1FitQualityR2: nil, strapConnected: true, strapSilentSec: nil,
            gpsFixCount: 84, gpsAccuracyMeters: 5, currentPaceSecPerKm: 330, currentSpeedMS: 2.9, powerWatts: nil, currentMETs: nil,
            recentSplitPaces: [328, 331], currentLatitude: nil, currentLongitude: nil, currentAltitudeMeters: nil,
            currentHeadingDegrees: nil, currentHeadingCardinal: nil, currentGradePercent: nil, unitsPreference: "metric", targetZone: nil
        )
    }

    private func state(questions: [String]) -> MetricsVerifier.AppState {
        var state = ChatServices(.current).verifiedAppState(sharing: .allData)
        state.liveWorkout = live(heartRate: 162)
        state.questions = questions
        return state
    }

    /// A reply that repeats the number the user stated is left as written,
    /// in whatever language the user wrote it; one the user did not state
    /// is still corrected.
    func testANumberTheUserStatedIsNotOverwritten() {
        let reply = "Got it, your HR is 150 bpm."
        for question in ["My heart rate is 150 right now", "Mi frecuencia cardíaca es 150 ahora", "Mein Puls ist gerade 150"] {
            let result = MetricsVerifier.verifyReply(reply, against: state(questions: [question]))
            XCTAssertTrue(result.discrepancies.isEmpty, question)
            XCTAssertNil(result.correctedText, question)
        }
        let corrected = MetricsVerifier.verifyReply(reply, against: state(questions: ["What's my heart rate?"]))
        XCTAssertEqual(corrected.correctedText, "Got it, your HR is 162 bpm.")
    }
}
