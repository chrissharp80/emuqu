@testable import Emuqu
import HealthKit
import XCTest

/// The iPhone opening the Watch app for a workout it starts
/// (`WatchWorkoutLaunch`), and the configuration both sides build for a sport.
@MainActor
final class WatchWorkoutLaunchTests: XCTestCase {

    private struct LaunchRefused: Error {}

    /// The sports the launch was asked to open the Watch app for.
    private final class Launches {
        var sports: [Sport] = []
    }

    func testNoReadyWatchSkipsTheLaunch() async {
        let launches = Launches()
        let launch = WatchWorkoutLaunch(watchAppReady: { false }, startWatchApp: { launches.sports.append($0) })

        let outcome = await launch.launch(for: .run)

        XCTAssertEqual(outcome, .skipped)
        XCTAssertTrue(launches.sports.isEmpty, "Without a paired Watch running Emuqu, nothing is opened")
    }

    func testAReadyWatchIsOpenedForTheSport() async {
        let launches = Launches()
        let launch = WatchWorkoutLaunch(watchAppReady: { true }, startWatchApp: { launches.sports.append($0) })

        let outcome = await launch.launch(for: .treadmill)

        XCTAssertEqual(outcome, .launched)
        XCTAssertEqual(launches.sports, [.treadmill])
    }

    func testARefusedLaunchIsReportedNotThrown() async {
        let launch = WatchWorkoutLaunch(watchAppReady: { true }, startWatchApp: { _ in throw LaunchRefused() })

        let outcome = await launch.launch(for: .walk)

        XCTAssertEqual(outcome, .failed)
    }

    func testTheRunConfigurationIsOutdoorRunning() {
        let configuration = WatchWorkoutLaunch.workoutConfiguration(for: .run)

        XCTAssertEqual(configuration.activityType, .running)
        XCTAssertEqual(configuration.locationType, .outdoor)
    }

    /// The iPhone opens the Watch app with its own table and the Watch starts
    /// from its live state with the Watch target's; a sport that differed
    /// would show one workout kind on the wrist and another in the handoff.
    func testTheIPhoneAndTheWatchBuildTheSameConfigurationForEverySport() {
        for sport in Sport.allCases {
            let phone = WatchWorkoutLaunch.activityAndLocation(for: sport)
            let watch = WatchMessageDecoding.workoutActivityAndLocation(forSport: sport.rawValue)
            XCTAssertEqual(phone.0, watch.0, "activity differs for \(sport.rawValue)")
            XCTAssertEqual(phone.1, watch.1, "location differs for \(sport.rawValue)")
        }
    }
}
