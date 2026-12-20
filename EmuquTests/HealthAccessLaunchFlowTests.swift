@testable import Emuqu
import XCTest

/// The launch starts the Apple Health observers whether or not a sheet can
/// show, and asks for access only once the scene is active and the data is
/// loaded, with no sleep and no retry.
@MainActor
final class HealthAccessLaunchFlowTests: XCTestCase {
    private var observerStarts = 0
    private var requests = 0
    private var requested = false
    private var requestFails = false

    private var flow: HealthAccessLaunchFlow {
        HealthAccessLaunchFlow(
            mayUseHealth: { true },
            hasRequested: { self.requested },
            startObservers: { self.observerStarts += 1 },
            requestAuthorization: {
                self.requests += 1
                if self.requestFails { throw CocoaError(.featureUnsupported) }
                self.requested = true
            }
        )
    }

    func testBackgroundLaunchStartsObserversWithoutAsking() async {
        flow.startObserversAtLaunch()
        await flow.requestWhenVisible(sceneIsActive: false, dataLoaded: true)
        XCTAssertEqual(observerStarts, 1)
        XCTAssertEqual(requests, 0)
    }

    func testActiveSceneWithDataAsksAndRestartsObservers() async {
        flow.startObserversAtLaunch()
        await flow.requestWhenVisible(sceneIsActive: true, dataLoaded: true)
        XCTAssertEqual(requests, 1)
        XCTAssertEqual(observerStarts, 2)
    }

    func testActiveSceneBeforeDataLoadedDoesNotAsk() async {
        await flow.requestWhenVisible(sceneIsActive: true, dataLoaded: false)
        XCTAssertEqual(requests, 0)
    }

    /// A returning user is asked every launch, as before: HealthKit returns
    /// without a sheet, and the process records that it asked.
    func testReturningUserIsMarkedRequestedAfterLaunch() async {
        await flow.requestWhenVisible(sceneIsActive: true, dataLoaded: true)
        await flow.requestWhenVisible(sceneIsActive: true, dataLoaded: true)
        XCTAssertTrue(requested)
        XCTAssertEqual(requests, 1)
    }

    func testFailedRequestIsAskedAgainOnTheNextActivation() async {
        requestFails = true
        await flow.requestWhenVisible(sceneIsActive: true, dataLoaded: true)
        XCTAssertEqual(observerStarts, 0)
        requestFails = false
        await flow.requestWhenVisible(sceneIsActive: true, dataLoaded: true)
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(observerStarts, 1)
    }

    func testSkippedAccessNeitherObservesNorAsks() async {
        let skipped = HealthAccessLaunchFlow(
            mayUseHealth: { false }, hasRequested: { false },
            startObservers: { self.observerStarts += 1 }, requestAuthorization: { self.requests += 1 }
        )
        skipped.startObserversAtLaunch()
        await skipped.requestWhenVisible(sceneIsActive: true, dataLoaded: true)
        XCTAssertEqual(observerStarts, 0)
        XCTAssertEqual(requests, 0)
    }
}
