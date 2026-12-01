@testable import Emuqu
import SwiftUI
import XCTest

/// What the app tells the user about the strap while it connects.
///
/// ## Why this exists
///
/// A field log showed a connect that took fifty seconds to deliver its first
/// beat, and for the whole of it the badge said "Connected". A link is not a
/// working strap: the badge says the strap is setting up until a beat arrives,
/// shows the rate once beats are flowing, and says so when they stop. A beat
/// that arrives before the link is done is shown as soon as it arrives.
@MainActor
final class StrapConnectionBadgeTests: XCTestCase {
    private let deviceId = "H10-BADGE"

    private func connectedManager() -> PolarManager {
        let manager = PolarManager()
        manager.radio.radioForTesting = FakeStrapRadio()
        manager.linkEvents.apply(.connected(deviceId: deviceId, name: "Polar H10 BADGE"))
        return manager
    }

    // MARK: - Feed status

    func testTheFirstBeatTurnsTheFeedLive() {
        let manager = connectedManager()
        XCTAssertEqual(manager.feedStatus, .settingUp)

        manager.stream.ingestHeartRate([StrapHRSample(hr: 58, rrsMs: [1_034], rrAvailable: true)])

        XCTAssertEqual(manager.feedStatus, .live)
        XCTAssertEqual(manager.currentHeartRate, 58)
    }

    // MARK: - What the badge says

    /// A link without a beat is not "Connected".
    func testALinkStillSettingUpIsNotShownAsConnected() {
        let badge = ConnectionStatusBadge.content(state: .connected, feed: .settingUp, heartRate: nil)

        XCTAssertEqual(badge.text, String(localized: "Setting up", bundle: LanguageManager.appBundle))
        XCTAssertEqual(badge.color, .orange)
    }

    /// Beats arriving: green, with the latest reading.
    func testALiveFeedShowsTheHeartRate() {
        let badge = ConnectionStatusBadge.content(state: .connected, feed: .live, heartRate: 62)

        XCTAssertEqual(badge.text, String(localized: "\(62) bpm", bundle: LanguageManager.appBundle))
        XCTAssertEqual(badge.color, .green)
    }

    /// A strap that stopped sending says so rather than staying green.
    func testAStalledFeedIsNotShownAsConnected() {
        let badge = ConnectionStatusBadge.content(state: .connected, feed: .stalled, heartRate: 62)

        XCTAssertEqual(badge.text, String(localized: "No heart rate from strap", bundle: LanguageManager.appBundle))
        XCTAssertEqual(badge.color, .orange)
    }

    // MARK: - A beat before the link is done

    /// The bpm shows as soon as a beat arrives, while the SDK is still
    /// connecting: the beat comes from the standard Heart Rate Service.
    func testAFreshBeatIsShownWhileConnecting() {
        let badge = ConnectionStatusBadge.content(state: .connecting, feed: .waitingForStrap, heartRate: 61)

        XCTAssertEqual(badge.text, String(localized: "\(61) bpm", bundle: LanguageManager.appBundle))
        XCTAssertEqual(badge.color, .green)
    }

    /// The SDK's setup still running does not hide a beat already in.
    func testAFreshBeatIsShownWhileTheLinkIsSettingUp() {
        let badge = ConnectionStatusBadge.content(state: .connected, feed: .settingUp, heartRate: 61)

        XCTAssertEqual(badge.text, String(localized: "\(61) bpm", bundle: LanguageManager.appBundle))
        XCTAssertEqual(badge.color, .green)
    }

    /// A reading is shown only while the strap is still sending it.
    func testOnlyACurrentReadingIsFresh() {
        let state = StrapLinkState()
        let sent = Date()
        state.noteHeartRate(64, at: sent)

        XCTAssertEqual(state.freshHeartRate(at: sent.addingTimeInterval(StrapFeedHealth.liveSilenceSec)), 64)
        XCTAssertNil(state.freshHeartRate(at: sent.addingTimeInterval(StrapFeedHealth.liveSilenceSec + 1)))
    }

    func testNoLinkIsShownAsDisconnectedWhateverTheFeedLastSaid() {
        let badge = ConnectionStatusBadge.content(state: .disconnected, feed: .live, heartRate: 62)

        XCTAssertEqual(badge.text, String(localized: "Disconnected", bundle: LanguageManager.appBundle))
        XCTAssertEqual(badge.color, .gray)
    }
}
