@testable import Emuqu
import XCTest

/// The phone writes its Watch messages through `WatchConnectivityBridge.MessageKey`;
/// the Watch reads them with string literals (`WatchMessageDecoding`), since
/// the two targets share no source. These tests build each message the way the
/// phone sends it and decode it the way the Watch reads it, so a key renamed on
/// one side fails here instead of leaving the Watch blank.
@MainActor
final class WatchMessageRoundTripTests: XCTestCase {

    private func live(alpha1: Double? = 0.72, heartRate: Int? = 142) -> WatchConnectivityBridge.LiveState {
        var state = WatchConnectivityBridge.LiveState(
            sport: .trailRun, heartRate: heartRate, peakHR: 171, userMaxHR: 182,
            totals: WatchConnectivityBridge.LiveTotals(elapsedSec: 1_845, distanceMeters: 5_012.5, elevationGainMeters: 231),
            paceDisplay: "5:12 /km", alpha1: alpha1, band: "aerobic", cadenceSpm: 174, targetZone: 2,
            unitsPreference: "metric", isRecording: true, isPaused: true, autoPaused: true
        )
        state.paceSecPerKm = 312
        state.alpha1Status = .ok
        return state
    }

    private func decoded(_ payload: [String: any Sendable]) -> WatchMessageDecoding.StateUpdate {
        WatchMessageDecoding.decode(payload.mapValues { $0 as Any })
    }

    func testEveryLiveStateFieldThePhoneSendsReachesTheWatch() {
        let state = live()
        let payload = WatchConnectivityBridge.liveStatePayload(state)
        let update = decoded(payload)

        XCTAssertEqual(WatchMessageDecoding.command(payload.mapValues { $0 as Any }), .liveState)
        XCTAssertTrue(update.isLiveSnapshot)
        XCTAssertEqual(update.heartRate, 142)
        XCTAssertEqual(update.hrPercentOfMax, 78)
        XCTAssertEqual(update.peakHR, 171)
        XCTAssertEqual(update.elapsedSeconds, 1_845)
        XCTAssertEqual(update.distanceMeters, 5_012.5)
        XCTAssertEqual(update.elevationGainMeters, 231)
        XCTAssertEqual(update.alpha1, 0.72)
        XCTAssertEqual(update.band, WatchMessageDecoding.bandLabel(fromCode: state.bandCode.rawValue))
        XCTAssertNotNil(update.paceDisplay)
        XCTAssertEqual(update.cadenceSpm, 174)
        XCTAssertEqual(update.targetZone, 2)
        XCTAssertEqual(update.unitsPreference, "metric")
        XCTAssertEqual(update.sportRaw, Sport.trailRun.rawValue)
        XCTAssertEqual(update.isRecording, true)
        XCTAssertEqual(update.isPaused, true)
        XCTAssertEqual(update.autoPaused, true)
        XCTAssertNotNil(update.displayOnlyMode)
        XCTAssertNotNil(update.sentAt)
    }

    /// A metric the phone leaves out (the strap dropped) reads as not
    /// measured on the Watch, not as its last value.
    func testAMetricThePhoneLeavesOutReadsAsNotMeasured() {
        let update = decoded(WatchConnectivityBridge.liveStatePayload(live(alpha1: nil, heartRate: nil)))
        XCTAssertNil(update.heartRate)
        XCTAssertNil(update.hrPercentOfMax)
        XCTAssertNil(update.alpha1)
    }

    func testTheStrapStateThePhoneSendsReachesTheWatch() {
        let payload = WatchConnectivityBridge.strapStatePayload(connected: true, deviceName: "Polar H10", batteryPercent: 80)
        XCTAssertEqual(
            WatchMessageDecoding.command(payload.mapValues { $0 as Any }),
            .strapState(connected: true, deviceName: "Polar H10")
        )
    }
}
