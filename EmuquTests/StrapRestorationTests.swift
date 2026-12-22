import CoreBluetooth
@testable import Emuqu
import UIKit
import XCTest

/// What a launch does about the strap: only a background launch, for a
/// night the app was streaming and the user neither ended nor dismissed,
/// within Resume's age limit, for a user with access and a known strap,
/// continues the night. Everything else is left to the launch alert.
final class StrapRestorationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let sessionId = UUID()

    private func night(
        type: SessionType = .overnight,
        phase: String = RecordingPhase.overnightStreaming.description,
        startedHoursAgo: Double = 2,
        stopRequestedAt: Date? = nil
    ) -> PersistedRecordingState {
        PersistedRecordingState(
            sessionId: sessionId, startTime: now.addingTimeInterval(-startedHoursAgo * 3600),
            sessionType: type, phase: phase, useDeviceInternalBackup: true, stopRequestedAt: stopRequestedAt
        )
    }

    private func inputs(_ recording: PersistedRecordingState?) -> StrapRestoration.Inputs {
        StrapRestoration.Inputs(
            launchedInBackground: true, bluetoothAuthorization: .allowedAlways, recording: recording,
            isDismissed: false, hasAccess: true, lastStrapId: "H10-1", now: now
        )
    }

    func testABackgroundLaunchWithAStreamedNightRestoresIt() {
        XCTAssertEqual(StrapRestoration.decide(inputs(night())), .restore(sessionId: sessionId, deviceId: "H10-1"))
        XCTAssertEqual(StrapRestoration.decide(inputs(night(type: .nap))), .restore(sessionId: sessionId, deviceId: "H10-1"))
    }

    func testALaunchTheUserMadeLeavesTheNightToTheAlert() {
        var facts = inputs(night())
        facts.launchedInBackground = false
        XCTAssertEqual(StrapRestoration.decide(facts), .foregroundLaunch)
    }

    func testNoCentralIsBuiltWithoutBluetoothPermission() {
        for authorization: CBManagerAuthorization in [.notDetermined, .denied, .restricted] {
            var facts = inputs(night())
            facts.bluetoothAuthorization = authorization
            XCTAssertEqual(StrapRestoration.decide(facts), .bluetoothNotAllowed)
        }
    }

    func testOnlyAStreamedNightOrNapIsContinued() {
        XCTAssertEqual(StrapRestoration.decide(inputs(nil)), .noRecording)
        XCTAssertEqual(StrapRestoration.decide(inputs(night(type: .workout, phase: "workout:run"))), .notAnOvernightStream)
        XCTAssertEqual(StrapRestoration.decide(inputs(night(type: .quick))), .notAnOvernightStream)
        let strapOnly = night(phase: RecordingPhase.deviceRecording.description)
        XCTAssertEqual(StrapRestoration.decide(inputs(strapOnly)), .notAnOvernightStream)
    }

    func testANightTheUserEndedIsNotContinued() {
        XCTAssertEqual(StrapRestoration.decide(inputs(night(stopRequestedAt: now))), .recordingEnded)
    }

    func testANightPastResumesAgeLimitIsNotContinued() {
        let limitHours = SessionConstants.maxResumableSessionAge / 3600
        XCTAssertEqual(StrapRestoration.decide(inputs(night(startedHoursAgo: limitHours))), .tooOld)
        XCTAssertEqual(
            StrapRestoration.decide(inputs(night(startedHoursAgo: limitHours - 0.01))),
            .restore(sessionId: sessionId, deviceId: "H10-1")
        )
    }

    /// The limit runs from when the recording stopped writing its backup,
    /// not from the night's start: a long night interrupted late continues.
    func testTheAgeLimitRunsFromTheLastBackupWrite() {
        let limit = SessionConstants.maxResumableSessionAge
        var facts = inputs(night(startedHoursAgo: limit / 3600 + 2))
        facts.interruptedAt = now.addingTimeInterval(-600)
        XCTAssertEqual(StrapRestoration.decide(facts), .restore(sessionId: sessionId, deviceId: "H10-1"))
        facts.interruptedAt = now.addingTimeInterval(-limit)
        XCTAssertEqual(StrapRestoration.decide(facts), .tooOld)
    }

    /// The continuation leaves the night to the alert once a scene is in
    /// the foreground; a background relaunch connects none there.
    func testOnlyAForegroundSceneMeansTheUserOpenedTheApp() {
        XCTAssertFalse(NightContinuation.isForeground([]))
        XCTAssertFalse(NightContinuation.isForeground([.background, .unattached]))
        XCTAssertTrue(NightContinuation.isForeground([.background, .foregroundInactive]))
        XCTAssertTrue(NightContinuation.isForeground([.foregroundActive]))
    }

    func testADismissedNightIsNotContinued() {
        var facts = inputs(night())
        facts.isDismissed = true
        XCTAssertEqual(StrapRestoration.decide(facts), .dismissed)
    }

    /// Resuming would record behind the paywall, as the alert's Resume
    /// would not.
    func testNoNightIsContinuedBehindThePaywall() {
        var facts = inputs(night())
        facts.hasAccess = false
        XCTAssertEqual(StrapRestoration.decide(facts), .noAccess)
    }

    func testNoStrapToConnectToMeansNoRestore() {
        var facts = inputs(night())
        facts.lastStrapId = nil
        XCTAssertEqual(StrapRestoration.decide(facts), .noKnownStrap)
    }
}
